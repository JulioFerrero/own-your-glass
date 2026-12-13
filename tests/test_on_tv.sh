#!/bin/sh
# tests/on-tv.sh against a stub ssh that plays the TV.

T_ON_TV_NODE=$(command -v node 2>/dev/null)
T_ON_TV_DASH=$(command -v dash 2>/dev/null)
T_ON_TV_TAR=$(command -v tar 2>/dev/null)
T_ON_TV_GZIP=$(command -v gzip 2>/dev/null)

# A copy of on-tv.sh in a repo of its own, whose build only writes the
# package: a run never touches the real dist/.
_on_tv_repo() {
    [ -n "$T_ON_TV_TAR" ] && [ -n "$T_ON_TV_GZIP" ] || skip "needs tar and gzip"
    R=$T_TMP/repo
    mkdir -p "$R/tests" "$R/scripts" "$R/app" "$R/dist" "$T_TMP/tv/var/lib/own-your-glass"
    cp "$OYG_SRC/tests/on-tv.sh" "$R/tests/"
    cp "$OYG_SRC/app/index.html" "$R/app/"
    printf '{ "version": "1.2.3" }\n' >"$R/app/appinfo.json"
    printf ': >"%s/dist/org.ownyourglass.control-1.2.3.ipk"\n' "$R" >"$R/scripts/build-app.sh"
    ln -s "$T_ON_TV_TAR" "$T_BIN/tar"
    # BusyBox and GNU tar run gzip as a program of its own.
    ln -s "$T_ON_TV_GZIP" "$T_BIN/gzip"
    echo "mic.applied=1" >"$T_TMP/tv/var/lib/own-your-glass/state"
    (cd "$T_TMP/tv" && tar czf "$T_TMP/backup.tgz" var) && [ -s "$T_TMP/backup.tgz" ] ||
        fail "could not build the TV's backup"
    stub shasum 'echo 0123abcd -'
    stub python3 'echo $$ >>"$T_TMP/sleepers"; echo $$ >"$T_TMP/server.new"; mv "$T_TMP/server.new" "$T_TMP/server.pid"; exec sleep 30'
    OYG_TV=root@tv OYG_TV_LOGS=$T_TMP/logs
    export OYG_TV OYG_TV_LOGS
}

_on_tv_node() {
    [ -n "$T_ON_TV_NODE" ] || skip "needs node"
    ln -s "$T_ON_TV_NODE" "$T_BIN/node"
}

# $1: the case branches for the commands of the test; the rest answer as a
# TV with the screen off, the app installed, and every run finished with 0.
_on_tv_ssh() {
    stub ssh "case \"\$*\" in
$1
*getPowerState*) echo '\"state\": \"Screen Off\"' ;;
*'tar czf'*) cat \"\$T_TMP/backup.tgz\" ;;
*SSH_CLIENT*) echo 192.0.2.10 ;;
*'sh -s --'*) cat >/dev/null; echo '\"finished\": true' ;;
*appinfo.json*) echo '\"version\": \"1.2.3\"' ;;
*status-fast.sh*) echo 'MIC|OK|no microphone path open' ;;
*nohup*) echo 4242 ;;
*'kill -0'*) echo done ;;
*'cat /tmp/oyg-on-tv/'*) echo '@@EXIT 0' ;;
esac"
}

_on_tv() {
    sh "$R/tests/on-tv.sh" "$@" >"$T_TMP/out" 2>&1
}

test_on_tv_status_fails_when_the_tv_does_not_answer() {
    _on_tv_repo
    _on_tv_ssh '*status-fast.sh*) exit 255 ;;'
    _on_tv status && fail "status passed with no answer: $(cat "$T_TMP/out")"
    assert_contains "$(cat "$T_TMP/out")" "status failed"
}

test_on_tv_status_fails_when_it_prints_no_status_line() {
    _on_tv_repo
    _on_tv_ssh '*status-fast.sh*) echo "sh: status-fast.sh: not found" ;;'
    _on_tv status && fail "status passed with no status line: $(cat "$T_TMP/out")"
    return 0
}

test_on_tv_status_runs_without_node() {
    _on_tv_repo
    _on_tv_ssh ''
    _on_tv status || fail "status failed: $(cat "$T_TMP/out")"
    assert_contains "$(cat "$T_TMP/out")" "status: 1 OK"
}

test_on_tv_refuses_to_change_the_tv_when_the_screen_cannot_be_read() {
    _on_tv_repo
    _on_tv_ssh '*getPowerState*) ;;'
    _on_tv install && fail "install ran without knowing what is on screen"
    assert_contains "$(cat "$T_TMP/out")" "cannot tell what is on screen"
    assert_not_contains "$(calls)" "tar czf" "it backed up, so it went on"
}

test_on_tv_runs_while_the_tv_is_in_standby() {
    _on_tv_repo
    _on_tv_ssh "*getPowerState*) echo '\"state\": \"Active Standby\"' ;;"
    _on_tv install || fail "install refused in standby: $(cat "$T_TMP/out")"
}

