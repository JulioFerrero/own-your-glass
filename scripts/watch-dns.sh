#!/bin/sh
# Never signals, reloads or restarts connmand: see the post-mortem in dns.sh.

set -u

OYG_HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$OYG_HERE/../lib/common.sh"

PROBE_INTERVAL=${OYG_WATCHDNS_INTERVAL:-15}
PROBE_EVERY=${OYG_WATCHDNS_PROBE_EVERY:-8}
RESTART_TRIES=${OYG_WATCHDNS_TRIES:-3}
RESTART_GAP=${OYG_WATCHDNS_GAP:-2}
FAILS_BEFORE_ACTION=${OYG_WATCHDNS_FAILS:-2}
STATE_PID="$OYG_ROOT/dns.pid"
WATCHDOG_PID="$OYG_ROOT/watch-dns.pid"
# Under Variant C the sink is on 127.0.0.1: probing a hardcoded 127.0.0.2
# reverted a healthy override (2026-09-14).
DNS_BIND=$(oyg_dns_bind)
DNS_PORT=53
RESOLV_TARGET=/etc/resolv.conf
RESOLV_REAL=$(readlink -f "$RESOLV_TARGET" 2>/dev/null || printf '%s' "$RESOLV_TARGET")

printf '%s\n' "$$" >"$WATCHDOG_PID"

# Any well-formed reply counts: a blocked name answers 0.0.0.0, and a probe
# that parsed nslookup text took that for a dead sink and killed it
# (2026-09-14). Without node there is no probe, and the sink passes.
probe_resolver() {
    have node || return 0
    oyg_sink_probe "$OYG_HERE/dnssink.js" "$DNS_BIND" "$DNS_PORT"
}

# Sets $pid. The cmdline check keeps a reused pid from passing for the sink.
resolver_pid_ok() {
    pid=$(oyg_live_pid "$STATE_PID") && grep -q dnssink "/proc/$pid/cmdline" 2>/dev/null
}

# One awk per tick, the same test dns.sh ensure makes: running ensure and a
# node probe on every tick cost 1.4% of a core around the clock (2026-10-22).
override_ok() {
    awk -v a="$RESOLV_TARGET" -v b="$RESOLV_REAL" -v s="$DNS_BIND" '
        FILENAME == "/proc/mounts" {
            if (($2 == a || $2 == b) && $4 ~ /^ro(,|$)/) m = 1
            next
        }
        $1 == "nameserver" { ok = ($2 == s); exit }
        END { exit (m && ok) ? 0 : 1 }' /proc/mounts "$RESOLV_TARGET" 2>/dev/null
}

# The old socket must be gone first: a replacement started while it was
# still held failed with EADDRNOTAVAIL, over and over.
restart_resolver() {
    if resolver_pid_ok; then
        warn "watch-dns: stopping unresponsive resolver pid $pid"
        kill -TERM "$pid" 2>/dev/null
        n=0
        while [ "$n" -lt 20 ] && kill -0 "$pid" 2>/dev/null; do
            oyg_nap 0.2
            n=$((n + 1))
        done
        if kill -0 "$pid" 2>/dev/null; then
            kill -KILL "$pid" 2>/dev/null
            oyg_nap 0.5
        fi
    fi
    "$OYG_HERE/dns.sh" start >/dev/null 2>&1
    sleep 1
    probe_resolver
}

restart_with_retries() {
    i=1
    while [ "$i" -le "$RESTART_TRIES" ]; do
        if restart_resolver; then
            ok "watch-dns: restart succeeded on try $i"
            return 0
        fi
        i=$((i + 1))
        oyg_nap "$RESTART_GAP"
    done
    return 1
}

main() {
    if ! oyg_guard_connman_route "$OYG_HERE/dns.sh" "$OYG_HERE/watch-dns.sh"; then
        err "watch-dns: ConnMan signal/reload pattern detected — refusing to run"
        rm -f "$WATCHDOG_PID" 2>/dev/null
        exit 1
    fi
    log "watch-dns: starting (interval=${PROBE_INTERVAL}s probe-every=${PROBE_EVERY} tries=${RESTART_TRIES} fails-before-action=${FAILS_BEFORE_ACTION})"
    trap 'rm -f "$WATCHDOG_PID" 2>/dev/null; exit 0' TERM INT

    fails=0
    tick=0
    while :; do
        oyg_nap "$PROBE_INTERVAL"
        [ "$(state_get dns.applied 2>/dev/null)" = "1" ] || { fails=0; continue; }

        override_ok || "$OYG_HERE/dns.sh" ensure >/dev/null 2>&1 \
            || warn "watch-dns: re-assert of the resolv.conf override failed"

        # A sink that is running is probed every PROBE_EVERY ticks; a missing
        # one, or one whose last probe failed, on every tick.
        tick=$((tick + 1))
        if [ "$fails" -eq 0 ] && [ $((tick % PROBE_EVERY)) -ne 0 ] && resolver_pid_ok; then
            continue
        fi
        if probe_resolver; then
            fails=0
            continue
        fi

        # One missed probe under load is not a death.
        fails=$((fails + 1))
        if [ "$fails" -lt "$FAILS_BEFORE_ACTION" ]; then
            warn "watch-dns: probe missed ($fails/$FAILS_BEFORE_ACTION) — not acting yet"
            continue
        fi
        warn "watch-dns: resolver not answering after $fails probes — attempting restart"
        if ! restart_with_retries; then
            err "watch-dns: resolver did not come back after $RESTART_TRIES tries — reverting the resolv.conf override"
            "$OYG_HERE/dns.sh" revert >/dev/null 2>&1 \
                || err "watch-dns: revert failed; investigate manually"
        fi
        fails=0
    done
}

main "$@"
