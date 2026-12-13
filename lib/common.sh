OYG_LIB=1

OYG_ROOT=${OYG_ROOT:-/var/lib/own-your-glass}
OYG_STATE="$OYG_ROOT/state"
OYG_BACKUP="$OYG_ROOT/backup"
OYG_LOG="$OYG_ROOT/log.txt"
OYG_WATCHERS="$OYG_ROOT/watchers"
OYG_DRY_RUN=${OYG_DRY_RUN:-0}
OYG_PROC=${OYG_PROC:-/proc}

umask 077

oyg_now() { date '+%Y-%m-%dT%H:%M:%S'; }
log()  { printf '[%s] %s\n' "$(oyg_now)" "$*"; }
ok()   { printf '[%s] OK   %s\n' "$(oyg_now)" "$*"; }
warn() { printf '[%s] WARN %s\n' "$(oyg_now)" "$*" >&2; }
err()  { printf '[%s] ERR  %s\n' "$(oyg_now)" "$*" >&2; }

print_status() {
    printf '%-8s %s\n' "$1" "$2"
}

trim() {
    printf '%s' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

oyg_join() {
    tr '\n' ' ' | sed 's/[[:space:]]*$//'
}

oyg_words() {
    printf '%s\n' "$@" | awk 'NF && !s[$0]++' | oyg_join
}

# `type`, not `command -v`: the BusyBox 1.24 ash of webOS 4 has no `command`.
have() {
    type "$1" >/dev/null 2>&1
}

oyg_dry() {
    [ "$OYG_DRY_RUN" = "1" ]
}

run() {
    if oyg_dry; then
        printf 'DRY-RUN: %s\n' "$*"
        return 0
    fi
    if [ -n "${OYG_LOG:-}" ]; then
        printf '[%s] RUN   %s\n' "$(oyg_now)" "$*" >>"$OYG_LOG" 2>/dev/null || true
    fi
    "$@"
}

require_root() {
    if [ "$(id -u 2>/dev/null)" != "0" ] && ! oyg_dry; then
        err "must be run as root (or use --dry-run)"
        exit 1
    fi
}

ensure_dirs() {
    oyg_dry && return 0
    [ -d "$OYG_ROOT" ] && return 0
    mkdir -p "$OYG_ROOT" "$OYG_BACKUP" "$OYG_WATCHERS" 2>/dev/null && return 0
    err "cannot create $OYG_ROOT — are you root, or is /var/lib writable here?"
    return 1
}

# BusyBox built without fractional sleep sleeps a whole second instead.
oyg_nap() {
    sleep "$1" 2>/dev/null || sleep 1
}

state_put() {
    key=$1; shift
    oyg_dry && { printf 'DRY-RUN state: %s=%s\n' "$key" "$*"; return 0; }
    ensure_dirs
    touch "$OYG_STATE" 2>/dev/null || return 1
    tmp=$(mktemp 2>/dev/null) || return 1
    awk -F= -v k="$key" -v v="$*" '$1 != k { print } END { print k "=" v }' \
        "$OYG_STATE" >"$tmp" 2>/dev/null && mv "$tmp" "$OYG_STATE"
    rm -f "$tmp" 2>/dev/null
}

state_get() {
    [ -r "$OYG_STATE" ] || return 1
    awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$OYG_STATE"
}

state_drop() {
    oyg_dry && return 0
    [ -r "$OYG_STATE" ] || return 0
    tmp=$(mktemp 2>/dev/null) || return 1
    awk -F= -v k="$1" '$1 != k' "$OYG_STATE" >"$tmp" 2>/dev/null && mv "$tmp" "$OYG_STATE"
    rm -f "$tmp" 2>/dev/null
}

# The boot hook, Apply and the watchdog run without the options a harden was
# given (#16): a set option wins, even empty; an unset one reads back what
# oyg_option_save kept.
oyg_option() {
    _oyg_option_read "$1" || return 1
    if [ -n "$_o_set" ]; then
        printf '%s\n' "$_o_val"
    else
        state_get "$2" 2>/dev/null
    fi
}

oyg_option_save() {
    _oyg_option_read "$1" || return 1
    [ -z "$_o_set" ] || state_put "$2" "$_o_val"
}

# eval runs whatever it is given: only a variable name gets that far.
_oyg_option_read() {
    case $1 in
        "" | [0-9]* | *[!A-Za-z0-9_]*) err "not an option name: '$1'"; return 1 ;;
    esac
    eval "_o_set=\${$1+1} _o_val=\${$1-}"
}

