#!/bin/sh

OYG_ROOT=${OYG_ROOT:-/var/lib/own-your-glass}
OYG_HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ -r "$OYG_HERE/../lib/common.sh" ]; then
    . "$OYG_HERE/../lib/common.sh"
elif [ -r "$OYG_ROOT/lib/common.sh" ]; then
    . "$OYG_ROOT/lib/common.sh"
fi

URI=luna://com.webos.service.tvpower/power/getPowerState
FIFO="$OYG_ROOT/watchers/watch-wake.fifo"
WAKE_LOG="$OYG_ROOT/wake.log"

# luna-send writes into a FIFO rather than a pipe so its pid is known and
# it dies with the watcher instead of holding the subscription open.
lpid=""
cleanup() {
    [ -n "$lpid" ] && kill "$lpid" 2>/dev/null
    rm -f "$FIFO"
}
trap 'cleanup; exit 0' TERM INT HUP
trap cleanup EXIT

start_dns() {
    sh "$OYG_HERE/dns.sh" start </dev/null >>"$WAKE_LOG" 2>&1
}

# Asks the upstream itself, never the default path: resolv.conf may still
# name the dead sink. BusyBox 1.24 (webOS 3 and 4) rejects nslookup
# options, hence the second call.
link_up() {
    ip route show default 2>/dev/null | grep -q '^default' || return 1
    [ -z "$1" ] || ! have nslookup \
        || nslookup -timeout=2 www.youtube.com "$1" >/dev/null 2>&1 \
        || nslookup www.youtube.com "$1" >/dev/null 2>&1
}

wake_dns() {
    up=$(state_get dns.upstream 2>/dev/null)
    t0=$(date +%s)
    link=0
    while [ $(($(date +%s) - t0)) -lt 60 ]; do
        link_up "$up" && { link=1; break; }
        oyg_nap 2
    done
    # No link but a live sink: the override stays. dns.sh start would fail
    # its lookup check and revert it, turning blocking off until the next
    # wake or boot.
    if [ "$link" = 0 ] && oyg_live_pid "$OYG_ROOT/dns.pid" >/dev/null; then
        warn "watch-wake: no upstream DNS after 60 s and the resolver is running — override left as it is" >>"$WAKE_LOG" 2>&1
        return 0
    fi
    start_dns && return 0
    # The link may come up late.
    warn "watch-wake: dns.sh start failed (try 1) — retrying in 45 s (see $OYG_ROOT/dns.log)" >>"$WAKE_LOG" 2>&1
    sleep 45
    start_dns
}

on_wake() {
    : >"$WAKE_LOG" 2>/dev/null
    if [ "$(state_get network.dns_resolver 2>/dev/null)" = "1" ] \
        || [ "$(state_get dns.applied 2>/dev/null)" = "1" ]; then
        wake_dns
    fi
    OYG_DEBLOAT_APPS_ONLY=1 "$OYG_ROOT/oyg" harden --only debloat \
        </dev/null >>"$WAKE_LOG" 2>&1
}

mkdir -p "$OYG_ROOT/watchers"
rm -f "$FIFO"
mkfifo "$FIFO" || exit 1

prev=""
while :; do
    luna-send -n 1000000 "$URI" '{"subscribe":true}' </dev/null >"$FIFO" 2>/dev/null &
    lpid=$!
    while IFS= read -r line; do
        # "processing" replies are steps inside a transition, not a settled state.
        case $line in *'"processing"'*) continue ;; esac
        state=$(printf '%s\n' "$line" | sed -n 's/.*"state": *"\([^"]*\)".*/\1/p')
        [ -n "$state" ] || continue
        if [ "$state" = Active ] && [ -n "$prev" ] && [ "$prev" != Active ]; then
            on_wake
        fi
        prev=$state
    done <"$FIFO"
    wait "$lpid" 2>/dev/null
    lpid=""
    # The stream dropped; the TV may have slept and woken while it was down.
    prev=unknown
    sleep 5
done
