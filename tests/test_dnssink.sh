# dnssink.js loads in node with a fake process: --help ends main() before
# any socket opens, and the functions it defined stay callable.

T_NODE=$(command -v node 2>/dev/null)

# _sink 'js': the snippet runs with sink (the script's globals), hex(buf),
# args(list) (parseArgs, or the usage error it exits with) and say().
_sink() {
    [ -n "$T_NODE" ] || skip "needs node"
    cat >"$T_TMP/sink_t.js" <<'EOF'
var fs = require('fs'), vm = require('vm');
var file = process.argv[2];
var EXIT = {}, stderr = [];
var fake = {
    argv: ['node', file, '--help'],
    env: {},
    stdout: { write: function () {} },
    stderr: { write: function (s) { stderr.push(String(s).replace(/\n$/, '')); } },
    exit: function (code) { EXIT.code = code; throw EXIT; },
    on: function () {},
    hrtime: process.hrtime
};
var sink = vm.createContext({ require: require, Buffer: Buffer, process: fake,
                              setTimeout: setTimeout, clearTimeout: clearTimeout });
try {
    vm.runInContext(fs.readFileSync(file, 'utf8').replace(/^#!.*/, ''), sink, { filename: file });
} catch (e) {
    if (e !== EXIT) throw e;
}

function hex(buf) { return buf.toString('hex'); }
function say(x) { console.log(x); }
function args(list) {
    stderr = [];
    try {
        var o = sink.parseArgs(list);
        return 'size=' + o.cacheSize + ' ttl=' + o.cacheTtl;
    } catch (e) {
        if (e !== EXIT) throw e;
        return 'exit ' + e.code + ': ' + stderr.join(' | ');
    }
}

new Function('sink', 'hex', 'args', 'say', process.argv[3])(sink, hex, args, say);
EOF
    "$T_NODE" "$T_TMP/sink_t.js" "$OYG_SRC/scripts/dnssink.js" "$1"
}

test_servfail_for_the_root_name_ends_at_one_zero_byte() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_sink 'say(hex(sink.servfailReply(0x1234, "", 1)))' 2>&1) || fail "$out"
    assert_eq "$out" "1234818200010000000000000000010001"
}

test_servfail_keeps_the_question_name() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_sink 'say(hex(sink.servfailReply(0x1234, "lg.com", 28)))' 2>&1) || fail "$out"
    assert_eq "$out" "123481820001000000000000026c6703636f6d00001c0001"
}

test_a_non_numeric_cache_ttl_is_a_usage_error() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_sink 'say(args(["--upstream", "192.0.2.53", "--cache-ttl", "soon"]))' 2>&1) || fail "$out"
    assert_eq "$out" "exit 2: dnssink: --cache-ttl needs a number"
}

test_a_non_numeric_cache_size_is_a_usage_error() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_sink 'say(args(["--upstream", "192.0.2.53", "--cache-size=lots"]))' 2>&1) || fail "$out"
    assert_eq "$out" "exit 2: dnssink: --cache-size needs a number"
}

test_numeric_cache_settings_still_pass() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_sink '
        say(args(["--upstream", "192.0.2.53"]));
        say(args(["--upstream", "192.0.2.53", "--cache-size", "64", "--cache-ttl=0"]));
    ' 2>&1) || fail "$out"
    assert_eq "$out" "size=512 ttl=120
size=64 ttl=0"
}

test_a_non_numeric_port_is_a_usage_error() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_sink '
        say(args(["--upstream", "192.0.2.53", "--port", "dns"]));
        say(args(["--upstream", "192.0.2.53", "--port=5353"]));
    ' 2>&1) || fail "$out"
    assert_eq "$out" "exit 2: dnssink: --port needs a number
size=512 ttl=120"
}

# $1: the sink's list, $2: the store window's lines.
_window_files() {
    [ -n "$T_NODE" ] || skip "needs node"
    printf '%s\n' "$1" >"$T_TMP/hosts"
    printf '%s\n' "$2" >"$T_TMP/open"
}

_window_rules='0.0.0.0 nextlgsdp.com
::1 nextlgsdp.com
0.0.0.0 ibs.nextlgsdp.com
0.0.0.0 lgwebostv.com'

