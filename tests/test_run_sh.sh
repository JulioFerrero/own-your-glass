#!/bin/sh
# tests/run.sh, run on a copy with test files of its own. A test named
# *_in_dash runs it in dash.

T_RUN_DASH=$(command -v dash 2>/dev/null)

# In a container run.sh runs its files one at a time; these tests are about
# the files side by side.
_run_copy() {
    TMPDIR=$T_TMP/tmp OYG_TEST_CONTAINER=0
    export TMPDIR OYG_TEST_CONTAINER
    mkdir -p "$TMPDIR" "$T_TMP/rt/tests"
    cp "$OYG_SRC/tests/run.sh" "$OYG_SRC/tests/lib.sh" "$T_TMP/rt/tests/"
}

_run_left_nothing() {
    assert_eq "$(ls "$TMPDIR")" "" "run.sh or its tests left a folder behind"
}

test_run_stops_the_running_tests_when_it_is_stopped() {
    _run_copy
    printf '%s\n' "test_slow_first() { : >\"$T_TMP/first\"; sleep 2; }" \
        "test_slow_second() { : >\"$T_TMP/second\"; }" >"$T_TMP/rt/tests/test_slow.sh"
    "${_run_sh:-sh}" "$T_TMP/rt/tests/run.sh" >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/first"
    kill -TERM "$run"
    wait "$run"
    assert_eq "$?" "130"
    sleep 3
    [ ! -e "$T_TMP/second" ] || fail "a test started after the runner was stopped"
    _run_left_nothing
}

test_run_stops_the_running_tests_when_it_is_stopped_in_dash() {
    [ -n "$T_RUN_DASH" ] || skip "needs dash"
    _run_sh=$T_RUN_DASH
    test_run_stops_the_running_tests_when_it_is_stopped
}

test_run_waits_for_what_a_test_leaves_running_before_the_next_test() {
    _run_copy
    printf '%s\n' 'test_left_a() { (sleep 1; echo "SKIP: leftover") & }' \
        'test_left_b() { sleep 2; }' >"$T_TMP/rt/tests/test_left.sh"
    sh "$T_TMP/rt/tests/run.sh" >"$T_TMP/out" 2>&1
    assert_contains "$(cat "$T_TMP/out")" "skip    test_left: test_left_a (leftover)"
    assert_contains "$(cat "$T_TMP/out")" "ok      test_left: test_left_b"
}

test_run_stops_at_once_on_a_second_signal() {
    _run_copy
    printf '%s\n' "test_hang_a() { echo \"\$T_TMP\" >\"$T_TMP/hanging\"; sleep 5; }" >"$T_TMP/rt/tests/test_hang.sh"
    "${_run_sh:-sh}" "$T_TMP/rt/tests/run.sh" >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/hanging"
    kill -TERM "$run"
    # Two signals that come before the shell handles the first count as one.
    t_wait_for "$TMPDIR/oyg-run.*/stopping"
    start=$(date +%s)
    kill -TERM "$run"
    wait "$run"
    [ $(($(date +%s) - start)) -le 2 ] || fail "run.sh waited for the test after a second signal"
    # The test left running reaches its tools through links into this T_TMP.
    n=0
    while [ -d "$(cat "$T_TMP/hanging")" ]; do
        n=$((n + 1))
        [ "$n" -lt 10 ] || fail "the test left running never cleaned up"
        sleep 1
    done
    _run_left_nothing
}

test_run_stops_at_once_on_a_second_signal_in_dash() {
    [ -n "$T_RUN_DASH" ] || skip "needs dash"
    _run_sh=$T_RUN_DASH
    test_run_stops_at_once_on_a_second_signal
}

test_run_ends_with_130_on_a_signal_while_it_sums_up() {
    _run_copy
    printf '%s\n' 'test_quick_a() { :; }' >"$T_TMP/rt/tests/test_quick.sh"
    stub grep ': >"$T_TMP/summing"; sleep 2 & echo $! >>"$T_TMP/sleepers"; wait $!'
    "${_run_sh:-sh}" "$T_TMP/rt/tests/run.sh" >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/summing"
    kill -TERM "$run"
    wait "$run"
    assert_eq "$?" "130"
    _run_left_nothing
}