oyg_list_add() {
    [ -n "$2" ] || return 0
    oyg_dry && { printf 'DRY-RUN: echo %s >> %s\n' "$2" "$1"; return 0; }
    ensure_dirs
    touch "$1" 2>/dev/null || return 1
    grep -Fxq -- "$2" "$1" 2>/dev/null && return 0
    printf '%s\n' "$2" >>"$1" 2>/dev/null
}

oyg_list_drop() {
    [ -n "$2" ] && [ -r "$1" ] || return 0
    oyg_dry && { printf 'DRY-RUN: drop %s from %s\n' "$2" "$1"; return 0; }
    tmp=$(mktemp 2>/dev/null) || return 1
    # grep exits 1 when the last entry goes: that is still a good list.
    grep -Fvx -- "$2" "$1" >"$tmp" 2>/dev/null
    [ $? -le 1 ] && mv "$tmp" "$1"
    rm -f "$tmp" 2>/dev/null
    return 0
}

oyg_mode() {
    _o_mode=
    [ -e "$1" ] && _o_mode=$(stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null)
    _o_mode=${_o_mode:-${2:-}}
    [ -z "$_o_mode" ] || printf '%s\n' "$_o_mode"
}

oyg_canon() {
    if have readlink; then
        _c=$(readlink -f "$1" 2>/dev/null) && [ -n "$_c" ] && { printf '%s\n' "$_c"; return 0; }
    fi
    printf '%s' "$1" | tr -s '/' '/' | sed -E 's:^\./::; s:/\.$::; s:/+$::'
}

# A bind of /dev/null is recorded with root "/null", so grepping mountinfo
# for "/dev/null" never matches: ask whether <path> is a mount point.
oyg_mounted() {
    if [ -r /proc/self/mountinfo ]; then
        awk -v t="$1" '$5 == t { f = 1 } END { exit !f }' /proc/self/mountinfo 2>/dev/null
        return
    fi
    awk -v t="$1" '$2 == t { f = 1 } END { exit !f }' /proc/mounts 2>/dev/null
}

# Binaries on the read-only /usr refused harden's chmod too, so finding the
# mode already right is the common case, not a failure.
oyg_chmod_back() {
    _c_cur=$(oyg_mode "$1" | sed 's/^0*//')
    [ -n "$_c_cur" ] && [ "$_c_cur" = "$(printf '%s' "$2" | sed 's/^0*//')" ] && return 0
    run chmod "$2" "$1" 2>/dev/null
}

# Temp files are 0600 under our umask and LG's are 0644; a file an older
# version rewrote may still be 0600, so the backup's mode wins.
oyg_mode_like() {
    _m_mode=""
    [ -n "${3:-}" ] && [ -f "$3" ] && ! grep -q '^SENTINEL=absent' "$3" 2>/dev/null \
        && _m_mode=$(oyg_mode "$3")
    [ -n "$_m_mode" ] || _m_mode=$(oyg_mode "$1")
    chmod "${_m_mode:-644}" "$2" 2>/dev/null
    return 0
}

oyg_replace() {
    oyg_mode_like "$1" "$2" "${3:-}"
    mv "$2" "$1" && return 0
    rm -f "$2" 2>/dev/null
    return 1
}

oyg_backup_once() {
    [ -e "$2" ] && return 0
    run cp -p "$1" "$2" 2>/dev/null
}

# Renamed, not deleted: the next harden must take a fresh backup, and the
# old one stays for a manual look.
oyg_retire_backup() {
    [ -e "$1" ] || return 0
    oyg_dry && { printf 'DRY-RUN: mv %s %s.restored\n' "$1" "$1"; return 0; }
    mv -f "$1" "$1.restored" 2>/dev/null
}

