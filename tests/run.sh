#!/bin/sh
# sh tests/run.sh [tests/test_x.sh ...]; dash too. tests/all.sh runs it in sh,
# dash and BusyBox containers, where the tests that write to real TV paths run.

T_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
OYG_SRC=$(dirname -- "$T_DIR")
export T_DIR OYG_SRC

[ $# -gt 0 ] || set -- "$T_DIR"/test_*.sh

# One line per test, then "@@ <passed> <failed> <skipped>". In a container it
# runs in the main shell: its variables keep to their own prefix.
run_file() {
    _f_pass=0 _f_skip=0 _f_fail=0
    _f_name=$(basename "$1" .sh)
    # shellcheck disable=SC2013 # function names have no spaces
    for _f_t in $(sed -n 's/^\(test_[A-Za-z0-9_]*\)[[:space:]]*()[[:space:]]*{.*/\1/p' "$1"); do
        if [ -e "$results/stopping" ] || [ ! -d "$results" ]; then
            break
        fi
        # shellcheck source=/dev/null
        if _f_out=$( (. "$T_DIR/lib.sh" && . "$1" && t_setup && "$_f_t") 2>&1 ); then
            case $_f_out in
                *SKIP:*)
                    _f_skip=$((_f_skip + 1))
                    printf 'skip    %s: %s (%s)\n' "$_f_name" "$_f_t" "${_f_out##*SKIP: }" ;;
                *)
                    _f_pass=$((_f_pass + 1))
                    printf 'ok      %s: %s\n' "$_f_name" "$_f_t" ;;
            esac
        else
            _f_fail=$((_f_fail + 1))
            printf 'not ok  %s: %s\n' "$_f_name" "$_f_t"
            printf '%s\n' "$_f_out" | sed 's/^/        /'
        fi
    done
    printf '@@ %d %d %d\n' "$_f_pass" "$_f_fail" "$_f_skip"
}

results=$(mktemp -d "${TMPDIR:-/tmp}/oyg-run.XXXXXX") || exit 1
trap 'rm -rf "$results"' EXIT
# A job started with & ignores Ctrl-C in a script: the test files still
# running see the flag and stop before their next test. bash runs no trap
# while another one runs, so the waiting is left to the main flow.
stop() {
    : >"$results/stopping"
    trap 'exit 130' HUP INT TERM
    printf 'run.sh: stopping once the tests running now have ended (again: stop without waiting)\n' >&2
}
trap stop HUP INT TERM

# In a container the files share the real TV paths, so one at a time there.
n=0
for f in "$@"; do
    n=$((n + 1))
    if [ "${OYG_TEST_CONTAINER:-0}" = "1" ]; then
        run_file "$f" >"$results/$n" 2>&1
    else
        run_file "$f" >"$results/$n" 2>&1 &
    fi
done
wait
if [ -e "$results/stopping" ]; then
    wait
    exit 130
fi
trap 'exit 130' HUP INT TERM

pass=0 fail=0 skipped=0
i=0
for f in "$@"; do
    i=$((i + 1))
    grep -v '^@@ ' "$results/$i"
    set -- $(sed -n 's/^@@ //p' "$results/$i")
    if [ $# -eq 3 ]; then
        pass=$((pass + $1)) fail=$((fail + $2)) skipped=$((skipped + $3))
    else
        fail=$((fail + 1))
        printf 'not ok  %s: the file stopped before its last test\n' "$(basename "$f" .sh)"
    fi
done

printf '\n%d passed, %d failed, %d skipped\n' "$pass" "$fail" "$skipped"
[ "$fail" -eq 0 ]
