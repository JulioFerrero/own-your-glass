#!/bin/sh
# Variant C (F44): connmand restarted with -r (no DNS proxy), so the sink can
# own 127.0.0.1:53. Everything it must put back is read from the TV first.
#   sh go-c.sh --check            what it found and what it would do
#   nohup sh go-c.sh </dev/null &
OYG_HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$OYG_HERE/../lib/common.sh"

LOG=$OYG_ROOT/go-c.log
LAUNCHER=/etc/systemd/system/scripts/connman.sh
PATCHED=$OYG_ROOT/connman.sh.patched
ROLLBACK=$OYG_HERE/rollback-c.sh
ROLLBACK_SECS=660
CHECK=0
[ "${1:-}" = "--check" ] && CHECK=1

# Also on stdout: the app's console shows each step when Apply runs this.
logit() {
    if [ "$CHECK" = "1" ]; then
        printf '%s\n' "$*"
    else
        printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*" | tee -a "$LOG"
    fi
}
die() { logit "ABORT: $*"; exit 1; }
roll_back() { logit "$*"; sh "$ROLLBACK"; exit 1; }

# As the TV's apps resolve: glibc, through /etc/resolv.conf.
online() {
    ip route show default 2>/dev/null | grep -q '^default' || return 1
    if have getent; then
        getent hosts github.com >/dev/null 2>&1
    else
        nslookup github.com >/dev/null 2>&1
    fi
}

wait_online() {
    n=0
    while [ $n -lt 90 ]; do
        if online; then
            logit "internet back online $(( $(date +%s) - $1 ))s after the ConnMan restart"
            return 0
        fi
        sleep 1; n=$((n + 1))
    done
    logit "WARN: internet still offline $(( $(date +%s) - $1 ))s after the ConnMan restart"
    return 1
}

v4_of() {
    ip -4 addr show "$1" 2>/dev/null | awk '/inet / { print $2; exit }'
}

answer() {
    nslookup "$@" 2>/dev/null | awk '/^Address/ && !/127.0.0.1/{print $2}' | tail -n 1
}

# 0100007F:0035 is 127.0.0.1:53 in /proc/net/udp; field 10 is the socket inode.
connmand_on_53() {
    for i in $(awk '$2 == "0100007F:0035" { print $10 }' /proc/net/udp); do
        ls -l "/proc/$1/fd" 2>/dev/null | grep -q "socket:\[$i\]" && return 0
    done
    return 1
}

# Under upstart (webOS 4) restarting connmand this way stops the network with
# no way back; the sink works without Variant C. Checked before anything is
# touched, the previous run's log included.
if ! have systemctl; then
    echo "Variant C needs systemd (webOS 10); this TV has none — DNS blocking still works without it"
    exit 1
fi

# The previous run's log, or the rollback's from Undo, stays as go-c.log.prev.
if [ "$CHECK" != "1" ]; then
    [ -f "$LOG" ] && mv -f "$LOG" "$LOG.prev"
    : >"$LOG"
    rm -f "$OYG_ROOT/go-c.done"
fi
logit "=== Variant C $([ "$CHECK" = "1" ] && echo check || echo starting) ==="

IFACE=$(oyg_default_route dev)
GW=$(oyg_default_route via)
[ -n "$IFACE" ] && [ -n "$GW" ] || die "no default route — the TV is not online"
ADDR=$(v4_of "$IFACE")
[ -n "$ADDR" ] || die "$IFACE has no IPv4 address"
SVC=$(connmanctl services 2>/dev/null | awk '/^\*/ { print $NF; exit }')
[ -n "$SVC" ] || die "connmanctl shows no connected service"
UP=$(state_get dns.upstream)
[ -n "$UP" ] || die "no dns.upstream in $OYG_STATE — start the DNS sink first (oyg harden with OYG_DNS_RESOLVER=1)"
BLOCKED=$(awk '$1 == "0.0.0.0" && $2 != "0.0.0.0" && $2 ~ /\./ { print $2; exit }' "$OYG_ROOT/hosts" 2>/dev/null)
[ -n "$BLOCKED" ] || die "no blocked name in $OYG_ROOT/hosts to verify with"
[ -r "$ROLLBACK" ] || die "$ROLLBACK missing"
[ -f "$LAUNCHER" ] || die "$LAUNCHER missing — this firmware starts connmand another way"
logit "network: $IFACE $ADDR via $GW, service $SVC, sink upstream $UP"

# The stock launcher with -r on its connmand exec line. While the patch is
# mounted the stock file is hidden, so the copy is kept.
if oyg_mounted "$LAUNCHER"; then
    [ -r "$PATCHED" ] || die "$LAUNCHER is bind-mounted but $PATCHED is missing"
    logit "launcher: already patched and mounted"
else
    n=$(grep -c '^[[:space:]]*exec[[:space:]].*/connmand[[:space:]]' "$LAUNCHER")
    [ "$n" = "1" ] || die "expected one 'exec .../connmand' line in $LAUNCHER, found $n"
    tmp=$OYG_ROOT/connman.sh.patched.new
    awk '/^[[:space:]]*exec[[:space:]].*\/connmand[[:space:]]/ && !/[[:space:]](-r|--nodnsproxy)([[:space:]]|$)/ {
             sub(/\/connmand[[:space:]]/, "/connmand -r ")
         } { print }' "$LAUNCHER" >"$tmp" || die "cannot write $tmp"
    changed=$(diff -U0 "$LAUNCHER" "$tmp" | grep -v '^+++ ' | grep -c '^+')
    [ "$changed" -le 1 ] || { rm -f "$tmp"; die "patch changed $changed lines, expected 1"; }
    chmod 0755 "$tmp"
    if [ "$CHECK" = "1" ]; then
        logit "launcher: would use: $(grep '^[[:space:]]*exec[[:space:]].*/connmand' "$tmp" | sed 's/^[[:space:]]*//')"
        rm -f "$tmp"
    else
        mv "$tmp" "$PATCHED" || die "cannot write $PATCHED"
        logit "launcher: patched copy at $PATCHED"
    fi