oyg_put_back() {
    if oyg_dry; then
        printf 'DRY-RUN: cp -p %s %s\n' "$2" "$1"
        return 0
    fi
    if ! run cp -p "$2" "$1" 2>/dev/null; then
        warn "${3}cp $2 $1 failed"
        return 1
    fi
    ok "${3}restored $1 from $2"
    oyg_retire_backup "$2"
    return 0
}

# oyg_bind_null <who> <path> <mode-key> <bound-key> [<mode if unknown>]
# Returns 2 when <path> is not on this TV.
oyg_bind_null() {
    if [ ! -e "$2" ]; then
        if oyg_dry; then
            printf 'DRY-RUN: chmod 000 %s\nDRY-RUN: mount --bind /dev/null %s\n' "$2" "$2"
        else
            warn "$1: $2 is not on this TV — skipped"
        fi
        return 2
    fi
    if oyg_mounted "$2"; then
        ok "$1: $2 already bound to /dev/null"
        state_put "$4" 1
        return 0
    fi
    # Only while unbound: through the bind, stat reads /dev/null's 666.
    _b_orig=$(state_get "$3")
    if [ -z "$_b_orig" ]; then
        _b_orig=$(oyg_mode "$2" "${5:-755}")
        state_put "$3" "$_b_orig"
    fi
    run chmod 000 "$2" 2>/dev/null \
        || ok "$1: $2 is read-only — the bind alone covers it"
    if run mount --bind /dev/null "$2" 2>/dev/null; then
        ok "$1: $2 bound to /dev/null (was mode $_b_orig)"
        state_put "$4" 1
        return 0
    fi
    err "$1: mount --bind /dev/null $2 failed"
    state_drop "$4"
    return 1
}

oyg_unbind_null() {
    _u_rc=0
    if [ "$(state_get "$4")" = "1" ]; then
        if ! oyg_mounted "$2"; then
            ok "$1: $2 already unbound"
        elif run umount "$2" 2>/dev/null; then
            ok "$1: umounted $2"
        else
            warn "$1: could not umount $2 — manual cleanup required"
            _u_rc=1
        fi
    fi
    # Still bound (stacked binds): a chmod now would land on /dev/null.
    # The state stays for the next restore.
    if ! oyg_dry && oyg_mounted "$2"; then
        return $_u_rc
    fi
    state_drop "$4"
    _u_orig=$(state_get "$3")
    if [ -n "$_u_orig" ] && [ "$_u_orig" != "0" ] && [ -e "$2" ]; then
        if oyg_chmod_back "$2" "$_u_orig"; then
            ok "$1: $2 mode is $_u_orig"
        else
            warn "$1: could not restore mode $_u_orig on $2"
            _u_rc=1
        fi
    fi
    state_drop "$3"
    return $_u_rc
}

# The kernel keeps 15 characters of a process name, and the pidof on some
# firmware compares nothing else: it never finds voiceinput_hidraw (#14).
# The path in /proc/<pid>/exe is never cut.
oyg_pids_named() {
    [ -n "$1" ] || return 0
    {
        if have pidof; then
            pidof "$1" 2>/dev/null | tr ' ' '\n'
        elif have pgrep; then
            pgrep -x -- "$1" 2>/dev/null
        fi
        ls -l "$OYG_PROC"/[0-9]*/exe 2>/dev/null | awk -v n="$1" '{
            i = index($0, " -> ")
            if (!i) next
            t = substr($0, i + 4); sub(/ \(deleted\)$/, "", t); sub(/.*\//, "", t)
            if (t != n) next
            p = substr($0, 1, i - 1); sub(/\/exe$/, "", p); sub(/.*\//, "", p); print p
        }'
    } | grep -E '^[0-9]+$' | sort -n -u
    return 0
}

oyg_kill_named() {
    [ -n "$1" ] || return 0
    _k_find=${2:-oyg_pids_named}
    if oyg_dry; then
        printf 'pid 99999 TERM\npid 99999 KILL\n'
        return 0
    fi
    _k_pids=$($_k_find "$1")
    [ -n "$_k_pids" ] || return 0
    for _k_p in $_k_pids; do
        kill -TERM "$_k_p" 2>/dev/null && printf 'pid %s TERM\n' "$_k_p"
    done
    sleep 1
    for _k_p in $($_k_find "$1"); do
        kill -KILL "$_k_p" 2>/dev/null && printf 'pid %s KILL\n' "$_k_p"
    done
    sleep 1
    [ -z "$($_k_find "$1")" ]
}

# Modules name services by systemd unit (webOS 10); on webOS 3/4 the TV
# runs upstart jobs instead, with no systemctl.

oyg_init() {
    if have systemctl; then
        printf 'systemd\n'
    elif have initctl; then
        printf 'upstart\n'
    else
        printf 'none\n'
    fi
}

oyg_unit_job() {
    case $1 in
        dmost.service) printf 'required_dmost\n' ;;
        *.service) printf '%s\n' "${1%.service}" ;;
        *.socket) printf '%s\n' "${1%.socket}" ;;
        *) printf '%s\n' "$1" ;;
    esac
}

