#!/bin/sh
# tests/all.sh, run on a copy with a run.sh and a docker of its own.

# $1: the body of the run.sh that all.sh starts.
_all_copy() {
    echo | xargs -P 1 -n 1 sh -c : 2>/dev/null || skip "needs xargs -P, as all.sh does"
    # A test run by tests/all.sh inherits its OUT and OYG_ALL_ID.
    unset OYG_ALL_ID OUT
    TMPDIR=$T_TMP/tmp
    export TMPDIR
    mkdir "$TMPDIR"
    RA=$T_TMP/ra
    mkdir -p "$RA/tests"
    cp "$OYG_SRC/tests/all.sh" "$RA/tests/"
    : >"$RA/tests/test_x.sh"
    printf '%s\n' "$1" >"$RA/tests/run.sh"
}

_all_passes='echo "1 passed, 0 failed, 0 skipped"'

_all_left_nothing() {
    assert_eq "$(ls "$TMPDIR")" "" "all.sh left its folder behind"
}

test_all_stops_every_runner_when_it_is_stopped() {
    _all_copy 'trap ": >\"$T_TMP/run-stopped\"; exit 130" TERM
sleep 30 & echo $! >>"$T_TMP/sleepers"
: >"$T_TMP/run-started"
wait $!'
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        : >"$RA/tests/test_$i.sh"
    done
    stub docker 'case $1 in
info) exit 0 ;;
run) trap "sleep 1; : >\"$T_TMP/created.$$\"; : >\"$T_TMP/stopped.$$\"; exit 130" TERM
    : >"$T_TMP/container.$$"
    sleep 30 & echo $! >>"$T_TMP/sleepers"
    wait $! ;;
ps) ls "$T_TMP" | sed -n "s/^created\\.//p" ;;
rm) for id in "$@"; do rm -f "$T_TMP/created.$id"; done ;;
esac'
    "${_all_sh:-sh}" "$RA/tests/all.sh" >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/run-started"
    t_wait_for "$T_TMP/container.*"
    kill -TERM "$run"
    wait "$run"
    assert_eq "$?" "130"
    [ -e "$T_TMP/run-stopped" ] || fail "the sh runner was not stopped"
    assert_contains "$(calls)" "docker ps -aq --filter label=oyg-all="
    sleep 2
    started=$(ls "$T_TMP" | grep -c '^container\.')
    assert_eq "$(ls "$T_TMP" | grep -c '^stopped\.')" "$started" "containers left running"
    sleep 2
    assert_eq "$(ls "$T_TMP" | grep -c '^container\.')" "$started" "containers started after the stop"
    assert_eq "$(ls "$T_TMP" | grep -c '^created\.')" "0" "containers left behind"
    assert_eq "$(cat "$T_TMP/out")" "all.sh: stopping (again: stop without waiting)"
    _all_left_nothing
}

test_all_stops_at_once_on_a_second_signal() {
    _all_copy ''
    cat >"$RA/tests/run.sh" <<'RUN'
trap ': >"$T_TMP/first-term"' TERM
: >"$T_TMP/run-started"
sleep 3 & echo $! >>"$T_TMP/sleepers"
while kill -0 $! 2>/dev/null; do wait $!; done
RUN
    stub docker 'exit 1'
    "${_all_sh:-sh}" "$RA/tests/all.sh" >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/run-started"
    start=$(date +%s)
    kill -TERM "$run"
    t_wait_for "$T_TMP/first-term"
    kill -TERM "$run"
    wait "$run"
    [ $(($(date +%s) - start)) -le 4 ] || fail "all.sh waited for its runners after a second signal"
    _all_left_nothing
}

# Each signal reaches docker too, as a Ctrl-C reaches every process in front.
test_all_can_be_stopped_while_docker_hangs() {
    _all_copy ''
    cat >"$RA/tests/run.sh" <<'RUN'
sleep 30 & echo $! >>"$T_TMP/sleepers"
wait $!
RUN
    stub docker 'case $1 in
info) exit 0 ;;
run) sleep 30 & echo $! >>"$T_TMP/sleepers"; : >"$T_TMP/container"; wait $! ;;
ps) echo $$ >>"$T_TMP/sleepers"; echo $$ >"$T_TMP/ps.new"; mv "$T_TMP/ps.new" "$T_TMP/ps.pid"; exec sleep 10 ;;
esac'
    "${_all_sh:-sh}" "$RA/tests/all.sh" >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/container"
    kill -TERM "$run"
    for i in 2 3; do
        t_wait_for "$T_TMP/ps.pid"
        ps=$(cat "$T_TMP/ps.pid")
        rm "$T_TMP/ps.pid"
        kill -TERM "$run" "$ps"
    done
    start=$(date +%s)
    wait "$run"
    assert_eq "$?" "130"
    [ $(($(date +%s) - start)) -le 2 ] || fail "all.sh ran on after a third signal"
    _all_left_nothing
}

# date is slow here, so the sh runner starts only after all.sh began to stop.
test_all_stops_a_runner_that_starts_while_it_stops() {
    _all_copy ''
    cat >"$RA/tests/run.sh" <<'RUN'
sleep 2 & echo $! >>"$T_TMP/sleepers"
wait $!
: >"$T_TMP/run-finished"
RUN
    stub date 'sleep 1; exec "$T_TMP/bin/date" "$@"'
    stub docker 'case $1 in info) kill -TERM $PPID ;; esac; exit 1'
    "${_all_sh:-sh}" "$RA/tests/all.sh" >"$T_TMP/out" 2>&1
    assert_eq "$?" "130"
    sleep 3
    [ ! -e "$T_TMP/run-finished" ] || fail "a runner that started while all.sh stopped ran on"
}

test_all_says_docker_is_not_running() {
    _all_copy "$_all_passes"
    stub docker 'exit 1'
    sh "$RA/tests/all.sh" >"$T_TMP/out" 2>&1 && fail "all.sh passed without the BusyBox runs"
    assert_contains "$(cat "$T_TMP/out")" "busybox-1.37   not run (docker is not running)"
}

test_all_takes_test_files_by_absolute_path() {
    _all_copy "$_all_passes"
    stub docker "case \$1 in info) exit 0 ;; run) $_all_passes ;; esac"
    sh "$RA/tests/all.sh" "$RA/tests/test_x.sh" >"$T_TMP/out" 2>&1
    assert_contains "$(calls)" "busybox:1.37 sh tests/run.sh tests/test_x.sh"
}

test_all_takes_a_test_file_through_another_path_to_the_repo() {
    _all_copy "$_all_passes"
    stub docker "case \$1 in info) exit 0 ;; run) $_all_passes ;; esac"
    ln -s "$RA" "$T_TMP/link"
    sh "$T_TMP/link/tests/all.sh" "$RA/tests/test_x.sh" >"$T_TMP/out" 2>&1
    assert_contains "$(calls)" "busybox:1.37 sh tests/run.sh tests/test_x.sh"
}