fi
logit "verify names: blocked $BLOCKED, allowed github.com"

if [ "$CHECK" = "1" ]; then
    logit "would: arm a ${ROLLBACK_SECS}s rollback, mount the patched launcher, restart connman,"
    logit "       wait for the new connmand to leave 127.0.0.1:53, move the sink there, and verify"
    exit 0
fi
logit "connmand pid before: $(pidof connmand)"

# A later run's kill cannot reliably reach this detached subshell: go-c.done
# is what cancels it.
( sleep $ROLLBACK_SECS; [ -f "$OYG_ROOT/go-c.done" ] || sh "$ROLLBACK" ) >/dev/null 2>&1 &
echo $! >"$OYG_ROOT/go-c-rollback.pid"
logit "rollback armed: fires in ${ROLLBACK_SECS}s unless cancelled"

( sleep 90
  if [ -z "$(v4_of "$IFACE")" ]; then
      connmanctl connect "$SVC" >>"$LOG" 2>&1
      printf '[%s] [guardian] reconnect issued\n' "$(date '+%H:%M:%S')" >>"$LOG"
  fi
  sleep 70
  if [ -z "$(v4_of "$IFACE")" ]; then
      ip addr add "$ADDR" dev "$IFACE" 2>/dev/null
      ip route add default via "$GW" dev "$IFACE" 2>/dev/null
      printf '[%s] [guardian] %s put back on %s\n' "$(date '+%H:%M:%S')" "$ADDR" "$IFACE" >>"$LOG"
  fi ) &
logit "guardian armed (90s reconnect, 160s $ADDR by hand)"

if ! oyg_mounted "$LAUNCHER"; then
    mount --bind "$PATCHED" "$LAUNCHER" || roll_back "FAILED to mount launcher — rolling back"
    logit "launcher bind-mounted (exec line now has -r)"
fi
touch "$OYG_ROOT/connman.sh.patched.mounted"

systemctl daemon-reload
logit "restarting connmand... (Wi-Fi drops for 7-30 s)"
T0=$(date +%s)
systemctl restart connman
logit "systemctl restart connman returned rc=$?"

# On a re-run the sink already holds the port: the question is whether
# connmand holds it, not whether it is free.
n=0
while [ $n -lt 90 ]; do
    p=$(pidof connmand)
    if [ -n "$p" ] && tr '\0' ' ' <"/proc/$p/cmdline" 2>/dev/null | grep -qE ' (-r|--nodnsproxy) ' \
        && ! connmand_on_53 "$p"; then
        logit "connmand (pid $p) runs with -r and does not hold 127.0.0.1:53 after ${n}s — proxy is OFF"
        break
    fi
    sleep 1; n=$((n + 1))
done
[ $n -lt 90 ] || roll_back "connmand still holds 127.0.0.1:53 (or is not running with -r) after 90s; rolling back"

n=0
while [ $n -lt 150 ]; do
    if [ -n "$(v4_of "$IFACE")" ]; then
        logit "$IFACE has an address after ${n}s"
        break
    fi
    sleep 1; n=$((n + 1))
done
[ $n -ge 150 ] && logit "WARN: $IFACE still down after 150s - dns start may fail upstream check"

# dns.bind is what every later dns.sh, the watchdog and the boot hook read.
logit "moving sink to 127.0.0.1:53"
echo 127.0.0.1 >"$OYG_ROOT/dns.bind"
pkill -f watch-dns.sh 2>/dev/null
pkill -f 'dnssink\.' 2>/dev/null; sleep 1
OYG_DNS_UPSTREAM=$UP OYG_DNS_BIND=127.0.0.1 sh "$OYG_HERE/dns.sh" start >>"$LOG" 2>&1
logit "dns.sh start rc=$?"

sleep 3
got_blocked=$(answer "$BLOCKED" 127.0.0.1)
got_allowed=$(answer github.com 127.0.0.1)
got_default=$(answer "$BLOCKED")
got_addr=$(v4_of "$IFACE")
logit "verify: via 127.0.0.1 blocked-name=$got_blocked allowed-name=$got_allowed | default-path=$got_default | $IFACE=$got_addr | connmand pid now $(pidof connmand)"
case $got_blocked in
    :: | 0.0.0.0) ;;
    *) roll_back "VERIFY FAILED: blocked name not blocked via 127.0.0.1" ;;
esac
case $got_allowed in
    "" | :: | 0.0.0.0) roll_back "VERIFY FAILED: allowed name did not resolve" ;;
esac
[ -n "$got_addr" ] || roll_back "VERIFY FAILED: $IFACE has no address"

tp=$(cat "$OYG_ROOT/go-c-rollback.pid" 2>/dev/null)
[ -n "$tp" ] && kill "$tp" 2>/dev/null && rm -f "$OYG_ROOT/go-c-rollback.pid"
touch "$OYG_ROOT/go-c.done"
logit "=== SUCCESS: rollback cancelled. ConnMan proxy is OFF; sink owns 127.0.0.1:53 ==="
wait_online "$T0"
