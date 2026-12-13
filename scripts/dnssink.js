#!/usr/bin/env node
// ES5 only: LG ships Node 0.12 on webOS 3/4, which has no let/const, arrow
// functions, template strings, Map/Set or Buffer.from.
// Why 127.0.0.2 and a bind-mounted resolv.conf: docs/FINDINGS.md F14g, F44.

'use strict';

var dgram = require('dgram');
var net = require('net');
var fs = require('fs');
var path = require('path');

var PROG = 'dnssink';
var DEFAULT_HOSTS = '/var/lib/own-your-glass/hosts';
var DEFAULT_BIND = '127.0.0.2';
var DEFAULT_PORT = 53;
var DEFAULT_LOG = '/var/lib/own-your-glass/dns-audit.log';
var DEFAULT_UPSTREAM_TIMEOUT = 2.5;
var MAX_OPEN_SECS = 3600;
var UPSTREAM_PORT = 53;
var UPSTREAM_TRIES = 2;
var TCP_CONN_LIFETIME = 5.0;
var PROBE_NAME = 'probe.own-your-glass.invalid';
var PROBE_TXN = 0xabcd;
var QTYPE_A = 1;
var QTYPE_AAAA = 28;
var QCLASS_IN = 1;
var FLAGS_QUERY = 0x0100;
var FLAGS_NOERROR = 0x8180;
var FLAGS_SERVFAIL = 0x8182;
var FLAGS_NXDOMAIN = 0x8183;
var SINK_TTL = 30;

var SINK = {};
SINK[QTYPE_A] = { size: 4, text: '0.0.0.0' };
SINK[QTYPE_AAAA] = { size: 16, text: '::' };

// Buffer.alloc and a working Buffer.from arrived together (Node 4.5/5.10);
// before that only new Buffer, which newer Node warns about.
function alloc(n) {
    if (Buffer.alloc) return Buffer.alloc(n);
    var b = new Buffer(n);
    b.fill(0);
    return b;
}

function ascii(str) {
    return Buffer.alloc ? Buffer.from(str, 'ascii') : new Buffer(str, 'ascii');
}

function pad(n) { return n < 10 ? '0' + n : String(n); }

function ts() {
    var d = new Date();
    return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate()) +
        'T' + pad(d.getHours()) + ':' + pad(d.getMinutes()) + ':' + pad(d.getSeconds());
}

function now() {
    var t = process.hrtime();
    return t[0] + t[1] / 1e9;
}

function out(line) { process.stdout.write(line + '\n'); }
function errline(line) { process.stderr.write(line + '\n'); }

function canon(name) { return name.replace(/\.+$/, '').toLowerCase(); }

// Blackholing localhost would cut the TV's own loopback traffic.
function isLocalhost(name) { return name === 'localhost' || /\.localhost$/.test(name); }

function udpSocket(addr) {
    return dgram.createSocket(addr.indexOf(':') >= 0 ? 'udp6' : 'udp4');
}

// "0.0.0.0 x.com" and "::1 x.com" block x.com and every name under it.
function HostsRules(file) {
    this.file = file;
    this.clear();
    this.reload();
}

HostsRules.prototype.clear = function () {
    this.mtime = 0;
    this.rules = {};
    this.count = 0;
};

HostsRules.prototype.reload = function () {
    var text;
    try {
        text = fs.readFileSync(this.file, 'ascii');
    } catch (e) {
        if (e.code !== 'ENOENT') errline(PROG + ': cannot read ' + this.file + ': ' + e.message);
        this.clear();
        return;
    }
    var rules = {}, count = 0, lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
        var parts = lines[i].replace(/^\s+|\s+$/g, '').split(/\s+/);
        if (parts.length < 2 || (parts[0] !== '0.0.0.0' && parts[0] !== '::1')) continue;
        var name = canon(parts[1]);
        if (!name || isLocalhost(name) || rules.hasOwnProperty(name)) continue;
        rules[name] = true;
        count++;
    }
    this.rules = rules;
    this.count = count;
    try { this.mtime = fs.statSync(this.file).mtime.getTime(); } catch (e2) { this.mtime = 0; }
};

