#!/bin/sh
# ==== POST-MORTEM: why there is no ConnMan code here ====
# Editing ConnMan's service settings and nudging connmand took this TV off
# the network for ~30 minutes. The settings edited were the p2p
# pseudo-service's, not the Wi-Fi service's; and `systemctl reload connman`
# has no ExecReload, so systemd sent SIGHUP, which on this build tears Wi-Fi
# down. The settings file was byte-identical afterwards: the signal alone
# did it. Never signal, reload or restart connmand from here. main refuses
# to run while kill -HUP, systemctl reload|restart connman or
# Nameservers=127.0.0.2; appear outside this block, here or in watch-dns.sh.
# ==== END POST-MORTEM ====

set -u

OYG_HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# Sourced from `bash -c`, $0 is "bash".
if [ -r "$OYG_HERE/../lib/common.sh" ]; then
    . "$OYG_HERE/../lib/common.sh"
elif [ -n "${OYG_ROOT:-}" ] && [ -r "$OYG_ROOT/lib/common.sh" ]; then
    . "$OYG_ROOT/lib/common.sh"
else
    echo "dns.sh: cannot locate lib/common.sh" >&2
    exit 1
fi

RESOLVER="$OYG_HERE/dnssink.js"
WATCHDOG="$OYG_HERE/watch-dns.sh"
CONNMANCTL=/usr/bin/connmanctl
VARIANT_C_LAUNCHER=/etc/systemd/system/scripts/connman.sh
ROLLBACK_C="$OYG_HERE/rollback-c.sh"

DNS_BIND=${OYG_DNS_BIND:-$(oyg_dns_bind)}
DNS_PORT=53
DNS_LOG="$OYG_ROOT/dns.log"
AUDIT_LOG="$OYG_ROOT/dns-audit.log"
HOSTS_FILE="$OYG_ROOT/hosts"
STORE_OPEN="$OYG_ROOT/dns-open"
# What the LG store needs (#9): the store itself, app licences and the check
# of its pictures, then downloads and pictures.
STORE_NAMES="nextlgsdp.com lgwebostv.com security.lgtvsdp.com ngfts.tv.wiselg.com eic-gfts.tv.wiselg.com"
STATE_PID="$OYG_ROOT/dns.pid"
# On tmpfs, like OYG_RUN_LOCK. start and store-open stop and start the sink:
# two at once would kill each other's.
DNS_LOCK=/tmp/oyg-dns.lock
DNS_LOCK_WAIT=60
WATCHDOG_PID="$OYG_ROOT/watch-dns.pid"
TIMER_PID="$OYG_ROOT/dns-autorevert.pid"
RESOLV_TARGET=/etc/resolv.conf
RESOLV_SRC="$OYG_ROOT/resolv.conf.sinkhole"
AUTO_REVERT_SECS=${OYG_DNS_AUTO_REVERT:-180}

# Not lib's: nothing here is dry-run aware, so OYG_DRY_RUN must not let a
# non-root caller through.
require_root() {
    [ "$(id -u 2>/dev/null)" = "0" ] && return 0
    err "dns: must be run as root (or under sudo)"
    exit 1
}

_accept_upstream() {
    case $1 in
        "" | 0.0.0.0 | 127.* | ::1 | :: | "$DNS_BIND") ;;
        *) printf '%s %s\n' "$1" "$2"; return 0 ;;
    esac
    [ -z "$1" ] || warn "dns: upstream '$1' from $2 is loopback/self — rejected (would forward to ourselves)"
    return 1
}

