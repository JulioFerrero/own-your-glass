# The app's <script> runs in node against a fake page. Luna answers at once
# (tail reads the log a test feeds), the clock moves only when a test says
# so, and intervals fire only through fire(ms).

T_NODE=$(command -v node 2>/dev/null)

# _app 'scenario': the scenario is the body of an async function with
# app (the script's globals), start, feed, fire, advance, holdLaunch,
# settle and say(); it prints what say() was given, one line each.
_app() {
    [ -n "$T_NODE" ] || skip "needs node"
    cat >"$T_TMP/page.js" <<'EOF'
var fs = require('fs'), vm = require('vm');
var html = fs.readFileSync(process.argv[2], 'utf8');
var script = html.match(/<script>([\s\S]*?)<\/script>/)[1];

function El() {
    var el = this;
    this.className = ''; this.textContent = ''; this.html = ''; this.style = {};
    this.kids = []; this.scrollTop = 0; this.scrollHeight = 0;
    this.classList = {
        contains: function (c) { return el.className.split(' ').indexOf(c) >= 0; },
        add: function (c) { if (!this.contains(c)) el.className = (el.className + ' ' + c).trim(); },
        remove: function (c) { el.className = el.className.split(' ').filter(function (x) { return x && x !== c; }).join(' '); },
        toggle: function (c, on) { if (on === undefined) on = !this.contains(c); if (on) this.add(c); else this.remove(c); }
    };
}
Object.defineProperty(El.prototype, 'innerHTML', {
    get: function () { return this.html; },
    set: function (v) { this.html = v; this.kids = []; }
});
Object.defineProperty(El.prototype, 'childElementCount', { get: function () { return this.kids.length; } });
Object.defineProperty(El.prototype, 'firstChild', { get: function () { return this.kids[0]; } });
El.prototype.appendChild = function (c) { this.kids = this.kids.concat(c.fragment ? c.kids : [c]); return c; };
El.prototype.removeChild = function (c) { this.kids.splice(this.kids.indexOf(c), 1); return c; };

var byId = {};
['verdict', 'rows', 'log', 'logtitle', 'prog', 'progtext', 'barfill'].forEach(function (id) { byId[id] = new El(); });
var shell = new El();
shell.className = 'shell';
var document = {
    hidden: false,
    getElementById: function (id) { return byId[id] || null; },
    querySelector: function (s) { return s === '.shell' ? shell : null; },
    querySelectorAll: function () { return []; },
    createElement: function () { return new El(); },
    createDocumentFragment: function () { var f = new El(); f.fragment = true; return f; },
    addEventListener: function () {}
};

var clock = 1700000000000, log = '', hold = false, held = [], timers = [];
function answer(cmd) {
    if (/nohup/.test(cmd)) return '';
    if (/^tail /.test(cmd)) return log;
    if (/status-fast/.test(cmd)) return 'SYSTEM|HEADER|System\nSYSTEM|OK|uptime 1h\n';
    if (/^for d in/.test(cmd)) return '/app\n';
    return '';
}
var page = {
    document: document,
    location: { search: '' },
    webOS: { service: { request: function (uri, o) {
        var cmd = o.parameters.command;
        function reply() { o.onSuccess({ stdoutString: answer(cmd) }); }
        if (/nohup/.test(cmd)) log = '';
        if (hold && /nohup/.test(cmd)) held.push(reply); else reply();
    } } },
    close: function () {},
    setInterval: function (fn, ms) { timers.push({ fn: fn, ms: ms, on: true }); return timers.length; },
    clearInterval: function (id) { if (timers[id - 1]) timers[id - 1].on = false; },
    clock: function () { return clock; }
};
page.window = page;
var app = vm.createContext(page);
vm.runInContext('Date.now = clock;', app);
vm.runInContext(script, app, { filename: 'index.html' });

function settle() { return new Promise(function (r) { setImmediate(r); }); }
function fire(ms) { timers.slice().forEach(function (t) { if (t.on && t.ms === ms) t.fn(); }); }
function advance(ms) { clock += ms; }
function feed(text) { log += text; }
function holdLaunch(on) { hold = on; if (!on) held.splice(0).forEach(function (r) { r(); }); }
function start(act) { app.run(act); return settle(); }
function progress() { return byId.progtext.textContent; }
function verdict() { return byId.verdict.innerHTML; }
function say(x) { console.log(x); }

var scenario = new Function('app', 'start', 'feed', 'fire', 'advance', 'holdLaunch', 'settle',
    'progress', 'verdict', 'say', 'return (async function () {' + process.argv[3] + '})();');
settle().then(function () {
    return scenario(app, start, feed, fire, advance, holdLaunch, settle, progress, verdict, say);
}).catch(function (e) { console.error(e); process.exit(1); });
EOF
    "$T_NODE" "$T_TMP/page.js" "$OYG_SRC/app/index.html" "$1"
}

test_apply_says_installing_toolkit_until_harden_starts() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_app '
        await start("apply");
        feed("[install] installing files to /var/lib/own-your-glass\n");
        advance(1000); fire(900); say(progress());
        feed("[install] installing boot hook at /x\n\n== install complete ==\n");
        advance(1000); fire(900); say(progress());
        feed("\n== capture: harden ==\nOK fine\n");
        advance(1000); fire(900); say(progress());
    ') || fail "$out"
    assert_eq "$out" "Installing toolkit · 1s
Installing toolkit · 2s
Hardening capture 1 of 12 · 3s"
}

test_apply_label_before_any_output_is_unchanged() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_app 'await start("apply"); fire(900); say(progress());') || fail "$out"
    assert_eq "$out" "Installing and hardening · 0s"
}

test_other_jobs_never_say_installing_toolkit() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_app '
        await start("revert-all");
        feed("[install] stray line\n"); advance(1000); fire(900); say(progress());
    ') || fail "$out"
    assert_eq "$out" "Undo hardening · 1s"
}

# The backstop must not end a new job with the old job's deadline before
# the new job's launch call returns.
test_a_finished_jobs_deadline_does_not_end_the_next_job() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_app '
        await start("check");
        feed("SYSTEM|OK|x\n@@EXIT:0\n"); fire(900); await settle();
        say("after check: busy=" + app.busy);
        advance(120000);
        holdLaunch(true);
        await start("apply");
        fire(2000); await settle();
        say("apply: busy=" + app.busy + " " + verdict());
        holdLaunch(false); await settle();
        say("apply launched: busy=" + app.busy);
    ') || fail "$out"
    assert_eq "$out" "after check: busy=false
apply: busy=true <b>running</b> Apply hardening&hellip;
apply launched: busy=true"
}

test_the_backstop_still_ends_a_job_that_never_exits() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_app '
        await start("check");
        advance(59000); fire(2000); say("at 59s: busy=" + app.busy);
        advance(2000); fire(2000); await settle(); say("at 61s: busy=" + app.busy);
    ') || fail "$out"
    assert_eq "$out" "at 59s: busy=true
at 61s: busy=false"
}