HostsRules.prototype.refreshIfChanged = function () {
    var mtime;
    try {
        mtime = fs.statSync(this.file).mtime.getTime();
    } catch (e) {
        if (e.code === 'ENOENT') this.clear();
        return;
    }
    if (mtime !== this.mtime) this.reload();
};

HostsRules.prototype.matches = function (qname, open) {
    var name = canon(qname || '');
    if (!name || isLocalhost(name)) return false;
    var labels = name.split('.'), blocked = false;
    for (var i = labels.length - 1; i >= 0; i--) {
        var suffix = labels.slice(i).join('.');
        if (open && open.hasOwnProperty(suffix)) blocked = false;
        else if (this.rules.hasOwnProperty(suffix)) blocked = true;
    }
    return blocked;
};

// At boot the TV's clock can be years behind, so a line more than
// MAX_OPEN_SECS ahead opens nothing.
function OpenWindow(file) {
    this.file = file;
    this.seen = '';
    this.entries = [];
    this.dead = '';
}

OpenWindow.prototype.refresh = function () {
    var st, text;
    try {
        st = fs.statSync(this.file);
    } catch (e) {
        this.seen = '';
        this.entries = [];
        return;
    }
    var seen = st.mtime.getTime() + ':' + st.ino + ':' + st.size;
    if (seen === this.seen) return;
    try {
        text = fs.readFileSync(this.file, 'ascii');
    } catch (e2) {
        text = '';
    }
    var entries = [], lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
        var parts = lines[i].replace(/^\s+|\s+$/g, '').split(/\s+/);
        if (parts.length !== 2 || !/^[0-9]+$/.test(parts[0])) continue;
        var name = canon(parts[1]);
        if (name) entries.push({ until: parseInt(parts[0], 10), name: name });
    }
    this.seen = seen;
    this.entries = entries;
};

// A file that opened nothing once stays shut until it changes: with the clock
// set back it could open the store again.
OpenWindow.prototype.openAt = function (nowSecs) {
    this.refresh();
    if (!this.seen || this.seen === this.dead) return null;
    var open = null;
    for (var i = 0; i < this.entries.length; i++) {
        var e = this.entries[i];
        if (e.until > nowSecs && e.until - nowSecs <= MAX_OPEN_SECS) {
            open = open || {};
            open[e.name] = true;
        }
    }
    if (!open) this.dead = this.seen;
    return open;
};

// Compression pointers are followed backwards only, so a looping packet
// cannot hang the parser.
function parseName(buf, off) {
    var labels = [], cur = off, end = -1, jumped = false;
    while (cur < buf.length) {
        var ln = buf[cur];
        if (ln === 0) { cur += 1; if (!jumped) end = cur; break; }
        if ((ln & 0xC0) === 0xC0) {
            if (cur + 1 >= buf.length) return [null, cur + 2];
            var ptr = ((ln & 0x3F) << 8) | buf[cur + 1];
            if (ptr >= cur) return [null, cur + 2];
            if (!jumped) { end = cur + 2; jumped = true; }
            cur = ptr;
            continue;
        }
        if ((ln & 0xC0) === 0x40) return [null, cur + 1];
        if (cur + 1 + ln > buf.length) return [null, buf.length];
        labels.push(buf.toString('ascii', cur + 1, cur + 1 + ln));
        cur += 1 + ln;
    }
    if (end < 0) return [null, cur];
    return [labels.join('.').replace(/\.+$/, ''), end];
}

function parseQuery(buf) {
    if (buf.length < 12) return null;
    if (buf.readUInt16BE(4) < 1) return null;
    if ((buf.readUInt16BE(2) >> 15) & 1) return null;
    var r = parseName(buf, 12);
    if (r[0] === null || r[1] + 4 > buf.length) return null;
    return { name: r[0], qtype: buf.readUInt16BE(r[1]), qclass: buf.readUInt16BE(r[1] + 2) };
}