# The unit listing takes about 2.5 s on webOS 10: once per shell.
oyg_unit_present() {
    case $(oyg_init) in
        systemd)
            [ -n "${_OYG_UNIT_FILES:-}" ] \
                || _OYG_UNIT_FILES=$(systemctl list-unit-files 2>/dev/null | awk '{print $1}')
            printf '%s\n' "$_OYG_UNIT_FILES" | grep -Fxq -- "$1" ;;
        upstart) initctl status "$(oyg_unit_job "$1")" >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}

# An upstart job counts as enabled when it has a "start on".
oyg_unit_query() {
    _oyg_q=
    case $(oyg_init) in
        systemd) _oyg_q=$(systemctl "$2" "$1" 2>/dev/null | tr -d '[:space:]') ;;
        upstart)
            _oyg_job=$(oyg_unit_job "$1")
            case $2 in
                is-active)
                    case $(initctl status "$_oyg_job" 2>/dev/null) in
                        *start/running*) _oyg_q=active ;;
                        *stop/waiting*) _oyg_q=inactive ;;
                        *start/*) _oyg_q=activating ;;
                        *stop/*) _oyg_q=deactivating ;;
                    esac ;;
                is-enabled)
                    if _oyg_cfg=$(initctl show-config "$_oyg_job" 2>/dev/null); then
                        case $_oyg_cfg in
                            *"start on "*) _oyg_q=enabled ;;
                            *) _oyg_q=disabled ;;
                        esac
                    fi ;;
            esac ;;
    esac
    printf '%s\n' "${_oyg_q:-unknown}"
}

oyg_unit_here() {
    oyg_dry || oyg_unit_present "$1"
}

oyg_unit_state() {
    if oyg_dry; then
        case $2 in
            is-active) printf 'inactive\n' ;;
            is-enabled) printf 'disabled\n' ;;
            *) printf 'unknown\n' ;;
        esac
        return 0
    fi
    oyg_unit_query "$1" "$2"
}

oyg_unit_stop() {
    [ -n "$1" ] || return 0
    case $(oyg_init) in
        systemd) run systemctl stop "$1" ;;
        upstart) _oyg_upstart stop "$1" inactive ;;
        *) oyg_dry && printf 'DRY-RUN: stop %s\n' "$1" ;;
    esac
}

oyg_unit_start() {
    case $(oyg_init) in
        systemd) run systemctl start "$1" ;;
        upstart) _oyg_upstart start "$1" active ;;
        *) oyg_dry && printf 'DRY-RUN: start %s\n' "$1" ;;
    esac
}

# Stopping a stopped upstart job fails where systemctl succeeds: the state
# it ends in decides.
_oyg_upstart() {
    _oyg_job=$(oyg_unit_job "$2")
    if oyg_dry; then
        run initctl "$1" "$_oyg_job"
        return
    fi
    run initctl "$1" "$_oyg_job" >/dev/null 2>&1 \
        || [ "$(oyg_unit_query "$2" is-active)" = "$3" ]
}

# oyg_unit_down <who> <id> <unit> <process> <prev key> <stop list> <kill list> <pid lookup>
# /etc is a read-only overlay, so a unit cannot be masked (F14a): it is
# stopped, its process killed, and both go on the lists the boot hook replays.
oyg_unit_down() {
    _d_find=$8
    _d_rc=0
    _d_active=$(oyg_unit_state "$3" is-active)
    # Once: after a reboot the boot hook has already stopped the unit, and
    # recording that would make restore leave it stopped.
    if [ -z "$(state_get "$5")" ]; then
        _d_ps=unknown
        if [ -n "$4" ]; then
            _d_ps=stopped
            [ -n "$($_d_find "$4")" ] && _d_ps=running
        fi
        state_put "$5" "$_d_active/$(oyg_unit_state "$3" is-enabled)|proc=$_d_ps"
    fi

    _d_stopped=0
    _d_unote=""
    if ! oyg_unit_here "$3"; then
        _d_unote="unit absent"
    elif [ "$_d_active" != active ] && ! oyg_dry; then
        _d_unote="unit was already $_d_active"
    elif ! oyg_unit_stop "$3" 2>/dev/null; then
        err "$1: $2 stop <$3> FAILED"
        _d_rc=1
    elif [ "$_d_active" = active ]; then
        _d_stopped=1
    fi

    _d_killed=0
    _d_pids=$($_d_find "$4" | oyg_join)
    if [ -z "$4" ]; then
        _d_pnote="process column empty (relies on the service stop)"
    elif [ -z "$_d_pids" ]; then
        _d_pnote="process was not running"
    else
        oyg_kill_named "$4" "$_d_find" | while IFS= read -r _d_line; do ok "$1: $2 — $_d_line"; done
        # A dry run signalled nothing, so the process is still there.
        _d_left=""
        oyg_dry || _d_left=$($_d_find "$4" | oyg_join)
        if [ -n "$_d_left" ]; then
            err "$1: $2 process <$4> still running after TERM+KILL (pids: $_d_left)"
            _d_rc=1
            _d_pnote="process survived"
        else
            _d_killed=1
            _d_pnote="process killed"
        fi
    fi

    if oyg_list_add "$6" "$3"; then
        ok "$1: $2 added to boot-enforced stop list ($6)"
    else
        warn "$1: could not record $3 in boot-enforced stop list"
    fi
    if [ -n "$4" ]; then
        if oyg_list_add "$7" "$4"; then
            ok "$1: $2 added to boot-enforced kill list ($7)"
        else
            warn "$1: could not record $4 in boot-enforced kill list"
        fi
    fi

    if [ "$_d_stopped" = 1 ] && [ "$_d_killed" = 1 ]; then
        ok "$1: $2 — unit stopped + $_d_pnote (pid $_d_pids)"
    elif [ "$_d_stopped" = 1 ]; then
        ok "$1: $2 — unit stopped, $_d_pnote"
    elif [ "$_d_killed" = 1 ]; then
        ok "$1: $2 — $_d_pnote (pid $_d_pids)"
    else
        ok "$1: $2 — already stopped ($_d_unote, $_d_pnote)"
    fi
    return $_d_rc
}

# oyg_lists_clear <who> <stop list> <kill list> — after a restore. Entries no
# spec names any more would otherwise be stopped and killed on every boot.
oyg_lists_clear() {
    oyg_dry && return 0
    [ -s "$2" ] && ok "$1: cleared boot stop list entries left by older versions: $(oyg_join <"$2")"
    [ -s "$3" ] && ok "$1: cleared boot kill list entries left by older versions: $(oyg_join <"$3")"
    rm -f "$2" "$3"
}

oyg_live_pid() {
    _l_pid=$(cat "$1" 2>/dev/null)
    [ -n "$_l_pid" ] && kill -0 "$_l_pid" 2>/dev/null && printf '%s\n' "$_l_pid"
}

# oyg_pid_runs <pid file> <text in its argv> — prints the pid. Pid files
# under /var outlive a reboot, and then can name any process.
oyg_pid_runs() {
    _pr_pid=$(oyg_live_pid "$1") || return 1
    tr '\0' ' ' 2>/dev/null <"$OYG_PROC/$_pr_pid/cmdline" | grep -qF -- "$2" || return 1
    printf '%s\n' "$_pr_pid"
}

# The argv check keeps a reused pid from passing for the watcher.
oyg_watcher_alive() {
    _w_pid=$(oyg_live_pid "$OYG_WATCHERS/$(basename "$1" .sh).pid") || return 1
    tr '\0' '\n' 2>/dev/null <"/proc/$_w_pid/cmdline" | grep -qxF -- "$1"
}

oyg_watcher_start() {
    oyg_dry && { printf 'DRY-RUN: start watcher %s\n' "$1"; return 0; }
    [ -r "$1" ] || { warn "watcher missing: $1"; return 1; }
    oyg_watcher_alive "$1" && return 0
    mkdir -p "$OYG_WATCHERS" || return 1
    nohup sh "$1" </dev/null >/dev/null 2>&1 &
    printf '%s\n' "$!" >"$OYG_WATCHERS/$(basename "$1" .sh).pid"
    ok "watcher started: $1 (pid $!)"
}

oyg_watcher_stop() {
    oyg_dry && { printf 'DRY-RUN: stop watcher %s\n' "$1"; return 0; }
    if oyg_watcher_alive "$1"; then
        kill -TERM "$_w_pid" 2>/dev/null
        _w_n=0
        while [ "$_w_n" -lt 10 ] && kill -0 "$_w_pid" 2>/dev/null; do
            sleep 1
            _w_n=$((_w_n + 1))
        done
        ok "watcher stopped: $1"
    fi
    rm -f "$OYG_WATCHERS/$(basename "$1" .sh).pid"
}

oyg_install_watcher() {
    if [ ! -f "$2" ]; then
        err "watcher template missing: $2"
        return 1
    fi
    if [ "$(oyg_canon "$2")" != "$(oyg_canon "$3")" ]; then
        run cp "$2" "$3" || { err "cannot copy watcher to $3"; return 1; }
    fi
    run chmod 0755 "$3" 2>/dev/null || true
    ok "$1: watcher installed at $3"
}

# Lives on tmpfs: under $OYG_ROOT, a lock left by a reboot mid-run would
# name a pid some other process owns after boot, and every run would wait.
OYG_RUN_LOCK=/tmp/oyg-run.lock
oyg_run_lock() {
    oyg_lock_dir "$OYG_RUN_LOCK" 600 "oyg run" || return 1
    trap 'rm -rf "$OYG_RUN_LOCK"' EXIT
}

# oyg_lock_dir DIR SECS WHAT: waits up to SECS for DIR, then holds it.
oyg_lock_dir() {
    _w_n=0
    while ! mkdir "$1" 2>/dev/null; do
        _w_holder=$(cat "$1/pid" 2>/dev/null)
        # No pid after 5 s: the holder died between mkdir and writing it.
        if { [ -n "$_w_holder" ] && ! kill -0 "$_w_holder" 2>/dev/null; } \
            || { [ -z "$_w_holder" ] && [ "$_w_n" -ge 5 ]; }; then
            rm -rf "$1"
            continue
        fi
        _w_n=$((_w_n + 1))
        [ "$_w_n" -ge "$2" ] && { err "another $3 still holds $1"; return 1; }
        sleep 1
    done
    printf '%s\n' "$$" >"$1/pid"
}

OYG_MIN_WEBOS=10
OYG_OLD_WEBOS="3 4"
OYG_OS_INFO=${OYG_OS_INFO:-/var/run/nyx/os_info.json}
OYG_ALLOW_UNSUPPORTED="$OYG_ROOT/allow-unsupported"

# BusyBox before 1.30 spells it 'timeout -t'; with no timeout at all, skip.
_oyg_nyx_release() {
    if timeout 1 true 2>/dev/null; then
        timeout -s KILL 5 nyx-cmd OSInfo query webos_release
    elif timeout -t 1 true 2>/dev/null; then
        timeout -t 5 -s KILL nyx-cmd OSInfo query webos_release
    fi 2>/dev/null | head -n 1
}

# nyx writes os_info.json a few seconds after the boot hook starts.
oyg_webos_release() {
    _r=$(sed -n 's/.*"webos_release"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
        "$OYG_OS_INFO" 2>/dev/null | head -n 1)
    [ -n "$_r" ] || ! have nyx-cmd || _r=$(_oyg_nyx_release)
    [ -n "$_r" ] || _r=$(sed -n 's/.* release \([0-9][0-9.]*\).*/\1/p' /etc/starfish-release 2>/dev/null | head -n 1)
    printf '%s' "$_r"
}

