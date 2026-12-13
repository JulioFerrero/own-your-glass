#!/bin/sh
# Every check at once: sh, dash and the BusyBox shells of webOS 4 (1.24, so
# 1.25 here) and webOS 10 (1.35, so 1.37), where the tests that write to real
# TV paths run.
#   sh tests/all.sh [tests/test_x.sh ...]

REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$REPO" || exit 1
[ $# -gt 0 ] || set -- tests/test_*.sh

OUT=$(mktemp -d "${TMPDIR:-/tmp}/oyg-all.XXXXXX") || exit 1
trap 'rm -rf "$OUT"' EXIT
trap 'exit 130' HUP INT TERM
export REPO OUT

# timed <runner> <command...>: output goes to $OUT/<runner>/, seconds to
# $OUT/<runner>.secs.
timed() {
    _t_name=$1
    shift
    mkdir -p "$OUT/$_t_name"
    _t_start=$(date +%s)
    "$@"
    echo $(($(date +%s) - _t_start)) >"$OUT/$_t_name.secs"
}

run_shell() {
    _s_shell=$1
    shift
    "$_s_shell" tests/run.sh "$@" >"$OUT/$_s_shell/run.txt" 2>&1
}

# One container per test file: they share nothing, so they run side by side.
run_busybox() {
    B_TAG=$1 B_PLATFORM=$2
    export B_TAG B_PLATFORM
    shift 2
    printf '%s\n' "$@" | xargs -P 8 -n 1 sh -c '
        docker run --rm ${B_PLATFORM:+--platform "$B_PLATFORM"} -e OYG_TEST_CONTAINER=1 \
            -v "$REPO":/oyg:ro -w /oyg "busybox:$B_TAG" sh tests/run.sh "$1" \
            >"$OUT/busybox-$B_TAG/${1##*/}.txt" 2>&1' _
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

rc=0
for r in sh dash busybox-1.25 busybox-1.37; do
    case " $missing " in
        *" $r "*) printf '%-14s not run (%s not available)\n' "$r" "${r%%-*}"; rc=1; continue ;;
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
