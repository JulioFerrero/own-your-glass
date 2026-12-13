#!/bin/sh
# The TV has no tcpdump, libpcap or netfilter, but AF_PACKET works: sniff.py
# captures with Python's standard library.
set -eu

OYG_HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$OYG_HERE/../lib/common.sh"

IFACE=""
args=""
while [ $# -gt 0 ]; do
    case "$1" in
        -i)
            IFACE=${2:-}
            [ -n "$IFACE" ] || { err "-i requires an interface name"; exit 1; }
            args="$args -i $IFACE"
            shift 2 ;;
        -i=*)
            IFACE=${1#-i=}
            args="$args -i $IFACE"
            shift ;;
        --help|-h)
            exec python3 "$OYG_HERE/sniff.py" --help ;;
        *)
            args="$args $1"
            shift ;;
    esac
done

have python3 || { err "python3 not found in PATH"; exit 1; }

if [ -z "$IFACE" ]; then
    IFACE=$(oyg_default_route dev)
    if [ -z "$IFACE" ]; then
        err "could not auto-detect interface (no default route?)"
        err "  pass one explicitly with -i IFACE (e.g. -i wlan0)"
        exit 2
    fi
    log "auto-detected interface: $IFACE"
    args="-i $IFACE $args"
fi

# Present is enough, not up: the TV's wlan0 flickers, and sniff.py reports a
# failed bind itself.
if ! ip -o link show dev "$IFACE" >/dev/null 2>&1; then
    err "interface '$IFACE' does not exist"
    err "  available: $(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | oyg_join)"
    exit 2
fi

if [ "$(id -u 2>/dev/null || echo 0)" -ne 0 ]; then
    err "AF_PACKET capture requires root (uid=$(id -u))"
    err "  this TV's SSH user is 'root' by default — re-run as root"
    exit 3
fi

# shellcheck disable=SC2086
exec python3 "$OYG_HERE/sniff.py" $args