# Only firmware it has been run on: on webOS 4, before it was supported, an
# older version half-ran and left a TV that neither restore nor a factory
# reset fixed (F52).
oyg_supported() {
    OYG_UNSUPPORTED=""
    _s_rel=$(oyg_webos_release)
    if ! have node; then
        OYG_UNSUPPORTED="node is missing (webOS ${_s_rel:-unknown})"
        return 1
    fi
    case "${_s_rel%%.*}" in
        '' | *[!0-9]*)
            OYG_UNSUPPORTED="cannot read the webOS release (os_info.json, nyx-cmd, starfish-release)" ;;
        *)
            [ "${_s_rel%%.*}" -ge "$OYG_MIN_WEBOS" ] && return 0
            case " $OYG_OLD_WEBOS " in *" ${_s_rel%%.*} "*) return 0 ;; esac
            OYG_UNSUPPORTED="webOS $_s_rel has not been tested (this toolkit has been run on webOS 3, 4 and $OYG_MIN_WEBOS+)" ;;
    esac
    _s_force=${OYG_FORCE_UNSUPPORTED:-}
    [ -z "$_s_force" ] && [ -e "$OYG_ALLOW_UNSUPPORTED" ] && _s_force=1
    [ "$_s_force" = "1" ] || return 1
    warn "$OYG_UNSUPPORTED — continuing in testing mode (untested firmware)"
    return 0
}

