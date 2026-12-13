#!/bin/sh
# The races of a stop: tests/all.sh while something starts or ends just as it
# stops.

. "$T_DIR/test_all_sh.sh"

test_all_prints_nothing_after_it_has_stopped_at_once() {
    test_all_stops_at_once_on_a_second_signal
    sleep 3
    assert_eq "$(cat "$T_TMP/out")" "all.sh: stopping (again: stop without waiting)"
}

# xargs here starts its runs only once all.sh is stopping.
test_all_starts_no_container_once_it_stops() {
    _all_copy "$_all_passes"
    stub docker 'case $1 in info) exit 0 ;; run) : >"$T_TMP/container.$$" ;; esac'
    stub xargs 'trap : TERM
shift 4
: >"$T_TMP/xargs-started"
n=0
until [ ! -e "$OUT/running" ] || [ "$n" -ge 10 ]; do
    sleep 1
    n=$((n + 1))
done
while read -r f; do "$@" "$f"; done'
    "${_all_sh:-sh}" "$RA/tests/all.sh" >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/xargs-started"
    kill -TERM "$run"
    wait "$run"
    assert_eq "$?" "130"
    assert_eq "$(ls "$T_TMP" | grep -c '^container\.')" "0" "containers started after the stop"
}

test_all_ends_with_130_on_a_signal_while_it_sums_up() {
    _all_copy "$_all_passes"
    stub docker 'exit 1'
    # shellcheck disable=SC2016 # expanded by the stub
    stub awk ': >"$T_TMP/summing"; sleep 2 & echo $! >>"$T_TMP/sleepers"; wait $!; exec "$T_TMP/bin/awk" "$@"'
    "${_all_sh:-sh}" "$RA/tests/all.sh" >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/summing"
    kill -TERM "$run"
    wait "$run"
    assert_eq "$?" "130"
    _all_left_nothing
}

# mkdir is slow here: the runner starts only after a second signal ended all.sh.
test_all_starts_no_runner_once_it_has_ended() {
    _all_copy ': >"$T_TMP/runner-ran"'
    stub docker 'exit 1'
    # shellcheck disable=SC2016 # expanded by the stub
    stub mkdir 'case $* in *oyg-all.*) : >"$T_TMP/starting"; sleep 2 ;; esac; exec "$T_TMP/bin/mkdir" "$@"'
    "${_all_sh:-sh}" "$RA/tests/all.sh" >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/starting"
    kill -TERM "$run"
    n=0
    until grep -q 'all.sh: stopping' "$T_TMP/out"; do
        n=$((n + 1))
        [ "$n" -lt 10 ] || fail "all.sh never began to stop"
        sleep 1
    done
    kill -TERM "$run"
    wait "$run"
    assert_eq "$?" "130"
    sleep 3
    [ ! -e "$T_TMP/runner-ran" ] || fail "a runner ran after all.sh had ended"
    _all_left_nothing
}

# all.sh's sleep 1 is long here: all.sh waits in it once its runners have ended.
test_all_forgets_a_runner_once_it_has_ended() {
    _all_copy 'sleep 30 & echo $! >>"$T_TMP/sleepers"
: >"$T_TMP/run-started"
wait $!'
    stub docker 'exit 1'
    # shellcheck disable=SC2016 # expanded by the stub
    stub sleep 'if [ "$*" = 1 ] && [ -n "${OYG_ALL_ID:-}" ]; then : >"$T_TMP/ending"; exec "$T_TMP/bin/sleep" 3; fi; exec "$T_TMP/bin/sleep" "$@"'
    "${_all_sh:-sh}" "$RA/tests/all.sh" >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/run-started"
    kill -TERM "$run"
    t_wait_for "$T_TMP/ending"
    assert_eq "$(ls "$TMPDIR"/oyg-all.* | grep '\.pid$')" "" "all.sh still names runners that have ended"
    wait "$run"
    assert_eq "$?" "130"
}

# cat removes the PID file here, as when the runner ends while all.sh reads it.
test_all_stays_quiet_about_a_runner_that_ends_as_it_stops() {
    _all_copy ': >"$T_TMP/run-started"
sleep 2 & echo $! >>"$T_TMP/sleepers"
wait $!'
    stub docker 'exit 1'
    # shellcheck disable=SC2016 # expanded by the stub
    stub cat 'case $1 in *.pid) rm -f "$1" ;; esac; exec "$T_TMP/bin/cat" "$@"'
    "${_all_sh:-sh}" "$RA/tests/all.sh" >"$T_TMP/out" 2>&1 &
    run=$!
    t_wait_for "$T_TMP/run-started"
    kill -TERM "$run"
    wait "$run"
    assert_eq "$?" "130"
    assert_eq "$(cat "$T_TMP/out")" "all.sh: stopping (again: stop without waiting)"
}
