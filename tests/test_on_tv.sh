#!/bin/sh
# tests/on-tv.sh against a stub ssh that plays the TV.

T_ON_TV_NODE=$(command -v node 2>/dev/null)
T_ON_TV_DASH=$(command -v dash 2>/dev/null)

# A copy of on-tv.sh in a repo of its own, whose build only writes the
# package: a run never touches the real dist/.
_on_tv_repo() {
    [ -n "$T_ON_TV_NODE" ] || skip "needs node"
    R=$T_TMP/repo
    mkdir -p "$R/tests" "$R/scripts" "$R/app" "$R/dist"
    cp "$OYG_SRC/tests/on-tv.sh" "$R/tests/"
    printf '{ "version": "1.2.3" }\n' >"$R/app/appinfo.json"
    printf ': >"%s/dist/org.ownyourglass.control-1.2.3.ipk"\n' "$R" >"$R/scripts/build-app.sh"
    ln -s "$T_ON_TV_NODE" "$T_BIN/node"
    stub shasum 'echo 0123abcd -'
    stub python3 'echo $$ >"$T_TMP/server.pid"; exec sleep 30'
    OYG_TV=root@tv OYG_TV_LOGS=$T_TMP/logs
    export OYG_TV OYG_TV_LOGS
}

# $1: the case branches for the commands of the test; the rest answer as a
# TV with the screen off and the app installed.
_on_tv_ssh() {
    stub ssh "case \"\$*\" in
$1
*getPowerState*) echo '\"state\": \"Screen Off\"' ;;
*'tar czf'*) echo backup ;;
*SSH_CLIENT*) echo 192.0.2.10 ;;
*'sh -s --'*) cat >/dev/null; echo '\"finished\": true' ;;
*appinfo.json*) echo '\"version\": \"1.2.3\"' ;;
esac"
}

test_on_tv_status_fails_when_the_tv_does_not_answer() {
    _on_tv_repo
    _on_tv_ssh '*status-fast.sh*) exit 255 ;;'
    if sh "$R/tests/on-tv.sh" status >"$T_TMP/out" 2>&1; then
        fail "status passed with no answer: $(cat "$T_TMP/out")"
    fi
    assert_contains "$(cat "$T_TMP/out")" "status failed"
}

test_on_tv_status_fails_when_it_prints_no_status_line() {
    _on_tv_repo
    _on_tv_ssh '*status-fast.sh*) echo "sh: status-fast.sh: not found" ;;'
    if sh "$R/tests/on-tv.sh" status >"$T_TMP/out" 2>&1; then
        fail "status passed with no status line: $(cat "$T_TMP/out")"
    fi
}

test_on_tv_refuses_to_change_the_tv_when_the_screen_cannot_be_read() {
    _on_tv_repo
    _on_tv_ssh '*getPowerState*) ;;'
    if sh "$R/tests/on-tv.sh" install >"$T_TMP/out" 2>&1; then
        fail "install ran without knowing what is on screen"
    fi
    assert_contains "$(cat "$T_TMP/out")" "cannot tell what is on screen"
    assert_not_contains "$(calls)" "tar czf" "it backed up, so it went on"
}

test_on_tv_install_brackets_an_ipv6_address_in_the_package_url() {
    _on_tv_repo
    _on_tv_ssh '*SSH_CLIENT*) echo ::1 ;;'
    sh "$R/tests/on-tv.sh" install >"$T_TMP/out" 2>&1 || fail "install failed: $(cat "$T_TMP/out")"
    assert_contains "$(calls)" "http://[::1]:8765/org.ownyourglass.control-1.2.3.ipk"
    assert_contains "$(calls)" "python3 -m http.server 8765 --bind ::1"
}

# dash runs no EXIT trap when a signal ends the script.
test_on_tv_stops_the_package_server_when_it_is_stopped() {
    _on_tv_repo
    [ -n "$T_ON_TV_DASH" ] || skip "needs dash"
    _on_tv_ssh "*'sh -s --'*) cat >/dev/null; : >\"\$T_TMP/installing\"; sleep 2 ;;"
    "$T_ON_TV_DASH" "$R/tests/on-tv.sh" install >"$T_TMP/out" 2>&1 &
    run=$!
    n=0
    until [ -f "$T_TMP/installing" ]; do
        n=$((n + 1))
        [ "$n" -lt 100 ] || fail "install never reached the TV: $(cat "$T_TMP/out")"
        sleep 0.1
    done
    kill -TERM "$run"
    wait "$run"
    server=$(cat "$T_TMP/server.pid")
    n=0
    while t_alive "$server"; do
        n=$((n + 1))
        [ "$n" -lt 30 ] || { kill "$server"; fail "the package server still runs"; }
        sleep 0.1
    done
}
