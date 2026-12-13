#!/bin/sh
# The stop tests of test_all_sh.sh, with all.sh run in dash.

T_ALL_DASH=$(command -v dash 2>/dev/null)
. "$T_DIR/test_all_sh.sh"

test_all_stops_every_runner_when_it_is_stopped_in_dash() {
    [ -n "$T_ALL_DASH" ] || skip "needs dash"
    _all_sh=$T_ALL_DASH
    test_all_stops_every_runner_when_it_is_stopped
}

test_all_stops_at_once_on_a_second_signal_in_dash() {
    [ -n "$T_ALL_DASH" ] || skip "needs dash"
    _all_sh=$T_ALL_DASH
    test_all_stops_at_once_on_a_second_signal
}

test_all_can_be_stopped_while_docker_hangs_in_dash() {
    [ -n "$T_ALL_DASH" ] || skip "needs dash"
    _all_sh=$T_ALL_DASH
    test_all_can_be_stopped_while_docker_hangs
}

test_all_stops_a_runner_that_starts_while_it_stops_in_dash() {
    [ -n "$T_ALL_DASH" ] || skip "needs dash"
    _all_sh=$T_ALL_DASH
    test_all_stops_a_runner_that_starts_while_it_stops
}
