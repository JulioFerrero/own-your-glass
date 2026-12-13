# Never add a command that reaches a device, a service or a process
# (systemctl, initctl, ip, mount, luna-send, ps, ...): tests stub those.
T_TOOLS="sh awk sed grep cat ls mkdir rm rmdir mv cp ln chmod stat mktemp date tr cut
head tail wc sort uniq basename dirname find cksum md5sum cmp diff sleep touch readlink tee
xargs env expr od id uname printf echo true false test sync timeout nohup"

t_setup() {
    T_TMP=$(mktemp -d "${TMPDIR:-/tmp}/oyg-test.XXXXXX") || exit 1
    trap '[ -s "$T_TMP/sleepers" ] && kill $(cat "$T_TMP/sleepers") 2>/dev/null; rm -rf "$T_TMP"' EXIT
    trap 'exit 130' HUP INT TERM
    OYG_ROOT="$T_TMP/oyg-root"
    T_STUBS="$T_TMP/stubs"
    T_BIN="$T_TMP/bin"
    T_CALLS="$T_TMP/calls.log"
    mkdir -p "$T_STUBS" "$T_BIN"
    : >"$T_CALLS"
    for _tool in $T_TOOLS; do
        _path=$(command -v "$_tool" 2>/dev/null) || continue
        case $_path in /*) ln -s "$_path" "$T_BIN/$_tool" ;; esac
    done
    PATH="$T_STUBS:$T_BIN"
    OYG_PROC="$T_TMP/proc"
    mkdir -p "$OYG_PROC"
    export OYG_ROOT OYG_PROC T_TMP T_CALLS PATH
    for c in pidof pgrep; do stub "$c" 'exit 1'; done
    for c in mount umount; do stub "$c"; done
}

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

skip() {
    printf 'SKIP: %s\n' "$*"
    exit 0
}

# Container tests create and delete files at real TV paths (/var/luna,
# /mnt/lg, /usr/sbin, ...).
container_only() {
    [ "${OYG_TEST_CONTAINER:-0}" = "1" ] && [ -f /.dockerenv ] || skip "needs a throwaway container"
}

assert_eq() {
    [ "$1" = "$2" ] || fail "${3:-values differ}: expected [$2], got [$1]"
}

assert_contains() {
    case $1 in
        *"$2"*) ;;
        *) fail "${3:-missing text}: [$2] not in [$1]" ;;
    esac
}

assert_not_contains() {
    case $1 in
        *"$2"*) fail "${3:-unexpected text}: [$2] found in [$1]" ;;
    esac
}

stub() {
    cat >"$T_STUBS/$1" <<EOF
#!/bin/sh
echo "$1 \$*" >>"\$T_CALLS"
${2:-:}
EOF
    chmod +x "$T_STUBS/$1"
}

calls() {
    cat "$T_CALLS"
}

as_root() {
    stub id 'echo 0'
}

luna_says() {
    stub luna-send "echo '$1'"
}

# oyg runs every module under set -u: so do the tests.
load_lib() {
    # shellcheck source=lib/common.sh
    . "$OYG_SRC/lib/common.sh"
    set -u
}

load_module() {
    load_lib
    # shellcheck disable=SC2034 # read by the sourced code
    MODULES_DIR="$OYG_SRC/modules"
    # shellcheck source=/dev/null
    . "$OYG_SRC/modules/$1.sh"
}

fake_proc() {
    mkdir -p "$OYG_PROC/$1"
    ln -s "$2" "$OYG_PROC/$1/exe"
}

# Detached, so a kill leaves no zombie of ours that kill -0 still sees.
t_sleeper() {
    (sleep 30 >/dev/null 2>&1 & echo $! >>"$T_TMP/sleepers")
    tail -n 1 "$T_TMP/sleepers"
}

# kill -0 passes for a zombie too, and in a container without --init the
# shell at PID 1 reaps orphans only between commands.
t_alive() {
    kill -0 "$1" 2>/dev/null || return 1
    case $(cat "/proc/$1/stat" 2>/dev/null) in *") Z "*) return 1 ;; esac
}

t_wait_for() {
    _w_n=0
    until ls $1 >/dev/null 2>&1; do
        _w_n=$((_w_n + 1))
        [ "$_w_n" -lt 10 ] || fail "waited 10 s for $1"
        sleep 1
    done
}

file_mode() {
    stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

tree_state() {
    (cd "$1" && find . | sort | while IFS= read -r f; do
        if [ -f "$f" ]; then
            printf '%s %s %s\n' "$f" "$(file_mode "$f")" "$(cksum <"$f")"
        else
            printf '%s %s\n' "$f" "$(file_mode "$f")"
        fi
    done)
}