test_an_open_window_lets_its_domain_through() {
    _window_files "$_window_rules" '1600 nextlgsdp.com'
    out=$(_sink "
        var rules = new sink.HostsRules('$T_TMP/hosts'), w = new sink.OpenWindow('$T_TMP/open');
        say(rules.matches('es.nextlgsdp.com', w.openAt(1000)));
        say(rules.matches('ES.NextLGSDP.com.', w.openAt(1000)));
        say(rules.matches('es.app.lgwebostv.com', w.openAt(1000)));
        say(rules.matches('es.nextlgsdp.com'));
    " 2>&1) || fail "$out"
    assert_eq "$out" "false
false
true
true"
}

test_a_name_with_its_own_rule_stays_blocked_in_an_open_window() {
    _window_files "$_window_rules" '1600 nextlgsdp.com'
    out=$(_sink "
        var rules = new sink.HostsRules('$T_TMP/hosts'), w = new sink.OpenWindow('$T_TMP/open');
        say(rules.matches('ES.ibs.nextlgsdp.com', w.openAt(1000)));
        say(rules.matches('ibs.nextlgsdp.com', w.openAt(1000)));
    " 2>&1) || fail "$out"
    assert_eq "$out" "true
true"
}

test_a_window_shuts_at_its_time() {
    _window_files "$_window_rules" '1600 nextlgsdp.com'
    out=$(_sink "
        var rules = new sink.HostsRules('$T_TMP/hosts'), w = new sink.OpenWindow('$T_TMP/open');
        say(rules.matches('es.nextlgsdp.com', w.openAt(1599.5)));
        say(rules.matches('es.nextlgsdp.com', w.openAt(1600)));
    " 2>&1) || fail "$out"
    assert_eq "$out" "false
true"
}

# At boot the TV's clock can be years behind until it syncs.
test_a_window_more_than_an_hour_ahead_of_the_clock_stays_shut() {
    _window_files "$_window_rules" '4600 nextlgsdp.com
4601 lgwebostv.com'
    out=$(_sink "
        var rules = new sink.HostsRules('$T_TMP/hosts'), w = new sink.OpenWindow('$T_TMP/open');
        say(rules.matches('es.nextlgsdp.com', w.openAt(1000)));
        say(rules.matches('es.app.lgwebostv.com', w.openAt(1000)));
    " 2>&1) || fail "$out"
    assert_eq "$out" "false
true"
}

test_bad_window_lines_open_nothing() {
    _window_files "$_window_rules" 'soon nextlgsdp.com
1600
-5 nextlgsdp.com
1600 nextlgsdp.com extra
1600 lgwebostv.com'
    out=$(_sink "
        var rules = new sink.HostsRules('$T_TMP/hosts'), w = new sink.OpenWindow('$T_TMP/open');
        say(rules.matches('es.nextlgsdp.com', w.openAt(1000)));
        say(rules.matches('es.app.lgwebostv.com', w.openAt(1000)));
    " 2>&1) || fail "$out"
    assert_eq "$out" "true
false"
}

test_no_window_file_keeps_every_rule() {
    _window_files "$_window_rules" ''
    rm "$T_TMP/open"
    out=$(_sink "
        var rules = new sink.HostsRules('$T_TMP/hosts'), w = new sink.OpenWindow('$T_TMP/open');
        say(rules.matches('es.nextlgsdp.com', w.openAt(1000)));
    " 2>&1) || fail "$out"
    assert_eq "$out" "true"
}

test_the_window_follows_its_file_when_it_changes_or_goes() {
    _window_files "$_window_rules" '1600 nextlgsdp.com'
    out=$(_sink "
        var fs = sink.require('fs'), f = '$T_TMP/open';
        var rules = new sink.HostsRules('$T_TMP/hosts'), w = new sink.OpenWindow(f);
        say(rules.matches('es.nextlgsdp.com', w.openAt(1000)));
        fs.writeFileSync(f, '1600 lgwebostv.com\n');
        fs.utimesSync(f, 5, 5);
        say(rules.matches('es.nextlgsdp.com', w.openAt(1000)) + ' ' + rules.matches('es.app.lgwebostv.com', w.openAt(1000)));
        fs.unlinkSync(f);
        say(rules.matches('es.app.lgwebostv.com', w.openAt(1000)));
    " 2>&1) || fail "$out"
    assert_eq "$out" "false
true false
true"
}

# A blocked answer cached before the window opened would keep the store shut
# for two more minutes, and a real one cached inside it would outlive it.
test_the_cache_empties_when_the_window_opens_or_shuts() {
    _window_files "$_window_rules" ''
    rm "$T_TMP/open"
    out=$(_sink "
        var fs = sink.require('fs'), f = '$T_TMP/open', cache = new sink.Cache(8, 600);
        var r = new sink.Resolver({ open: f }, new sink.HostsRules('$T_TMP/hosts'), null, cache);
        cache.put('k', 'x');
        r.openNow(1000);
        say('shut: ' + cache.get('k'));
        fs.writeFileSync(f, '1600 nextlgsdp.com\n');
        r.openNow(1000);
        say('opened: ' + cache.get('k'));
        cache.put('k', 'y');
        r.openNow(1100);
        say('still open: ' + cache.get('k'));
        r.openNow(1600);
        say('shut again: ' + cache.get('k'));
    " 2>&1) || fail "$out"
    assert_eq "$out" "shut: x
opened: null
still open: y
shut again: null"
}

test_a_sink_without_a_window_file_never_opens() {
    _window_files "$_window_rules" '1600 nextlgsdp.com'
    out=$(_sink "
        var cache = new sink.Cache(8, 600);
        var r = new sink.Resolver({}, new sink.HostsRules('$T_TMP/hosts'), null, cache);
        cache.put('k', 'x');
        say(r.openNow(1000) + ' ' + cache.get('k'));
    " 2>&1) || fail "$out"
    assert_eq "$out" "null x"
}

# $1: the query name. Prints what the sink did with it.
_window_query() {
    _sink "
        var r = new sink.Resolver({ open: '$T_TMP/open', upstream: '192.0.2.53', upstreamTimeout: 0.05 },
                                  new sink.HostsRules('$T_TMP/hosts'), null, new sink.Cache(8, 600));
        var q = Buffer.concat([sink.header(0x1234, sink.FLAGS_QUERY, 1, 0), sink.question('$1', 1)]);
        r.handle(q, '127.0.0.1', 'udp', function () {
            say('block=' + r.counts.block + ' forward=' + (r.counts.forward + r.counts.fwd_fail));
        });
    "
}

test_a_query_for_an_open_domain_goes_upstream() {
    _window_files "$_window_rules" "$(($(date +%s) + 600)) nextlgsdp.com"
    out=$(_window_query es.nextlgsdp.com 2>&1) || fail "$out"
    assert_eq "$out" "block=0 forward=1"
    out=$(_window_query ES.ibs.nextlgsdp.com 2>&1) || fail "$out"
    assert_eq "$out" "block=1 forward=0"
}

test_the_open_option_names_the_window_file() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_sink '
        say(sink.parseArgs(["--upstream", "192.0.2.53"]).open === "");
        say(sink.parseArgs(["--upstream", "192.0.2.53", "--open", "/x/dns-open"]).open);
    ' 2>&1) || fail "$out"
    assert_eq "$out" "true
/x/dns-open"
}

test_the_sink_takes_the_revision_dns_sh_gives_it() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_sink '
        say(sink.parseArgs(["--upstream", "192.0.2.53", "--rev", "0123456789ab"]).rev);
    ' 2>&1) || fail "$out"
    assert_eq "$out" "0123456789ab"
}

# The checks ask this name: an answer for it says the sink is up and in the
# lookup path, whatever the lists hold and whether the LG store is open.
test_the_sink_answers_its_own_probe_name_itself() {
    _window_files '' "$(($(date +%s) + 600)) own-your-glass.invalid"
    out=$(_sink "
        var r = new sink.Resolver({ open: '$T_TMP/open', upstream: '192.0.2.53', upstreamTimeout: 0.05 },
                                  new sink.HostsRules('$T_TMP/hosts'), null, new sink.Cache(8, 600));
        [1, 28].forEach(function (qtype) {
            var q = Buffer.concat([sink.header(0x1234, sink.FLAGS_QUERY, 1, 0), sink.question('Probe.Own-Your-Glass.invalid.', qtype)]);
            r.handle(q, '127.0.0.1', 'udp', function (reply) {
                say('answers=' + reply.readUInt16BE(6) + ' forward=' + (r.counts.forward + r.counts.fwd_fail) + ' block=' + r.counts.block);
            });
        });
        say(sink.PROBE_NAME);
    " 2>&1) || fail "$out"
    assert_eq "$out" "answers=1 forward=0 block=0
answers=1 forward=0 block=0
probe.own-your-glass.invalid"
}

test_an_answer_that_comes_back_after_the_window_shut_is_not_kept() {
    _window_files "$_window_rules" "$(($(date +%s) + 600)) nextlgsdp.com"
    out=$(_sink "
        var cache = new sink.Cache(8, 600), held = null;
        sink.forwardUdp = function (up, port, payload, timeout, cb) { held = cb; };
        var r = new sink.Resolver({ open: '$T_TMP/open', upstream: '192.0.2.53' },
                                  new sink.HostsRules('$T_TMP/hosts'), null, cache);
        var q = Buffer.concat([sink.header(0x1234, sink.FLAGS_QUERY, 1, 0), sink.question('es.nextlgsdp.com', 1)]);
        r.handle(q, '127.0.0.1', 'udp', function () {});
        sink.require('fs').unlinkSync('$T_TMP/open');
        r.openNow();
        held(sink.alloc(12));
        say(cache.get('es.nextlgsdp.com|1'));
    " 2>&1) || fail "$out"
    assert_eq "$out" "null"
}

# A clock set back after the window ended would open it again.
test_a_window_that_has_ended_stays_shut_until_its_file_changes() {
    _window_files "$_window_rules" '1600 nextlgsdp.com'
    out=$(_sink "
        var fs = sink.require('fs'), rules = new sink.HostsRules('$T_TMP/hosts'), w = new sink.OpenWindow('$T_TMP/open');
        say(rules.matches('es.nextlgsdp.com', w.openAt(1000)));
        say(rules.matches('es.nextlgsdp.com', w.openAt(1700)));
        say(rules.matches('es.nextlgsdp.com', w.openAt(1000)) + ' ' + fs.existsSync('$T_TMP/open'));
        fs.writeFileSync('$T_TMP/open.new', '2000 nextlgsdp.com\\n');
        fs.renameSync('$T_TMP/open.new', '$T_TMP/open');
        say(rules.matches('es.nextlgsdp.com', w.openAt(1000)));
    " 2>&1) || fail "$out"
    assert_eq "$out" "false
true
true true
false"
}

test_a_clock_set_far_back_does_not_reopen_the_store_later() {
    _window_files "$_window_rules" '1900 nextlgsdp.com'
    out=$(_sink "
        var fs = sink.require('fs'), rules = new sink.HostsRules('$T_TMP/hosts'), w = new sink.OpenWindow('$T_TMP/open');
        say(rules.matches('es.nextlgsdp.com', w.openAt(1000)));
        say(rules.matches('es.nextlgsdp.com', w.openAt(-6200)));
        say(rules.matches('es.nextlgsdp.com', w.openAt(-1000)));
    " 2>&1) || fail "$out"
    assert_eq "$out" "false
true
true"
}

test_an_open_host_lets_through_only_what_lies_under_it() {
    _window_files '0.0.0.0 lgtvsdp.com
0.0.0.0 wiselg.com
0.0.0.0 tv.wiselg.com
0.0.0.0 eic.tv.wiselg.com
0.0.0.0 ibs.ngfts.tv.wiselg.com' '1600 security.lgtvsdp.com
1600 ngfts.tv.wiselg.com'
    out=$(_sink "
        var rules = new sink.HostsRules('$T_TMP/hosts'), w = new sink.OpenWindow('$T_TMP/open'), open = w.openAt(1000);
        ['eic.security.lgtvsdp.com', 'security.lgtvsdp.com', 'us.lgtvsdp.com', 'lgtvsdp.com',
         'ngfts.tv.wiselg.com', 'img.ngfts.tv.wiselg.com', 'ibs.ngfts.tv.wiselg.com',
         'eic.tv.wiselg.com', 'voice.tv.wiselg.com', 'wiselg.com'].forEach(function (n) {
            say(n + ' ' + rules.matches(n, open));
        });
    " 2>&1) || fail "$out"
    assert_eq "$out" "eic.security.lgtvsdp.com false
security.lgtvsdp.com false
us.lgtvsdp.com true
lgtvsdp.com true
ngfts.tv.wiselg.com false
img.ngfts.tv.wiselg.com false
ibs.ngfts.tv.wiselg.com true
eic.tv.wiselg.com true
voice.tv.wiselg.com true
wiselg.com true"
}