function encodeName(qname) {
    var name = qname.replace(/\.+$/, ''), parts = name ? name.split('.') : [], bufs = [];
    for (var i = 0; i < parts.length; i++) {
        var b = ascii(parts[i]);
        if (b.length > 63) b = b.slice(0, 63);
        var l = alloc(1); l[0] = b.length;
        bufs.push(l, b);
    }
    bufs.push(alloc(1));
    return Buffer.concat(bufs);
}

function header(txn, flags, qd, an) {
    var h = alloc(12);
    h.writeUInt16BE(txn, 0); h.writeUInt16BE(flags, 2);
    h.writeUInt16BE(qd, 4); h.writeUInt16BE(an, 6);
    return h;
}

function question(qname, qtype) {
    var tail = alloc(4);
    tail.writeUInt16BE(qtype, 0); tail.writeUInt16BE(QCLASS_IN, 2);
    return Buffer.concat([encodeName(qname), tail]);
}

function blockedReply(txn, qname, qtype) {
    var sink = SINK[qtype], q = question(qname, qtype);
    if (!sink) return Buffer.concat([header(txn, FLAGS_NXDOMAIN, 1, 0), q]);
    var rr = alloc(10 + sink.size);
    rr.writeUInt16BE(qtype, 0); rr.writeUInt16BE(QCLASS_IN, 2);
    rr.writeUInt32BE(SINK_TTL, 4); rr.writeUInt16BE(sink.size, 8);
    return Buffer.concat([header(txn, FLAGS_NOERROR, 1, 1), q, encodeName(qname), rr]);
}

function servfailReply(txn, qname, qtype) {
    return Buffer.concat([header(txn, FLAGS_SERVFAIL, 1, 0), question(qname || '', qtype || QTYPE_A)]);
}

// Cached replies carry the ID of the query that filled the cache, and
// clients drop a reply whose ID does not match.
function retxn(buf, txn) {
    if (buf.length < 2 || buf.readUInt16BE(0) === txn) return buf;
    var b = alloc(buf.length);
    buf.copy(b);
    b.writeUInt16BE(txn, 0);
    return b;
}

function frame(buf) {
    var l = alloc(2);
    l.writeUInt16BE(buf.length, 0);
    return Buffer.concat([l, buf]);
}

// Returns 0 until buf holds a whole length-prefixed message.
function frameEnd(buf) {
    if (buf.length < 2) return 0;
    var end = 2 + buf.readUInt16BE(0);
    return buf.length >= end ? end : 0;
}

function oneShot(timeout, cleanup, cb) {
    var done = false;
    var timer = setTimeout(function () { finish(null); }, timeout * 1000);
    function finish(reply) {
        if (done) return;
        done = true;
        clearTimeout(timer);
        cleanup();
        cb(reply);
    }
    return finish;
}

function forwardUdp(upstream, port, payload, timeout, cb) {
    var sock;
    try {
        sock = udpSocket(upstream);
    } catch (e) {
        return cb(null);
    }
    var finish = oneShot(timeout, function () {
        try { sock.close(); } catch (e) { /* already closed */ }
    }, cb);
    sock.on('error', function () { finish(null); });
    sock.on('message', function (msg) { finish(msg); });
    sock.send(payload, 0, payload.length, port, upstream, function (e) { if (e) finish(null); });
}

function forwardTcp(upstream, port, payload, timeout, cb) {
    var sock = net.connect(port, upstream), chunks = [], have = 0;
    var finish = oneShot(timeout, function () { sock.destroy(); }, cb);
    sock.on('error', function () { finish(null); });
    sock.on('close', function () { finish(null); });
    sock.on('connect', function () { sock.write(frame(payload)); });
    sock.on('data', function (d) {
        chunks.push(d); have += d.length;
        var all = Buffer.concat(chunks, have), end = frameEnd(all);
        if (end) finish(all.slice(2, end));
    });
}