test_on_tv_keeps_a_readable_backup_of_the_tv() {
    _on_tv_repo
    _on_tv_ssh ''
    _on_tv install || fail "install failed: $(cat "$T_TMP/out")"
    assert_contains "$(cat "$T_TMP/out")" "backup: $T_TMP/logs/backup.tgz"
    assert_contains "$(tar tzf "$T_TMP/logs/backup.tgz")" "var/lib/own-your-glass/state"
}

test_on_tv_stops_when_the_backup_fails() {
    _on_tv_repo
    _on_tv_ssh "*'tar czf'*) echo partial; exit 1 ;;"
    _on_tv install && fail "install went on without a backup"
    assert_contains "$(cat "$T_TMP/out")" "could not back up"
    assert_not_contains "$(calls)" "python3" "it went on to install"
}

test_on_tv_stops_when_the_backup_is_not_an_archive() {
    _on_tv_repo
    _on_tv_ssh "*'tar czf'*) echo 'tar: short read' ;;"
    _on_tv install && fail "install went on with a broken backup"
    assert_contains "$(cat "$T_TMP/out")" "not a readable archive"
}

test_on_tv_goes_on_when_the_tv_has_nothing_to_back_up() {
    _on_tv_repo
    _on_tv_ssh "*'tar czf'*) ;;"
    _on_tv install || fail "install refused a TV with nothing to back up: $(cat "$T_TMP/out")"
    assert_contains "$(cat "$T_TMP/out")" "nothing on the TV to back up"
}

test_on_tv_install_stops_when_the_tv_does_not_say_our_address() {
    _on_tv_repo
    _on_tv_ssh '*SSH_CLIENT*) ;;'
    _on_tv install && fail "install went on without our address"
    assert_contains "$(cat "$T_TMP/out")" "which address"
    assert_not_contains "$(calls)" "python3" "it served the package anyway"
}

test_on_tv_install_brackets_an_ipv6_address_in_the_package_url() {
    _on_tv_repo
    _on_tv_ssh '*SSH_CLIENT*) echo ::1 ;;'
    _on_tv install || fail "install failed: $(cat "$T_TMP/out")"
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
    t_wait_for "$T_TMP/installing"
    kill -TERM "$run"
    wait "$run"
    server=$(cat "$T_TMP/server.pid")
    [ -n "$server" ] || fail "the package server never started"
    n=0
    while t_alive "$server"; do
        n=$((n + 1))
        [ "$n" -lt 5 ] || fail "the package server still runs"
        sleep 1
    done
}

test_on_tv_check_reports_the_exit_of_the_run_on_the_tv() {
    _on_tv_repo
    _on_tv_node
    _on_tv_ssh "*'cat /tmp/oyg-on-tv/'*) echo 'MIC|OK|fine'; echo '@@EXIT 3' ;;"
    _on_tv check && fail "check passed with exit 3"
    assert_contains "$(cat "$T_TMP/out")" "check: exit 3"
}

test_on_tv_a_button_stops_waiting_when_its_run_dies_on_the_tv() {
    _on_tv_repo
    _on_tv_node
    _on_tv_ssh "*'kill -0'*) echo gone ;;"
    OYG_TV_TIMEOUT=60 _on_tv check && fail "check passed although its run died"
    assert_contains "$(cat "$T_TMP/out")" "stopped on the TV without finishing"
}

test_on_tv_says_the_run_goes_on_when_it_is_stopped_during_a_button() {
    _on_tv_repo
    _on_tv_node
    _on_tv_ssh "*'kill -0'*) : >\"\$T_TMP/polled\"; echo running ;;"
    sh "$R/tests/on-tv.sh" check >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/polled"
    kill -TERM "$run"
    wait "$run"
    assert_contains "$(cat "$T_TMP/out")" "check goes on running on the TV"
}

test_on_tv_checks_every_step_name_before_it_starts() {
    _on_tv_repo
    _on_tv_node
    _on_tv_ssh ''
    _on_tv status nope && fail "a run with an unknown step passed"
    assert_contains "$(cat "$T_TMP/out")" "no step or app button named nope"
    assert_not_contains "$(calls)" "status-fast.sh" "status ran before the bad name was seen"
    [ ! -d "$T_TMP/logs" ] || fail "a run that never started left a log folder"
}

test_on_tv_help_lists_every_app_button() {
    help=$(sh "$OYG_SRC/tests/on-tv.sh" --help 2>&1)
    assert_contains "$help" "unless OYG_TV_FORCE=1."
    assert_eq "$(sh "$OYG_SRC/tests/on-tv.sh" 2>&1)" "$help" "the help without arguments"
    for act in $(grep -o 'data-act="[^"]*"' "$OYG_SRC/app/index.html" | cut -d'"' -f2); do
        case " $(printf '%s' "$help" | tr '\n' ' ') " in
            *" $act "*) ;;
            *) fail "on-tv.sh --help does not list the $act button" ;;
        esac
    done
}
