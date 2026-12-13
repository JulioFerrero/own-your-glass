#!/bin/sh
# Every check at once: sh, dash and the BusyBox shells of webOS 4 (1.24, so
# 1.25 here) and webOS 10 (1.35, so 1.37), where the tests that write to real
# TV paths run.
#   sh tests/all.sh [tests/test_x.sh ...]

REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
# The containers see the repo at /oyg: every path becomes relative to it.
n=$#
while [ "$n" -gt 0 ]; do
    a=$1
    shift
    n=$((n - 1))
    d=$(CDPATH='' cd -- "$(dirname -- "$a")" 2>/dev/null && pwd -P) ||
        { printf 'all.sh: no folder %s\n' "$(dirname -- "$a")" >&2; exit 64; }
    a=$d/$(basename -- "$a")
    case $a in
        "$REPO"/*) set -- "$@" "${a#"$REPO"/}" ;;
        *) printf 'all.sh: %s is not in %s\n' "$a" "$REPO" >&2; exit 64 ;;
    esac
done
cd "$REPO" || exit 1
[ $# -gt 0 ] || set -- tests/test_*.sh

OUT=$(mktemp -d "${TMPDIR:-/tmp}/oyg-all.XXXXXX") || exit 1
trap 'rm -rf "$OUT"' EXIT
# Gone once a stop began, or once all.sh has ended and $OUT with it.
: >"$OUT/running"
OYG_ALL_ID=$$
export REPO OUT OYG_ALL_ID

rm_containers() {
    _ids=$(docker ps -aq --filter "label=oyg-all=$OYG_ALL_ID" 2>/dev/null)
    [ -z "$_ids" ] || docker rm -f $_ids >/dev/null 2>&1
}

kill_runs() {
    for _p in "$OUT"/*.pid "$OUT"/*/*.pid; do
        _pid=$(cat "$_p" 2>/dev/null) && kill "$_pid" 2>/dev/null
    done
}

# A job started with & ignores Ctrl-C in a script: the runners and the docker
# runs still running get a TERM, and one that starts meanwhile finds no running
# file. bash runs no trap while another one runs, so the waiting is left to the
# main flow.
stop() {
    rm -f "$OUT/running"
    trap stop_now HUP INT TERM
    printf 'all.sh: stopping (again: stop without waiting)\n' >&2
    kill_runs
}

# A signal caught here, not ignored, still reaches a docker that hangs: an
# ignored one stays ignored in every command started after it. No exit in this
# trap: bash runs it only as stop_now exits, and then skips the EXIT trap.
stop_now() {
    trap : HUP INT TERM
    kill_runs
    rm_containers
    exit 130
}
trap stop HUP INT TERM

# timed <runner> <command...>: output goes to $OUT/<runner>/, seconds to
# $OUT/<runner>.secs, and the command's PID to $OUT/<runner>.pid while it runs.
# bash reports a job killed by a signal on stderr, even in a script, and as soon
# as it ends: everything from the start to the wait keeps it off the screen.
# A job that has only just started may not get its TERM in time (bash 3.2, the
# sh of macOS, can lose it), so a job looks for the running file itself first.
timed() {
    _t_name=$1
    shift
    mkdir "$OUT/$_t_name" 2>/dev/null || return 0
    _t_start=$(date +%s)
    {
        (
            [ -e "$OUT/running" ] || exit 130
            "$@"
        ) 2>&3 3>&- &
        echo $! >"$OUT/$_t_name.pid"
        [ -e "$OUT/running" ] || kill $!
        wait $!
    } 3>&2 2>/dev/null
    rm -f "$OUT/$_t_name.pid"
    [ -e "$OUT/running" ] || return 0
    echo $(($(date +%s) - _t_start)) >"$OUT/$_t_name.secs"
}

run_shell() {
    _s_shell=$1
    shift
    exec "$_s_shell" tests/run.sh "$@" >"$OUT/$_s_shell/run.txt" 2>&1
}

