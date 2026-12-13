#!/bin/sh
# The way back when the TV is offline, run from the app over the local bus.
# It needs nothing but this file and the tools on the TV: no lib/common.sh.
# Never signal, reload or restart connmand here: see the post-mortem in dns.sh.

set -u

OYG_HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
WIFI_IF=${OYG_WIFI_IF:-wlan0}
STATIC_IP=${OYG_STATIC_IP:-}
STATIC_PREFIX=${OYG_STATIC_PREFIX:-24}
GW=$(ip route show default 2>/dev/null | awk '/^default/{for(i=1;i<=NF;i++) if($i=="via"){print $(i+1); exit}}')

say() { printf '%s\n' "$*"; }

say "== recover-network =="

if [ -f "$OYG_HERE/dns.sh" ]; then
    # dns.sh's exit status comes down the pipe after its output: an `if` on
    # the pipe would test the last command's.
    { sh "$OYG_HERE/dns.sh" stop 2>&1; echo "@@dns.sh exit $?"; } | while IFS= read -r line; do
        case $line in
            "@@dns.sh exit 0") say "OK   sinkhole stopped; /etc/resolv.conf override removed" ;;
            "@@dns.sh exit "*) say "WARN dns.sh stop reported a problem (continuing)" ;;
            *) say "   $line" ;;
        esac
    done
    # In case dns.sh stop left the override mounted. The sink file is the
    # bind's root (field 4); the mount point is field 5.
    for m in $(awk '$4 ~ /resolv\.conf\.sinkhole/ { print $5 }' /proc/self/mountinfo 2>/dev/null); do
        umount "$m" 2>/dev/null && say "OK   unmounted $m"
    done
else
    say "N/A  dns.sh not present — nothing to stop"
fi

if type connmanctl >/dev/null 2>&1; then
    svc=$(connmanctl services 2>/dev/null | awk '/^\*/{print $NF}' | head -n 1)
    settings="/var/lib/connman/$svc/settings"
    if [ -n "$svc" ]; then
        # Only a loopback override is ours to clear; an empty list hands the
        # service back to the DHCP-provided resolvers.
        if grep -q '^Nameservers=127\.' "$settings" 2>/dev/null; then
            if connmanctl config "$svc" --nameservers >/dev/null 2>&1; then
                say "OK   loopback ConnMan nameserver override cleared (DHCP resolvers)"
            else
                say "WARN could not clear the ConnMan nameserver override (continuing)"
            fi
        elif grep -q '^Nameservers=' "$settings" 2>/dev/null; then
            say "OK   ConnMan nameservers set by hand — left alone"
        else
            say "OK   no ConnMan nameserver override present"
        fi
        [ -n "$STATIC_IP" ] || STATIC_IP=$(sed -n 's/^IPv4\.DHCP\.LastAddress=//p' "$settings" 2>/dev/null | head -n 1)
    fi
fi

v4=$(ip -4 addr show "$WIFI_IF" 2>/dev/null | awk '/inet /{print $2}' | head -n 1)
if [ -n "$v4" ]; then
    say "OK   $WIFI_IF already has $v4 — no static fallback needed"
elif [ -n "$GW" ]; then
    say "OK   default route via $GW — no static fallback needed"
elif [ -z "$STATIC_IP" ]; then
    say "WARN $WIFI_IF has no IPv4 and no earlier DHCP address is known — set OYG_STATIC_IP for a fallback"
else
    say "WARN $WIFI_IF has no IPv4 — installing static fallback $STATIC_IP/$STATIC_PREFIX"
    if ip addr add "$STATIC_IP/$STATIC_PREFIX" dev "$WIFI_IF" 2>/dev/null; then
        say "OK   added $STATIC_IP/$STATIC_PREFIX to $WIFI_IF"
    else
        say "ERR  could not add the static address"
    fi
    say "WARN no gateway known — could not add a default route"
fi

say ""
say "== final state =="
say "   interfaces: $(ip -4 addr show "$WIFI_IF" 2>/dev/null | awk '/inet /{printf "%s ", $2}')"
resolv=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | tr '\n' ' ')
say "   resolv.conf: ${resolv:-<none>}"
if type nslookup >/dev/null 2>&1; then
    # oyg_dns_answers, inlined: answers follow "Name:", and BusyBox 1.24
    # prints "Address 1: ip name".
    ans=$(nslookup github.com 2>/dev/null | awk '/^Name:/ { n = 1; next }
        n && /^Address/ { sub(/^Address[ 0-9]*:[ \t]*/, ""); sub(/[ \t#].*/, ""); print }' | tail -n 1)
    say "   test lookup (github.com): ${ans:-FAILED}"
else
    say "   test lookup: skipped (no nslookup)"
fi
say ""
say "If the TV UI is still reachable, you can now re-run 'DNS sink ON'."
