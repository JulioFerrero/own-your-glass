#!/bin/sh
# Undoes Variant C. It is the way back when go-c.sh fails, run unattended by
# go-c.sh's timer: it needs no network and sources nothing.
# ROLLBACK_NO_SINK=1 leaves the sink down: dns.sh stop tears it down next.
OYG_ROOT=${OYG_ROOT:-/var/lib/own-your-glass}
OYG_HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DNS_SH=$OYG_HERE/dns.sh
[ -r "$DNS_SH" ] || DNS_SH=$OYG_ROOT/scripts/dns.sh
LOG=$OYG_ROOT/go-c.log
LAUNCHER=/etc/systemd/system/scripts/connman.sh

# Also on stdout: the app's console shows it when Undo runs this.
say() { printf '[%s] [rollback] %s\n' "$(date '+%H:%M:%S')" "$*" | tee -a "$LOG"; }

# As the TV's apps resolve: glibc, through /etc/resolv.conf.
online() {
    ip route show default 2>/dev/null | grep -q '^default' || return 1
    if type getent >/dev/null 2>&1; then
        getent hosts github.com >/dev/null 2>&1
    else
        nslookup github.com >/dev/null 2>&1
    fi
}

# dns.pid outlives a reboot, and then can name any process.
sink_pid() {
    _sp=$(cat "$OYG_ROOT/dns.pid" 2>/dev/null)
    tr '\0' ' ' 2>/dev/null <"/proc/${_sp:-0}/cmdline" | grep -q dnssink && printf '%s\n' "$_sp"
}

# go-c.done cancels only go-c.sh's own timer, which checks it before calling
# this. Any other caller means it: Variant C stays off until go-c.sh runs again.
rm -f "$OYG_ROOT/go-c.done"
say "starting"

# The sink lets go of 127.0.0.1:53 first: finding the port taken, the stock
# connmand's proxy falls back to ::1, which does not answer on this TV, and
# every lookup fails until a reboot.
SP=$(sink_pid) && kill "$SP" 2>/dev/null
pkill -f 'dnssink\.' 2>/dev/null
n=0
while [ $n -lt 10 ] && grep -q ' 0100007F:0035 ' /proc/net/udp 2>/dev/null; do
    sleep 1; n=$((n + 1))
done
[ $n -ge 10 ] && SP=$(sink_pid) && kill -9 "$SP" 2>/dev/null

if awk -v t="$LAUNCHER" '$5 == t { f = 1 } END { exit !f }' /proc/self/mountinfo; then
    umount "$LAUNCHER" && say "stock launcher restored"
fi
rm -f "$OYG_ROOT/connman.sh.patched.mounted"
echo 127.0.0.2 >"$OYG_ROOT/dns.bind"
systemctl daemon-reload 2>/dev/null
say "restarting connmand (stock; Wi-Fi drops for 7-30 s)"
T0=$(date +%s)
systemctl restart connman 2>/dev/null
say "connmand restarted (stock)"

if [ "${ROLLBACK_NO_SINK:-0}" = "1" ]; then
    say "sink left down (ROLLBACK_NO_SINK)"
else
    UP=$(awk -F= '$1 == "dns.upstream" { sub(/^[^=]*=/, ""); print; exit }' "$OYG_ROOT/state" 2>/dev/null)
    env ${UP:+OYG_DNS_UPSTREAM=$UP} OYG_DNS_BIND=127.0.0.2 sh "$DNS_SH" start >>"$LOG" 2>&1
    say "sink back on 127.0.0.2"
fi

n=0
while [ $n -lt 90 ] && ! online; do
    sleep 1; n=$((n + 1))
done
if online; then
    say "internet back online $(( $(date +%s) - T0 ))s after the ConnMan restart"
else
    say "WARN: internet still offline $(( $(date +%s) - T0 ))s after the ConnMan restart"
fi