function Cache(maxEntries, ttl) {
    this.max = maxEntries;
    this.ttl = ttl;
    this.off = ttl <= 0 || maxEntries <= 0;
    this.data = {};
    this.keys = [];
}

Cache.prototype.get = function (key) {
    if (this.off || !this.data.hasOwnProperty(key)) return null;
    var e = this.data[key];
    if (e.expires <= now()) { this.drop(key); return null; }
    return e.payload;
};

Cache.prototype.drop = function (key) {
    if (!this.data.hasOwnProperty(key)) return;
    delete this.data[key];
    var i = this.keys.indexOf(key);
    if (i >= 0) this.keys.splice(i, 1);
};

Cache.prototype.clear = function () {
    this.data = {};
    this.keys = [];
};

Cache.prototype.put = function (key, payload) {
    if (this.off) return;
    if (this.data.hasOwnProperty(key)) this.drop(key);
    else if (this.keys.length >= this.max) this.drop(this.keys[0]);
    this.data[key] = { payload: payload, expires: now() + this.ttl };
    this.keys.push(key);
};

function Resolver(opts, rules, auditFd, cache) {
    this.o = opts;
    this.rules = rules;
    this.auditFd = auditFd;
    this.cache = cache;
    this.window = opts.open ? new OpenWindow(opts.open) : null;
    this.openSig = '';
    this.counts = { q: 0, block: 0, forward: 0, cache_hit: 0, fwd_fail: 0,
                    parse_skip: 0, tcp_conn: 0, udp_pkts: 0, tcp_pkts: 0 };
    this.udp = null;
    this.tcp = null;
}

Resolver.prototype.log = function (line) {
    out(line);
    if (this.auditFd === null) return;
    try { fs.writeSync(this.auditFd, line + '\n'); } catch (e) { /* disk full */ }
};

// Answers cached before the window changed would hold the old one for minutes.
Resolver.prototype.openNow = function (nowSecs) {
    if (!this.window) return null;
    var open = this.window.openAt(nowSecs === undefined ? Date.now() / 1000 : nowSecs);
    var sig = open ? Object.keys(open).sort().join(' ') : '';
    if (sig !== this.openSig) {
        this.cache.clear();
        this.openSig = sig;
        out(ts() + '  WINDOW  ' + (sig ? 'open: ' + sig : 'shut'));
    }
    return open;
};

Resolver.prototype.handle = function (payload, client, proto, send) {
    var self = this, c = this.counts;
    c.q++;
    if (proto === 'udp') c.udp_pkts++; else c.tcp_pkts++;
    var q = parseQuery(payload);
    if (!q) { c.parse_skip++; return; }
    var txn = payload.readUInt16BE(0);
    // A .invalid name never resolves upstream: 0.0.0.0 for it can only come
    // from here, whatever the lists hold or the LG store window opens.
    if (q.name && canon(q.name) === PROBE_NAME) { send(blockedReply(txn, q.name, q.qtype)); return; }
    this.rules.refreshIfChanged();
    var open = this.openNow(), openSig = this.openSig;
    var key = q.name ? canon(q.name) + '|' + q.qtype : null;
    var cached = key && this.cache.get(key);
    if (cached) { c.cache_hit++; send(retxn(cached, txn)); return; }

    if (this.rules.matches(q.name, open)) {
        var sink = SINK[q.qtype], reply = blockedReply(txn, q.name, q.qtype);
        if (sink) c.block++;
        this.log(ts() + '  BLOCK  ' + q.name + '  ' + (sink ? sink.text : 'NXDOMAIN') +
            '  qtype=' + q.qtype + ' from=' + client + ' proto=' + proto);
        this.cache.put(key, reply);
        send(reply);
        return;
    }

    var ask = proto === 'udp' ? forwardUdp : forwardTcp, tries = 0;
    (function tryUpstream() {
        tries++;
        ask(self.o.upstream, UPSTREAM_PORT, payload, self.o.upstreamTimeout, function (resp) {
            if (resp) {
                resp = retxn(resp, txn);
                c.forward++;
                if (key && self.openSig === openSig) self.cache.put(key, resp);
                send(resp);
            } else if (tries < UPSTREAM_TRIES) {
                tryUpstream();
            } else {
                c.fwd_fail++;
                send(servfailReply(txn, q.name, q.qtype));
            }
        });
    })();
};