# One container per test file: they share nothing, so they run side by side.
run_busybox() {
    B_TAG=$1 B_PLATFORM=$2
    export B_TAG B_PLATFORM
    shift 2
    printf '%s\n' "$@" >"$OUT/busybox-$B_TAG.files"
    exec xargs -P 8 -n 1 sh -c '
        [ -e "$OUT/running" ] || exit 0
        out=$OUT/busybox-$B_TAG/${1##*/}
        {
            (
                [ -e "$OUT/running" ] || exit 130
                exec docker run --rm --label "oyg-all=$OYG_ALL_ID" ${B_PLATFORM:+--platform "$B_PLATFORM"} \
                    -e OYG_TEST_CONTAINER=1 -v "$REPO":/oyg:ro -w /oyg "busybox:$B_TAG" sh tests/run.sh "$1"
            ) >"$out.txt" 2>&1 &
            echo $! >"$out.pid"
            [ -e "$OUT/running" ] || kill $!
            wait $!
        } 2>/dev/null
        rm -f "$out.pid"' _ <"$OUT/busybox-$B_TAG.files"
}

missing=""
for s in sh dash; do
    if command -v "$s" >/dev/null 2>&1; then
        timed "$s" run_shell "$s" "$@" &
    else
        missing="$missing $s"
    fi
done
if docker info >/dev/null 2>&1; then
    # busybox:1.25 is published for amd64 only; 1.37 runs natively on an ARM
    # Mac, the TV's architecture.
    timed busybox-1.25 run_busybox 1.25 linux/amd64 "$@" &
    timed busybox-1.37 run_busybox 1.37 "" "$@" &
else
    missing="$missing busybox-1.25 busybox-1.37"
fi
wait

# A docker run stopped while it creates its container leaves it behind, never
# started: the daemon finishes the create after the client is gone, so one more
# pass follows the last one.
if [ ! -e "$OUT/running" ]; then
    n=0
    while ls "$OUT"/*/*.pid >/dev/null 2>&1 && [ "$n" -lt 15 ]; do
        rm_containers
        sleep 1
        n=$((n + 1))
    done
    wait
    sleep 1
    rm_containers
    exit 130
fi
trap 'exit 130' HUP INT TERM

rc=0
for r in sh dash busybox-1.25 busybox-1.37; do
    case " $missing " in
        *" $r "*)
            case $r in
                busybox-*) why="docker is not running" ;;
                *) why="$r is not installed" ;;
            esac
            printf '%-14s not run (%s)\n' "$r" "$why"
            rc=1
            continue ;;
    esac
    for f in "$OUT/$r"/*.txt; do
        grep -q '^[0-9]* passed, [0-9]* failed, [0-9]* skipped$' "$f" && continue
        printf 'not ok  %s: no result from %s\n' "$r" "${f##*/}" >>"$OUT/$r.fail"
        sed 's/^/        /' "$f" | tail -n 5 >>"$OUT/$r.fail"
    done
    awk '/^not ok/ { show = 1; print; next } show && /^        / { print; next } { show = 0 }' \
        "$OUT/$r"/*.txt >>"$OUT/$r.fail"
    cat "$OUT/$r"/*.txt | awk -v r="$r" -v secs="$(cat "$OUT/$r.secs")" '
        /^[0-9]+ passed, [0-9]+ failed, [0-9]+ skipped$/ { p += $1; f += $3; s += $5 }
        END { printf "%-14s %3d passed, %d failed, %2d skipped  %4d s\n", r, p, f, s, secs }'
    [ -s "$OUT/$r.fail" ] && rc=1
done
for r in sh dash busybox-1.25 busybox-1.37; do
    [ -s "$OUT/$r.fail" ] || continue
    printf '\n== %s\n' "$r"
    cat "$OUT/$r.fail"
done
exit $rc