# stdin closed: over a non-interactive shell luna-send otherwise prints
# nothing.
oyg_luna() {
    luna-send -n 1 -w 10000 -f "$1" "$2" </dev/null 2>/dev/null
}

# The TV has no Python or jq. Lines are read one at a time: luna-send -f
# keeps them short.
oyg_jflat() {
    awk '
    function path(   p, i) {
        p = ""
        # No "name (" anywhere: awk before BusyBox 1.30 reads it as a call.
        for (i = 1; i <= d; i++) {
            if (t[i] == "a") p = p "[" n[i] "]"
            else if (p == "") p = k[i]
            else p = p "." k[i]
        }
        return p
    }
    function value(v) {
        if (d > 0) m[d]++
        if (d > 0 && t[d] == "a") n[d]++
        printf "%s\t%s\n", path(), v
        if (d > 0 && t[d] == "o") hk[d] = 0
    }
    function unesc(s) {
        gsub(/\\\\/, "\002", s); gsub(/\\"/, "\"", s); gsub(/\\\//, "/", s)
        gsub(/\\[ntr]/, " ", s); gsub(/\002/, "\\", s)
        return s
    }
    {
        l = $0
        while (l != "") {
            c = substr(l, 1, 1)
            if (c == " " || c == "\t" || c == "\r" || c == ":" || c == ",") {
                l = substr(l, 2)
            } else if (c == "\"") {
                if (!match(l, /^"([^"\\]|\\.)*"/)) { l = ""; break }
                s = unesc(substr(l, 2, RLENGTH - 2)); l = substr(l, RLENGTH + 1)
                if (d > 0 && t[d] == "o" && !hk[d]) { k[d] = s; hk[d] = 1 } else value(s)
            } else if (c == "{" || c == "[") {
                if (d > 0) m[d]++
                if (d > 0 && t[d] == "a") n[d]++
                d++; t[d] = (c == "{") ? "o" : "a"; n[d] = -1; hk[d] = 0; m[d] = 0
                l = substr(l, 2)
            } else if (c == "}" || c == "]") {
                e = (m[d] == 0); ty = t[d]
                d--
                if (e && ty == "a") printf "%s\t[]\n", path()
                if (e && ty == "o") printf "%s\t{}\n", path()
                if (d > 0 && t[d] == "o") hk[d] = 0
                l = substr(l, 2)
            } else if (match(l, /^[-+.0-9A-Za-z]+/)) {
                value(substr(l, 1, RLENGTH)); l = substr(l, RLENGTH + 1)
            } else {
                l = substr(l, 2)
            }
        }
    }'
}

oyg_jget() {
    oyg_jflat | awk -v p="$1" 'index($0, p "\t") == 1 { print substr($0, length(p) + 2); exit }'
}

oyg_jlist() {
    oyg_jflat | awk -v a="$1" -v fs="$*" '
        BEGIN { nf = split(fs, f, " ") }
        index($0, a "[") == 1 {
            rest = substr($0, length(a) + 2)
            i = substr(rest, 1, index(rest, "]") - 1)
            rest = substr(rest, length(i) + 3)
            tab = index(rest, "\t")
            key = substr(rest, 1, tab - 1)
            if (!(i in seen)) { seen[i] = 1; order[++m] = i }
            v[i, key] = substr(rest, tab + 1)
        }
        END {
            for (j = 1; j <= m; j++) {
                line = ""
                for (x = 2; x <= nf; x++) {
                    if (x > 2) line = line " "
                    line = line v[order[j], f[x]]
                }
                print line
            }
        }'
}

oyg_jok() {
    [ "$(oyg_jget returnValue)" = "true" ]
}

oyg_setting_get() {
    oyg_luna luna://com.webos.settingsservice/getSystemSettings \
        "{\"category\":\"$1\",\"keys\":[\"$2\"]}" \
        | oyg_jget "settings.$2"
}

oyg_setting_set() {
    case "$3" in
        true|false) _v=$3 ;;
        *) _v="\"$3\"" ;;
    esac
    oyg_luna luna://com.webos.settingsservice/setSystemSettings \
        "{\"category\":\"$1\",\"settings\":{\"$2\":$_v}}" \
        | oyg_jok
}