Resolver.prototype.start = function (ready, fail) {
    var self = this, o = this.o, up = false;
    // Until both sockets listen, an error is a failed bind and fatal.
    function onError(what) {
        return function (e) {
            if (!up) fail('bind(' + o.bind + ':' + o.port + ' ' + what + ') failed: ' + e.message);
            else errline(PROG + ': ' + what + ' error: ' + e.message);
        };
    }
    var udp = udpSocket(o.bind);
    udp.on('error', onError('UDP'));
    udp.on('message', function (msg, rinfo) {
        try {
            self.handle(msg, rinfo.address, 'udp', function (reply) {
                udp.send(reply, 0, reply.length, rinfo.port, rinfo.address, function () {});
            });
        } catch (e) {
            errline(PROG + ': handler crash: ' + e.message);
        }
    });
    udp.bind(o.port, o.bind, function () {
        try { udp.setTTL(64); } catch (e) { /* not supported */ }
        var tcp = net.createServer(function (conn) { self.serveTcp(conn); });
        tcp.on('error', onError('TCP'));
        tcp.listen(o.port, o.bind, function () {
            up = true;
            self.udp = udp;
            self.tcp = tcp;
            ready();
        });
    });
};

Resolver.prototype.serveTcp = function (conn) {
    var self = this, buf = alloc(0), client = conn.remoteAddress || '?';
    this.counts.tcp_conn++;
    var timer = setTimeout(function () { conn.destroy(); }, TCP_CONN_LIFETIME * 1000);
    conn.on('error', function () { /* reset by peer */ });
    conn.on('close', function () { clearTimeout(timer); });
    conn.on('data', function (d) {
        var end;
        buf = Buffer.concat([buf, d]);
        while ((end = frameEnd(buf))) {
            var payload = buf.slice(2, end);
            buf = buf.slice(end);
            try {
                self.handle(payload, client, 'tcp', function (reply) {
                    if (!conn.destroyed) conn.write(frame(reply));
                });
            } catch (e) {
                errline(PROG + ': tcp conn crash: ' + e.message);
            }
        }
    });
};

Resolver.prototype.stop = function () {
    try { if (this.udp) this.udp.close(); } catch (e) { /* closed */ }
    try { if (this.tcp) this.tcp.close(); } catch (e2) { /* closed */ }
};

// Any reply counts: a blocked name still answers. Run from this file, not
// `node -e`: on Node 0.12 a datagram sent from an -e script never arrived.
function probe(addr, port, name) {
    var q = Buffer.concat([header(PROBE_TXN, FLAGS_QUERY, 1, 0), question(name, QTYPE_A)]);
    var s = udpSocket(addr);
    setTimeout(function () { process.exit(1); }, 2000);
    s.on('error', function () { process.exit(1); });
    s.on('message', function (m) { process.exit(m.length >= 12 && m.readUInt16BE(0) === PROBE_TXN ? 0 : 1); });
    s.send(q, 0, q.length, port, addr);
}

