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