# Prints "<ip> <source>". Loopback and the sink's own address are refused:
# once ConnMan adopted the sink as the service DNS, every source named it,
# the sink forwarded to itself and the TV had no DNS at all (2026-09-14).
discover_upstream() {
    _accept_upstream "${OYG_DNS_UPSTREAM:-}" OYG_DNS_UPSTREAM && return 0
    if have "$CONNMANCTL"; then
        _du_ip=$("$CONNMANCTL" services 2>/dev/null \
            | sed -n 's/.*Nameservers=\(\([0-9]\{1,3\}\.\)\{3\}[0-9]\{1,3\}\).*/\1/p' | head -n 1)
        _accept_upstream "$_du_ip" connmanctl && return 0
    fi
    if have luna-send; then
        _du_status=$(oyg_luna luna://com.webos.service.connectionmanager/getStatus '{}')
        # Only dns1/dns2: the first IPv4 in getStatus is the netmask.
        for _du_key in dns1 dns2; do
            _du_ip=$(printf '%s' "$_du_status" | tr ',' '\n' | grep "\"$_du_key\"" \
                | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n 1)
            _accept_upstream "$_du_ip" "luna-send($_du_key)" && return 0
        done
    fi
    _du_ip=$(oyg_default_route via)
    _accept_upstream "$_du_ip" gateway && return 0
    _accept_upstream "$(state_get dns.upstream 2>/dev/null)" "cached(state)"
}

# Sets $up: the recorded upstream, else a fresh discovery, then recorded.
_load_upstream() {
    up=$(state_get dns.upstream 2>/dev/null)
    [ -n "$up" ] && return 0
    up=$(discover_upstream) || return 1
    up=${up%% *}
    state_put dns.upstream "$up"
}

# Without node there is no probe: a sink that cannot be tested passes.
_probe_resolver_direct() {
    have node || return 0
    oyg_sink_probe "$RESOLVER" "$DNS_BIND" "$DNS_PORT"
}

resolver_alive() {
    oyg_live_pid "$STATE_PID" >/dev/null && _probe_resolver_direct
}

# watch-wake runs start when the TV wakes, at its busiest: one missed probe
# under load is not a death (watch-dns.sh waits for two).
_sink_answers() {
    _sa_n=0
    until resolver_alive; do
        oyg_pid_runs "$STATE_PID" dnssink >/dev/null || return 1
        _sa_n=$((_sa_n + 1))
        [ "$_sa_n" -lt 3 ] || return 1
        oyg_nap 1
    done
}

_start_resolver() {
    if ! pair=$(discover_upstream); then
        err "dns: could not discover an upstream resolver"
        err "dns:   set OYG_DNS_UPSTREAM=<ip> or fix DHCP-advertised DNS"
        return 2
    fi
    upstream=${pair%% *}
    state_put dns.upstream "$upstream"
    state_put dns.upstream.src "${pair#* }"
    ok "dns: upstream discovered via ${pair#* } -> $upstream"

    ensure_dirs
    : >>"$AUDIT_LOG"
    rm -f "$STORE_OPEN" 2>/dev/null
    rev=$(_resolver_rev)
    nohup node "$RESOLVER" --bind "$DNS_BIND" --port "$DNS_PORT" --upstream "$upstream" \
        --hosts "$HOSTS_FILE" --audit "$AUDIT_LOG" --open "$STORE_OPEN" ${rev:+--rev "$rev"} \
        >>"$DNS_LOG" 2>&1 &
    pid=$!
    oyg_nap 0.4
    if ! kill -0 "$pid" 2>/dev/null; then
        err "dns: resolver process exited immediately (check $DNS_LOG)"
        return 1
    fi
    printf '%s\n' "$pid" >"$STATE_PID"
    ok "dns: resolver started: $DNS_BIND:$DNS_PORT pid=$pid upstream=$upstream"

    # Early in boot the sink can take seconds to bind: a single probe 0.4 s
    # after the spawn found nothing, and the boot went on without a resolver.
    n=0
    until _probe_resolver_direct; do
        n=$((n + 1))
        if [ "$n" -ge 10 ] || ! kill -0 "$pid" 2>/dev/null; then
            err "dns: resolver up but NOT answering blocked queries on $DNS_BIND:$DNS_PORT — aborting before touching resolv.conf"
            kill -TERM "$pid" 2>/dev/null
            rm -f "$STATE_PID" 2>/dev/null
            return 1
        fi
        sleep 1
    done
    ok "dns: resolver verified answering on $DNS_BIND:$DNS_PORT (blocked -> 0.0.0.0/::)"
}

_signal_resolver() {
    if kill -"$1" "$2" 2>/dev/null; then
        ok "dns: $1 $2"
    else
        warn "dns: could not $1 resolver pid=$2"
    fi
}

# A new sink started while the old one still held the port failed with
# EADDRNOTAVAIL (watch-dns.sh), so this waits for it to go.
_stop_resolver() {
    if _sr_pid=$(oyg_pid_runs "$STATE_PID" dnssink); then
        _signal_resolver TERM "$_sr_pid"
        _sr_n=0
        while [ "$_sr_n" -lt 20 ] && kill -0 "$_sr_pid" 2>/dev/null; do
            oyg_nap 0.2
            _sr_n=$((_sr_n + 1))
        done
        if kill -0 "$_sr_pid" 2>/dev/null; then
            _signal_resolver KILL "$_sr_pid"
            oyg_nap 0.5
        fi
    fi
    rm -f "$STATE_PID" 2>/dev/null
}

_resolver_rev() {
    md5sum <"${1:-$RESOLVER}" 2>/dev/null | cut -c1-12
}

# A sink keeps the code it started with: after an update, Apply would leave
# the old one running until a reboot. Each sink is judged by the file it
# runs: the app runs its own toolkit copy, the boot hook and watchers the
# installed one, and judged by each other's they would swap sinks back and
# forth.
_resolver_too_old() {
    _rt_pid=$(oyg_pid_runs "$STATE_PID" dnssink) || return 1
    oyg_pid_runs "$STATE_PID" "--open " >/dev/null || return 0
    _rt_js=$(tr '\0' '\n' 2>/dev/null <"$OYG_PROC/$_rt_pid/cmdline" | sed -n 2p)
    [ -n "$_rt_js" ] || return 1
    _rt_rev=$(_resolver_rev "$_rt_js")
    [ -n "$_rt_rev" ] && ! oyg_pid_runs "$STATE_PID" "--rev $_rt_rev" >/dev/null
}

# _replace_resolver MESSAGE
_replace_resolver() {
    if [ ! -r "$RESOLVER" ] || ! have node; then
        err "dns: cannot replace the resolver: node or $RESOLVER is missing"
        return 1
    fi
    ok "$1"
    _stop_resolver
    _start_resolver && return 0
    cmd_revert
    err "dns: the new resolver did not start, so DNS blocking is off until it is turned on again"
    return 1
}

_dns_lock() {
    oyg_lock_dir "$DNS_LOCK" "$DNS_LOCK_WAIT" "dns.sh run" || return 1
    trap 'rm -rf "$DNS_LOCK"' EXIT
}

# Close and Turn off must act even when another run hangs.
_dns_lock_or_go() {
    _dns_lock || warn "dns: going ahead without the lock"
}

_store_blocked() {
    awk -v names="$STORE_NAMES" '
        BEGIN { n = split(names, want, " ") }
        $1 == "0.0.0.0" || $1 == "::1" {
            for (i = 1; i <= n; i++)
                if (want[i] == $2 || substr(want[i], length(want[i]) - length($2)) == "." $2) f = 1
        }
        END { if (!f) exit 1 }' "$HOSTS_FILE" 2>/dev/null
}

# /etc/resolv.conf links to /var/lib/misc/resolv.conf here: the bind lands
# on, and mountinfo records, the resolved path.
_resolv_real_target() {
    if have readlink && _rt=$(readlink -f "$RESOLV_TARGET" 2>/dev/null) && [ -n "$_rt" ]; then
        printf '%s' "$_rt"
        return 0
    fi
    _rt=$RESOLV_TARGET
    _rt_n=0
    while [ -L "$_rt" ] && [ "$_rt_n" -lt 10 ]; do
        _rt_link=$(readlink "$_rt" 2>/dev/null) || break
        case $_rt_link in
            /*) _rt=$_rt_link ;;
            *) _rt=$(dirname "$_rt")/$_rt_link ;;
        esac
        _rt_n=$((_rt_n + 1))
    done
    printf '%s' "$_rt"
}

_resolv_is_mounted() {
    oyg_mounted "$RESOLV_TARGET" || oyg_mounted "$(_resolv_real_target)"
}

_resolv_content_ok() {
    [ "$(awk '$1 == "nameserver" { print $2; exit }' "$RESOLV_TARGET" 2>/dev/null)" = "$DNS_BIND" ]
}

# Sink only: a resolver that rotates servers, asks them in parallel or moves
# on after a slow answer reached the ISP unfiltered through a second line
# (F47). Rewritten in place, never moved, so a live bind shows the change.
_write_resolv_src() {
    _ws=$(printf '# own-your-glass DNS sinkhole (managed file; bind-mounted over /etc/resolv.conf)\nnameserver %s' "$DNS_BIND")
    if [ "$(oyg_option OYG_DNS_FALLBACK network.dns_fallback)" = "1" ]; then
        _ws=$(printf '%s\nnameserver %s' "$_ws" "$1")
    fi
    if [ "$(cat "$RESOLV_SRC" 2>/dev/null)" != "$_ws" ]; then
        printf '%s\n' "$_ws" >"$RESOLV_SRC" 2>/dev/null || return 1
    fi
    chmod 0644 "$RESOLV_SRC" 2>/dev/null
    return 0
}

# Read-only: under Variant C connmand rewrites resolv.conf in place, and
# through a writable bind that write landed in $RESOLV_SRC (at boot it undid
# fail-closed 3 s after mounting). Writes to $RESOLV_SRC itself still show
# through. 0644 as ConnMan's own file: the umask would make it root-only.
_resolv_mount() {
    chmod 0644 "$RESOLV_SRC" 2>/dev/null
    mount --bind "$RESOLV_SRC" "$RESOLV_TARGET" 2>/dev/null || return 1
    _resolv_lock || warn "dns: could not make the resolv.conf override read-only — connmand can still overwrite it"
    return 0
}

_resolv_lock() {
    _rl=$(_resolv_real_target)
    awk -v t="$_rl" '$5 == t { split($6, o, ","); r = (o[1] == "ro") } END { exit !r }' \
        /proc/self/mountinfo 2>/dev/null && return 0
    mount -o remount,ro,bind "$_rl" 2>/dev/null
}

_resolv_umount() {
    umount "$RESOLV_TARGET" 2>/dev/null || umount "$(_resolv_real_target)" 2>/dev/null
}

# No nslookup options: BusyBox 1.24 rejects them.
_verify_default_path() {
    have nslookup || return 0
    case $(nslookup probe.own-your-glass.invalid 2>&1 | oyg_dns_answers) in
        *0.0.0.0* | *::*) ;;
        *) return 1 ;;
    esac
    for _vd in $(nslookup www.youtube.com 2>&1 | oyg_dns_answers); do
        case $_vd in
            127.* | 0.0.0.0 | :: | "") ;;
            *.*.*.*) return 0 ;;
        esac
    done
    return 1
}

_arm_autorevert() {
    _cancel_autorevert
    nohup sh "$0" _autorevert "$AUTO_REVERT_SECS" </dev/null >>"$DNS_LOG" 2>&1 &
    printf '%s\n' "$!" >"$TIMER_PID" 2>/dev/null
    ok "dns: auto-revert armed: override auto-unmounts in ${AUTO_REVERT_SECS}s unless confirmed (pid $!)"
}

_cancel_autorevert() {
    _ca=$(oyg_pid_runs "$TIMER_PID" _autorevert)
    rm -f "$TIMER_PID" 2>/dev/null
    if [ -n "$_ca" ] && [ "$_ca" != "$$" ]; then
        kill -TERM "$_ca" 2>/dev/null
        ok "dns: auto-revert disarmed (pid $_ca)"
    fi
    return 0
}

_autorevert() {
    printf '%s\n' "$$" >"$TIMER_PID" 2>/dev/null
    sleep "$1" 2>/dev/null || sleep 180
    rm -f "$TIMER_PID" 2>/dev/null
    if [ "$(state_get dns.applied 2>/dev/null)" = "1" ]; then
        warn "dns: auto-revert timer fired: undoing the resolv.conf override"
        cmd_revert
    else
        log "dns: auto-revert timer fired: no override applied, nothing to undo"
    fi
    exit 0
}

_spawn_watchdog() {
    [ -r "$WATCHDOG" ] || return 0
    oyg_pid_runs "$WATCHDOG_PID" watch-dns >/dev/null && return 0
    rm -f "$WATCHDOG_PID" 2>/dev/null
    nohup sh "$WATCHDOG" </dev/null >>"$DNS_LOG" 2>&1 &
    # Time for the watchdog to write its own pid file.
    oyg_nap 0.3
    ok "dns: watchdog spawned"
}

cmd_start() {
    require_root
    [ -r "$RESOLVER" ] || { err "dns: resolver not found at $RESOLVER"; return 1; }
    have node || { err "dns: node missing from PATH"; return 1; }
    if ! _sink_answers; then
        if oyg_pid_runs "$STATE_PID" dnssink >/dev/null; then
            _replace_resolver "dns: replacing a resolver that does not answer" || return 1
        else
            _start_resolver || return $?
        fi
    elif _resolver_too_old; then
        _replace_resolver "dns: replacing a resolver that runs an older dnssink.js" || return 1
    else
        ok "dns: resolver already running on $DNS_BIND:$DNS_PORT (pid $(cat "$STATE_PID" 2>/dev/null))"
    fi
    cmd_apply --keep
}

cmd_apply() {
    require_root
    if ! resolver_alive; then
        err "dns: resolver is not answering on $DNS_BIND:$DNS_PORT — refusing to point resolv.conf at it"
        err "dns:   run: scripts/dns.sh start"
        return 1
    fi
    if ! _load_upstream; then
        err "dns: cannot discover the real upstream — not applying the override"
        return 2
    fi
    ensure_dirs
    oyg_option_save OYG_DNS_FALLBACK network.dns_fallback
    if ! _write_resolv_src "$up"; then
        err "dns: cannot write $RESOLV_SRC"
        return 1
    fi

    if _resolv_is_mounted; then
        ok "dns: resolv.conf override already mounted"
        _resolv_lock || warn "dns: could not make the resolv.conf override read-only"
        if ! _resolv_content_ok; then
            warn "dns: override mounted but content clobbered (ConnMan regenerated resolv.conf) — re-writing in place"
            _write_resolv_src "$up"
            if ! _resolv_content_ok; then
                warn "dns: content still wrong after re-write — unmounting and mounting fresh"
                _resolv_umount
            fi
        fi
    fi
    if ! _resolv_is_mounted; then
        _arm_autorevert
        if ! _resolv_mount; then
            err "dns: mount --bind failed — the TV keeps ConnMan's own resolv.conf; auto-revert is running"
            return 1
        fi
        ok "dns: bind-mounted $RESOLV_SRC over $RESOLV_TARGET (read-only)"
    fi

    state_put dns.applied 1
    # Only where the network module recorded the choice: on stays on across reboots.
    [ -z "$(state_get network.dns_resolver)" ] || state_put network.dns_resolver 1

    if ! _verify_default_path; then
        err "dns: default-path DNS check FAILED after mounting — reverting immediately"
        cmd_revert
        return 1
    fi
    ok "dns: default-path DNS verified (blocked -> 0.0.0.0/::, allowed -> real IP)"

    if [ "${1:-}" = "--keep" ]; then
        _cancel_autorevert
        ok "dns: override confirmed (auto-revert disarmed)"
    else
        warn "dns: override is TENTATIVE — auto-revert will undo it in ${AUTO_REVERT_SECS}s unless you run: scripts/dns.sh confirm"
    fi
    _spawn_watchdog
    return 0
}

cmd_failclosed() {
    require_root
    ensure_dirs
    if _resolv_is_mounted; then
        ok "dns: resolv.conf override already mounted — fail-closed not needed"
        return 0
    fi
    if ! printf '# own-your-glass DNS sinkhole — boot fail-closed: sink only until dns.sh start\nnameserver %s\n' \
        "$DNS_BIND" >"$RESOLV_SRC" 2>/dev/null; then
        err "dns: fail-closed: cannot write $RESOLV_SRC"
        return 1
    fi
    _arm_autorevert
    if ! _resolv_mount; then
        _cancel_autorevert
        err "dns: fail-closed: mount --bind failed — boot DNS stays on ConnMan's resolv.conf"
        return 1
    fi
    state_put dns.applied 1
    ok "dns: fail-closed: resolv.conf names only $DNS_BIND until the resolver is up"
}

cmd_ensure() {
    require_root
    [ "$(state_get dns.applied 2>/dev/null)" = "1" ] || return 0
    if ! _load_upstream; then
        warn "dns: cannot re-assert the override (no upstream discovered)"
        return 1
    fi
    ensure_dirs
    _write_resolv_src "$up" || return 1
    if _resolv_is_mounted; then
        _resolv_content_ok || _write_resolv_src "$up"
        if _resolv_content_ok; then
            _resolv_lock || warn "dns: could not make the resolv.conf override read-only"
            return 0
        fi
        warn "dns: resolv.conf mount present but content wrong — unmounting and re-mounting"
        _resolv_umount
    fi
    _resolv_is_mounted && return 0
    if ! _resolv_mount; then
        warn "dns: re-mount failed — resolv.conf is ConnMan's own until the next ensure"
        return 1
    fi
    ok "dns: re-asserted: bind-mounted $RESOLV_SRC over $RESOLV_TARGET (read-only)"
}

cmd_confirm() {
    require_root
    _cancel_autorevert
    ok "dns: override confirmed (auto-revert disarmed)"
}

cmd_revert() {
    require_root
    _cancel_autorevert
    rv=0
    if ! _resolv_is_mounted; then
        ok "dns: no resolv.conf override mounted"
    elif _resolv_umount; then
        ok "dns: unmounted the resolv.conf override — TV back on ConnMan's own resolv.conf"
    else
        err "dns: umount failed — override still in place"
        rv=1
    fi
    state_drop dns.applied
    state_drop dns.upstream
    # Under Variant C connmand has no DNS proxy and LG's daemons ask
    # 127.0.0.1:53 themselves: with no sink there, only the stock connmand
    # answers them.
    oyg_pid_runs "$STATE_PID" dnssink >/dev/null || _undo_variant_c || rv=1
    return $rv
}

# Once the sink has let go of 127.0.0.1:53: finding the port taken, the stock
# connmand's proxy fell back to ::1, which does not answer on this TV, and
# wrote "nameserver ::1": no DNS until a reboot (2026-10-26).
_undo_variant_c() {
    oyg_mounted "$VARIANT_C_LAUNCHER" || return 0
    _uv_n=0
    while [ "$_uv_n" -lt 25 ] && grep -q ' 0100007F:0035 ' /proc/net/udp 2>/dev/null; do
        oyg_nap 0.2
        _uv_n=$((_uv_n + 1))
    done
    _uv_rb=$ROLLBACK_C
    [ -r "$_uv_rb" ] || _uv_rb="$OYG_ROOT/rollback-c.sh"
    [ -r "$_uv_rb" ] && ROLLBACK_NO_SINK=1 sh "$_uv_rb"
    if oyg_mounted "$VARIANT_C_LAUNCHER"; then
        warn "dns: Variant C still active (patched connman launcher mounted) — connmand stays proxy-less until reboot"
        return 1
    fi
    # dns.bind exists only under Variant C; without it everything uses 127.0.0.2.
    rm -f "$OYG_ROOT/dns.bind" "$OYG_ROOT/go-c.done" 2>/dev/null
    ok "dns: Variant C undone (stock connman launcher restored)"
}

cmd_stop() {
    require_root
    stop_rc=0

    if wpid=$(oyg_pid_runs "$WATCHDOG_PID" watch-dns); then
        kill -TERM "$wpid" 2>/dev/null
        ok "dns: stopped watchdog (pid $wpid)"
    fi
    rm -f "$WATCHDOG_PID" 2>/dev/null

    _cancel_autorevert
    cmd_revert

    if [ -r "$STATE_PID" ]; then
        _stop_resolver
    else
        ok "dns: no resolver pid file"
    fi
    rm -f "$STORE_OPEN" 2>/dev/null

    _undo_variant_c || stop_rc=1
    rm -f "$OYG_ROOT/dns.bind" "$OYG_ROOT/go-c.done" 2>/dev/null

    state_drop dns.applied
    state_drop dns.upstream
    # Turned off stays off: the boot hook starts the sink only while
    # network.dns_resolver=1.
    [ -z "$(state_get network.dns_resolver)" ] || state_put network.dns_resolver 0
    ok "dns: stopped"
    return $stop_rc
}

cmd_status() {
    require_root
    printf '%s\n' "== dns status =="
    if resolver_alive; then
        print_status OK "resolver listening on $DNS_BIND:$DNS_PORT (pid $(cat "$STATE_PID" 2>/dev/null))"
    elif [ -r "$STATE_PID" ]; then
        print_status FAIL "resolver dead; pid-file present but process gone"
    else
        print_status N/A "resolver not running"
    fi

    if [ "$(state_get dns.applied 2>/dev/null)" = "1" ]; then
        if ! _resolv_is_mounted; then
            print_status FAIL "dns.applied=1 but no resolv.conf override mount (re-apply: scripts/dns.sh start)"
        elif _resolv_content_ok; then
            print_status OK "resolv.conf override mounted + carries nameserver $DNS_BIND first ($(_resolv_real_target))"
        else
            print_status PARTIAL "resolv.conf override mounted but content clobbered (watchdog should re-assert)"
        fi
        up=$(state_get dns.upstream 2>/dev/null)
        [ -z "$up" ] || print_status OK "upstream=$up (the resolver forwards to it)"
        if [ -r "$TIMER_PID" ]; then
            tp=$(cat "$TIMER_PID" 2>/dev/null)
            print_status PARTIAL "auto-revert armed (pid ${tp:-?}) — run 'scripts/dns.sh confirm' to make the override permanent"
        fi
    else
        print_status N/A "no resolv.conf override applied"
    fi

    if [ -f "$AUDIT_LOG" ]; then
        lines=$(wc -l <"$AUDIT_LOG" 2>/dev/null | tr -d ' ')
        print_status OK "audit log: $AUDIT_LOG ($lines lines)"
        [ "$lines" = "0" ] || print_status OK "recent: $(tail -n 3 "$AUDIT_LOG" 2>/dev/null | tr '\n' '|')"
    else
        print_status N/A "no audit log yet"
    fi

    if pair=$(discover_upstream); then
        print_status OK "upstream=${pair%% *} (via ${pair#* })"
    else
        print_status FAIL "could not discover an upstream resolver"
    fi

    if left=$(oyg_store_window_left); then
        print_status PARTIAL "LG store open for $left more min ($(awk '{ printf "%s ", $2 }' "$STORE_OPEN" 2>/dev/null)reach LG)"
    fi
}

cmd_store_open() {
    require_root
    mins=${1:-15}
    case $mins in
        "" | *[!0-9]*) mins=0 ;;
    esac
    # $((08)) is an error in sh: a leading 0 means octal.
    mins=${mins#"${mins%%[!0]*}"}
    case $mins in
        [1-9] | [1-5][0-9] | 60) ;;
        *)
            err "dns: store-open takes minutes, 1 to 60: ${1:-}"
            return 64
            ;;
    esac
    if ! _sink_answers; then
        if [ "$(state_get dns.applied 2>/dev/null)" = 1 ]; then
            err "dns: the resolver is not answering: try again once the watchdog has restarted it"
            return 1
        fi
        ok "dns: DNS blocking is off, so the LG store is not blocked"
        return 0
    fi
    if ! _store_blocked; then
        ok "dns: the LG store is not blocked: the lists in use leave it open"
        return 0
    fi
    if _resolver_too_old; then
        _replace_resolver "dns: replacing a resolver that runs an older dnssink.js" || return 1
    fi
    closes=$(($(date +%s) + mins * 60))
    for name in $STORE_NAMES; do
        printf '%s %s\n' "$closes" "$name"
    done >"$STORE_OPEN.new" && mv "$STORE_OPEN.new" "$STORE_OPEN" || {
        rm -f "$STORE_OPEN.new" 2>/dev/null
        err "dns: cannot write $STORE_OPEN"
        return 1
    }
    ok "dns: LG store open for $mins minutes; it closes by itself"
    ok "dns:   reaching LG meanwhile: $STORE_NAMES"
}

cmd_store_close() {
    require_root
    rm -f "$STORE_OPEN" 2>/dev/null
    ok "dns: LG store blocked again"
}

cmd_log() {
    if [ ! -f "$AUDIT_LOG" ]; then
        err "dns: no audit log at $AUDIT_LOG yet — start the resolver first"
        return 1
    fi
    exec tail -F "$AUDIT_LOG"
}

cmd_test() {
    if [ $# -lt 1 ]; then
        set -- ngfts.nextlgsdp.com es.nextlgsdp.com www.youtube.com github.com
        warn "dns: no domain given; using built-in sample set"
    fi
    if ! resolver_alive; then
        err "dns: resolver is not running on $DNS_BIND:$DNS_PORT — try: scripts/dns.sh start"
        return 1
    fi
    printf '%s\n' "== dns test against $DNS_BIND:$DNS_PORT =="
    if ! have nslookup; then
        warn "dns: nslookup not on PATH — skipping live queries"
        return 0
    fi
    for d in "$@"; do
        printf '\n--- %s ---\n' "$d"
        nslookup "$d" "$DNS_BIND" 2>&1 | sed 's/^/  /'
    done
    if [ -f "$AUDIT_LOG" ]; then
        printf '\n--- last 5 audit-log lines ---\n'
        tail -n 5 "$AUDIT_LOG" 2>/dev/null | sed 's/^/  /'
    fi
    return 0
}

usage() {
    cat <<EOF
dns.sh — on-device DNS sinkhole operator (resolv.conf bind-mount route)

Usage:
  scripts/dns.sh start              # resolver up + apply + confirm (permanent)
  scripts/dns.sh failclosed         # boot: resolv.conf -> sink only until start
                                    # (auto-revert armed; start disarms it)
  scripts/dns.sh apply [--keep]     # mount the resolv.conf override; auto-revert
                                    # armed unless --keep (or run: confirm)
  scripts/dns.sh ensure             # idempotent re-assert (watchdog)
  scripts/dns.sh confirm            # disarm the auto-revert timer
  scripts/dns.sh revert             # undo the override (umount), resolver stays up
  scripts/dns.sh stop               # full teardown (watchdog, override, resolver)
  scripts/dns.sh status             # print what is live
  scripts/dns.sh log                # tail the audit log
  scripts/dns.sh test [domain ...]  # live probes against 127.0.0.2
  scripts/dns.sh store-open [MIN]   # let the LG store through
                                    # for MIN minutes (1-60, default 15)
  scripts/dns.sh store-close        # block the LG store again now

State keys managed under \$OYG_ROOT/state:
  dns.applied        1 if the resolv.conf override is in place
  dns.upstream       real upstream the resolver forwards to

Auto-revert: every apply arms a background job that unmounts the override
after ~180 s (OYG_DNS_AUTO_REVERT) unless disarmed by 'confirm' / start.
Never signals, reloads or restarts connmand (see the post-mortem above).
EOF
}

main() {
    if ! oyg_guard_connman_route "$OYG_HERE/dns.sh" "$WATCHDOG"; then
        err "dns: ConnMan signal/reload pattern detected — refusing to run. See the post-mortem in this file."
        exit 1
    fi
    sub=${1:-help}
    [ $# -gt 0 ] && shift
    case $sub in
        start) _dns_lock && cmd_start ;;
        failclosed) cmd_failclosed ;;
        apply) cmd_apply "$@" ;;
        ensure) cmd_ensure ;;
        confirm) cmd_confirm ;;
        revert) cmd_revert ;;
        stop) _dns_lock_or_go; cmd_stop ;;
        status) cmd_status ;;
        log) cmd_log ;;
        test) cmd_test "$@" ;;
        store-open) _dns_lock && cmd_store_open "$@" ;;
        store-close) _dns_lock_or_go; cmd_store_close ;;
        _autorevert) _autorevert "${1:-$AUTO_REVERT_SECS}" ;;
        -h | --help | help) usage ;;
        *) err "dns: unknown subcommand: $sub"; usage; exit 64 ;;
    esac
}

# Tests set OYG_DNS_LIB to load the functions without running anything.
[ -n "${OYG_DNS_LIB:-}" ] || main "$@"