function parseArgs(argv) {
    var env = process.env;
    var o = {
        bind: env.OYG_DNS_BIND || DEFAULT_BIND,
        port: env.OYG_DNS_PORT || DEFAULT_PORT,
        upstream: env.OYG_DNS_UPSTREAM || '',
        hosts: env.OYG_HOSTS_FILE || DEFAULT_HOSTS,
        audit: env.OYG_DNS_AUDIT || DEFAULT_LOG,
        open: env.OYG_DNS_OPEN || '',
        rev: '',
        upstreamTimeout: DEFAULT_UPSTREAM_TIMEOUT,
        cacheSize: 512,
        cacheTtl: 120
    };
    var names = { '--bind': 'bind', '--port': 'port', '--upstream': 'upstream', '--hosts': 'hosts',
                  '--audit': 'audit', '--open': 'open', '--rev': 'rev', '--upstream-timeout': 'upstreamTimeout',
                  '--cache-size': 'cacheSize', '--cache-ttl': 'cacheTtl' };
    for (var i = 0; i < argv.length; i++) {
        var a = argv[i], v = null, eq = a.indexOf('=');
        if (eq > 0) { v = a.slice(eq + 1); a = a.slice(0, eq); }
        if (a === '-h' || a === '--help') {
            out('usage: dnssink.js [--bind ADDR] [--port N] --upstream IP [--hosts FILE] [--audit FILE]\n' +
                '                  [--open FILE] [--rev ID] [--upstream-timeout SECS] [--cache-size N]\n' +
                '                  [--cache-ttl SECS]\n' +
                '       dnssink.js --probe ADDR PORT NAME   (exit 0 if a sink answers)');
            process.exit(0);
        }
        if (!names.hasOwnProperty(a)) { errline(PROG + ': unknown argument ' + a); process.exit(2); }
        if (v === null) v = argv[++i];
        if (v === undefined) { errline(PROG + ': ' + a + ' needs a value'); process.exit(2); }
        o[names[a]] = v;
    }
    o.port = parseInt(o.port, 10);
    o.upstreamTimeout = parseFloat(o.upstreamTimeout);
    o.cacheSize = parseInt(o.cacheSize, 10);
    o.cacheTtl = parseInt(o.cacheTtl, 10);
    if (isNaN(o.port)) { errline(PROG + ': --port needs a number'); process.exit(2); }
    if (isNaN(o.cacheSize)) { errline(PROG + ': --cache-size needs a number'); process.exit(2); }
    if (isNaN(o.cacheTtl)) { errline(PROG + ': --cache-ttl needs a number'); process.exit(2); }
    return o;
}

function openAudit(file) {
    try {
        try { fs.mkdirSync(path.dirname(file)); } catch (e) { /* exists */ }
        return fs.openSync(file, 'a');
    } catch (e2) {
        errline(PROG + ': cannot open audit log ' + file + ': ' + e2.message);
        return null;
    }
}

function main() {
    var argv = process.argv;
    if (argv[2] === '--probe') {
        return probe(argv[3] || DEFAULT_BIND, parseInt(argv[4] || DEFAULT_PORT, 10), argv[5] || PROBE_NAME);
    }
    var o = parseArgs(argv.slice(2));
    var auditFd = openAudit(o.audit);
    if (!o.upstream) {
        errline(PROG + ': no --upstream given (dns.sh always supplies it; manual runs: --upstream <ip>)');
        process.exit(2);
    }
    out(PROG + ': upstream=' + o.upstream + ' (configured)');

    var rules = new HostsRules(o.hosts);
    var resolver = new Resolver(o, rules, auditFd, new Cache(o.cacheSize, o.cacheTtl));
    function shutdown() {
        resolver.stop();
        var c = resolver.counts;
        out('\n' + PROG + ': shutting down — q=' + c.q + ' block=' + c.block + ' forward=' + c.forward +
            ' cache_hit=' + c.cache_hit + ' fwd_fail=' + c.fwd_fail + ' parse_skip=' + c.parse_skip +
            ' udp=' + c.udp_pkts + ' tcp=' + c.tcp_pkts + ' tcp_conn=' + c.tcp_conn);
        process.exit(0);
    }
    process.on('SIGTERM', shutdown);
    process.on('SIGINT', shutdown);
    resolver.start(function () {
        out(PROG + ': listening on ' + o.bind + ':' + o.port + ' (udp+tcp), rules=' + rules.count +
            ', audit=' + (auditFd !== null ? o.audit : '<stdout-only>'));
    }, function (msg) {
        errline(PROG + ': ' + msg);
        process.exit(1);
    });
}

main();
