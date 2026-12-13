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

# store-open may wait 60 s for another dns.sh run, then replace the sink: a
# Close queued behind it must not start first.
test_open_is_not_cut_short_by_the_backstop() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_app '
        await start("store-open");
        advance(90000); fire(2000); say("at 90s: busy=" + app.busy);
        advance(31000); fire(2000); await settle(); say("at 121s: busy=" + app.busy);
    ') || fail "$out"
    assert_eq "$out" "at 90s: busy=true
at 121s: busy=false"
}

# $1: the scenario's last lines; each button of the page is in acts.
_app_buttons() {
    acts=$(grep -o 'data-act="[^"]*"' "$OYG_SRC/app/index.html" | cut -d'"' -f2 | tr '\n' ' ')
    _app "var acts = '$acts'.trim().split(' '); $1"
}

test_every_button_has_a_command_and_a_label() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_app_buttons '
        acts.forEach(function (a) {
            if (typeof app.cmdFor(a, "/d") !== "string" || !app.LABEL[a]) say("incomplete: " + a);
        });
        say(acts.length + " buttons");
    ') || fail "$out"
    assert_not_contains "$out" "incomplete"
    assert_contains "$out" " buttons"
}

# The app's command, run with dns.sh replaced by one that exits with $1.
_store_open_with() {
    cmd=$(_app_buttons "say(app.cmdFor('store-open', '$T_TMP/d'))") || fail "$cmd"
    mkdir -p "$T_TMP/d/toolkit/scripts"
    printf 'echo "dns.sh $*"\nexit %s\n' "$1" >"$T_TMP/d/toolkit/scripts/dns.sh"
    stub luna-send
    sh -c "$cmd" >"$T_TMP/out" 2>&1
}

test_open_starts_the_lg_store_once_it_is_unblocked() {
    [ -n "$T_NODE" ] || skip "needs node"
    _store_open_with 0 || fail "the command failed: $(cat "$T_TMP/out")"
    assert_contains "$(cat "$T_TMP/out")" "dns.sh store-open 15"
    assert_eq "$(calls)" 'luna-send -n 1 luna://com.webos.applicationManager/launch {"id":"com.webos.app.discovery"}'
}

test_open_does_not_start_the_lg_store_when_unblocking_fails() {
    [ -n "$T_NODE" ] || skip "needs node"
    _store_open_with 1 && fail "the command hid the failure"
    assert_eq "$(calls)" ""
}

test_the_lg_store_buttons_run_dns_sh() {
    [ -n "$T_NODE" ] || skip "needs node"
    out=$(_app_buttons '
        say(acts.indexOf("store-open") >= 0 && acts.indexOf("store-close") >= 0);
        say(app.cmdFor("store-open", "/d"));
        say(app.cmdFor("store-close", "/d"));
        say(/15 minutes and starts it/.test(app.hintFor("store-open")) && /security\.lgtvsdp\.com/.test(app.hintFor("store-open")) && !/blank/.test(app.hintFor("store-open")));
    ') || fail "$out"
    assert_eq "$out" "true
sh /d/toolkit/scripts/dns.sh store-open 15 && luna-send -n 1 luna://com.webos.applicationManager/launch '{\"id\":\"com.webos.app.discovery\"}' </dev/null
sh /d/toolkit/scripts/dns.sh store-close
true"
}