oyg_default_route() {
    ip route show default 2>/dev/null \
        | awk -v w="$1" '/^default/ { for (i = 1; i <= NF; i++) if ($i == w) { print $(i + 1); exit } }'
}

oyg_dns_bind() {
    cat "$OYG_ROOT/dns.bind" 2>/dev/null || printf '127.0.0.2\n'
}

# BusyBox 1.24 (webOS 4) prints "Address 1: ip name", newer builds
# "Address: ip"; the addresses before "Name:" are the server's own.
oyg_dns_answers() {
    awk '/^Name:/ { n = 1; next }
        n && /^Address[ 0-9]*:/ {
            sub(/^Address[ 0-9]*:[ \t]*/, ""); sub(/[ \t#].*/, ""); print
        }'
}

# Not nslookup: BusyBox 1.24's takes no -port/-timeout, and a blocked name
# answering 0.0.0.0 is not a failure.
oyg_sink_probe() {
    have node || return 1
    node "$1" --probe "$2" "$3" "${4:-probe.own-your-glass.invalid}" 2>/dev/null
}

# dnssink.js ignores a line more than an hour ahead: so does this.
oyg_store_window_left() {
    awk -v now="$(date +%s)" '
        NF == 2 && $1 ~ /^[0-9]+$/ && $1 > now && $1 - now <= 3600 && $1 > end { end = $1 }
        END { if (!end) exit 1; print int((end - now + 59) / 60) }' "$OYG_ROOT/dns-open" 2>/dev/null
}

# Signalling or reloading connmand once took this TV off the network for
# ~30 minutes (no ExecReload: systemd sent SIGHUP, which tore Wi-Fi down;
# see the post-mortem in scripts/dns.sh). The patterns are built from
# fragments so this file never holds them whole, and POST-MORTEM blocks in
# the scanned files may quote them.
oyg_guard_connman_route() {
    _g_bad=0
    for _g_f in "$@"; do
        [ -r "$_g_f" ] || continue
        _g_tmp=$(mktemp 2>/dev/null) || continue
        sed '/^# ==== POST-MORTEM/,/^# ==== END POST-MORTEM/d' "$_g_f" >"$_g_tmp" 2>/dev/null || true
        for _g_p in "kill -""HUP" "kill -s ""HUP" "killall -""HUP" \
                    "systemctl re""load connman" "systemctl re""start connman" \
                    "Nameservers=127.0.0.2"";"; do
            if grep -F -e "$_g_p" "$_g_tmp" >/dev/null 2>&1; then
                err "guard: FORBIDDEN ConnMan pattern '$_g_p' found in $_g_f — the ConnMan route took this TV offline for ~30 min once; NEVER signal/reload/restart connmand (see scripts/dns.sh post-mortem)"
                _g_bad=1
            fi
        done
        rm -f "$_g_tmp" 2>/dev/null || true
    done
    [ "$_g_bad" = "0" ]
}
