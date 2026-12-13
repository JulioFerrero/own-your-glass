# BusyBox 1.24.1's nslookup (webOS 4) takes only `nslookup [HOST] [SERVER]`:
# any -option prints usage and fails. It numbers its answers ("Address 1:")
# where newer builds print "Address:". Both print the server's own address
# first; 9.9.9.9 stands in for it so a leak shows up.

# shellcheck disable=SC2016,SC2034 # stub bodies expand when they run; dns.sh reads the variables

_nslookup_answers='
case $host in
    es.nextlgsdp.com) addrs="0.0.0.0 ::" ;;
    www.youtube.com|pub.example) addrs="93.184.216.34 2606:2800::1" ;;
    priv.example) addrs="10.0.0.5" ;;
    *) echo "nslookup: can'"'"'t resolve '"'"'$host'"'"'" >&2; exit 1 ;;
esac'

nslookup_old() {
    stub nslookup '
for a in "$@"; do
    case $a in
        -*) echo "BusyBox v1.24.1 multi-call binary."; echo "Usage: nslookup [HOST] [SERVER]"; exit 1 ;;
    esac
done
host=$1
'"$_nslookup_answers"'
printf "Server:    9.9.9.9\nAddress 1: 9.9.9.9 dns.example\n\nName:      %s\n" "$host"
n=0
for a in $addrs; do n=$((n + 1)); echo "Address $n: $a"; done'
}

nslookup_new() {
    stub nslookup '
while [ $# -gt 0 ]; do
    case $1 in -*) shift ;; *) break ;; esac
done
host=$1
'"$_nslookup_answers"'
printf "Server:\t\t9.9.9.9\nAddress:\t9.9.9.9#53\n\nName:\t%s\n" "$host"
for a in $addrs; do echo "Address: $a"; done'
}

sink_node() {
    stub node '[ "$2" = "--probe" ] && [ -f "$T_TMP/sink_up" ]'
}

_load_dns() {
    as_root
    OYG_DNS_LIB=1
    # shellcheck source=scripts/dns.sh
    . "$OYG_SRC/scripts/dns.sh"
    # dns.sh looks for the sink next to $0, which is tests/run.sh here.
    RESOLVER=$OYG_SRC/scripts/dnssink.js
    DNS_BIND=127.0.0.2
}

_sink_running() {
    mkdir -p "$OYG_ROOT"
    t_sleeper >"$STATE_PID"
}

test_answers_skip_the_server_block_on_busybox_1_24() {
    nslookup_old
    load_lib
    got=$(nslookup pub.example | oyg_dns_answers)
    assert_eq "$got" "93.184.216.34
2606:2800::1"
}

test_answers_skip_the_server_block_on_newer_busybox() {
    nslookup_new
    load_lib
    got=$(nslookup -timeout=1 pub.example 9.9.9.9 | oyg_dns_answers)
    assert_eq "$got" "93.184.216.34
2606:2800::1"
}

test_answers_are_empty_when_the_name_does_not_resolve() {
    nslookup_old
    load_lib
    got=$(nslookup nope.example 2>/dev/null | oyg_dns_answers)
    assert_eq "$got" ""
}

test_layer3_resolves_a_public_name_on_busybox_1_24() {
    nslookup_old
    load_module network
    assert_eq "$(_mod_network_resolve pub.example)" "93.184.216.34"
    assert_not_contains "$(calls)" "nslookup -"
}

test_layer3_resolves_a_public_name_on_newer_busybox() {
    nslookup_new
    load_module network
    assert_eq "$(_mod_network_resolve pub.example)" "93.184.216.34"
}

test_layer3_drops_sinkhole_private_and_server_addresses() {
    load_module network
    for flavour in nslookup_old nslookup_new; do
        $flavour
        assert_eq "$(_mod_network_resolve es.nextlgsdp.com)" "" "blocked name, $flavour"
        assert_eq "$(_mod_network_resolve priv.example)" "" "private answer, $flavour"
        assert_eq "$(_mod_network_resolve nope.example)" "" "no answer, $flavour"
    done
}

test_the_sink_probe_asks_node_not_nslookup() {
    _load_dns
    nslookup_old
    sink_node
    : >"$T_TMP/sink_up"
    oyg_sink_probe "$RESOLVER" 127.0.0.2 53 || fail "probe failed with the sink up"
    assert_contains "$(calls)" "node $RESOLVER --probe 127.0.0.2 53 es.nextlgsdp.com"
    assert_not_contains "$(calls)" "nslookup"
    rm -f "$T_TMP/sink_up"
    ! oyg_sink_probe "$RESOLVER" 127.0.0.2 53 || fail "probe passed with the sink down"
}

test_the_start_up_wait_sees_the_sink_on_busybox_1_24() {
    _load_dns
    nslookup_old
    sink_node
    : >"$T_TMP/sink_up"
    _probe_resolver_direct || fail "start-up probe missed a sink that is up"
    assert_not_contains "$(calls)" "nslookup"
    rm -f "$T_TMP/sink_up"
    ! _probe_resolver_direct || fail "start-up probe passed with no sink"
}

test_resolver_alive_works_on_busybox_1_24() {
    _load_dns
    nslookup_old
    sink_node
    _sink_running
    : >"$T_TMP/sink_up"
    ok=0
    resolver_alive && ok=1
    rm -f "$T_TMP/sink_up"
    down=0
    resolver_alive || down=1
    assert_eq "$ok" 1 "sink up"
    assert_eq "$down" 1 "sink down"
}

test_resolver_alive_without_node_trusts_the_pid() {
    _load_dns
    _sink_running
    ok=0
    resolver_alive && ok=1
    assert_eq "$ok" 1
}

test_default_path_check_works_on_busybox_1_24() {
    _load_dns
    nslookup_old
    _verify_default_path || fail "blocked 0.0.0.0, allowed 93.184.216.34 should pass"
    assert_not_contains "$(calls)" "nslookup -"
}

test_default_path_check_works_on_newer_busybox() {
    _load_dns
    nslookup_new
    _verify_default_path || fail "blocked 0.0.0.0, allowed 93.184.216.34 should pass"
}

test_dns_test_command_queries_without_options() {
    _load_dns
    nslookup_old
    sink_node
    _sink_running
    : >"$T_TMP/sink_up"
    out=$(cmd_test pub.example 2>&1)
    assert_contains "$out" "93.184.216.34"
    assert_not_contains "$out" "Usage: nslookup"
}

test_rescue_script_reads_busybox_124_answers() {
    out=$(printf 'Server:    127.0.0.1\nAddress 1: 127.0.0.1 localhost\n\nName:      github.com\nAddress 1: 140.82.112.4 lb-140-82-112-4-iad.github.com\n' \
        | awk '/^Name:/ { n = 1; next }
        n && /^Address/ { sub(/^Address[ 0-9]*:[ \t]*/, ""); sub(/[ \t#].*/, ""); print }' | tail -n 1)
    assert_eq "$out" "140.82.112.4"
    grep -q 'sub(/^Address\[ 0-9\]\*:' "$OYG_SRC/scripts/recover-network.sh" || fail "recover-network.sh no longer uses this parser"
}

# A watchdog can exit between the pid check and the read of its cmdline.
test_watchdog_check_is_quiet_when_the_cmdline_is_gone() {
    _load_dns
    mkdir -p "$OYG_ROOT"
    t_sleeper >"$WATCHDOG_PID"
    WATCHDOG=$T_TMP/watch-dns.sh
    : >"$WATCHDOG"
    out=$(_spawn_watchdog 2>&1)
    assert_contains "$out" "watchdog spawned"
    assert_not_contains "$out" "cmdline"
}

test_discovery_takes_oyg_dns_upstream_first() {
    _load_dns
    stub ip 'echo "default via 192.168.1.1 dev wlan0"'
    OYG_DNS_UPSTREAM=192.0.2.53
    assert_eq "$(discover_upstream)" "192.0.2.53 OYG_DNS_UPSTREAM"
}

test_discovery_refuses_a_loopback_oyg_dns_upstream() {
    _load_dns
    stub ip 'echo "default via 192.168.1.1 dev wlan0"'
    OYG_DNS_UPSTREAM=127.0.0.2
    assert_eq "$(discover_upstream 2>/dev/null)" "192.168.1.1 gateway"
}

test_discovery_asks_luna_with_a_timeout() {
    _load_dns
    luna_says '{"returnValue":true,"wifi":{"dns1":"192.0.2.1"}}'
    assert_eq "$(discover_upstream)" "192.0.2.1 luna-send(dns1)"
    assert_contains "$(calls)" "luna-send -n 1 -w 10000"
}

# <pid> <argv...>: what /proc/<pid>/cmdline holds for it.
_cmdline() {
    mkdir -p "$OYG_PROC/$1"
    _c_pid=$1
    shift
    printf '%s\0' "$@" >"$OYG_PROC/$_c_pid/cmdline"
}

# The pid files live under /var and outlive a reboot: after one they can
# name any process.
test_stop_leaves_alone_a_process_that_took_over_a_recorded_pid() {
    _load_dns
    mkdir -p "$OYG_ROOT"
    other=$(t_sleeper)
    _cmdline "$other" /usr/sbin/connmand -n
    for f in "$STATE_PID" "$WATCHDOG_PID" "$TIMER_PID"; do echo "$other" >"$f"; done
    cmd_stop >"$T_TMP/out" 2>&1
    t_alive "$other" || fail "dns.sh stop killed pid $other: $(cat "$T_TMP/out")"
}

test_stop_ends_the_sink_the_watchdog_and_the_auto_revert_it_started() {
    _load_dns
    mkdir -p "$OYG_ROOT"
    sink=$(t_sleeper) && _cmdline "$sink" node "$RESOLVER" --bind 127.0.0.2 && echo "$sink" >"$STATE_PID"
    dog=$(t_sleeper) && _cmdline "$dog" sh "$WATCHDOG" && echo "$dog" >"$WATCHDOG_PID"
    timer=$(t_sleeper) && _cmdline "$timer" sh "$OYG_SRC/scripts/dns.sh" _autorevert 180 && echo "$timer" >"$TIMER_PID"
    cmd_stop >"$T_TMP/out" 2>&1
    sleep 1
    for p in "$sink" "$dog" "$timer"; do
        ! t_alive "$p" || fail "pid $p still running: $(cat "$T_TMP/out")"
    done
}

# rollback-c.sh waits for 127.0.0.1:53 to come free, then KILLs dns.pid.
test_variant_c_rollback_kills_no_process_that_took_over_the_sink_pid() {
    mkdir -p "$OYG_ROOT"
    other=$(t_sleeper)
    echo "$other" >"$OYG_ROOT/dns.pid"
    # shellcheck disable=SC2016 # expanded by the stub
    stub grep 'case $* in *0100007F:0035*/proc/net/udp*) exit 0 ;; esac; exec "$T_TMP/bin/grep" "$@"'
    stub sleep
    ROLLBACK_NO_SINK=1 sh "$OYG_SRC/scripts/rollback-c.sh" >"$T_TMP/out" 2>&1
    t_alive "$other" || fail "rollback-c.sh killed pid $other: $(cat "$T_TMP/out")"
}

# An installer that keeps the git mode leaves dns.sh without the exec bit.
test_the_watchdog_runs_a_dns_sh_without_the_exec_bit() {
    mkdir -p "$T_TMP/tk/scripts" "$T_TMP/tk/lib" "$OYG_ROOT"
    cp "$OYG_SRC/lib/common.sh" "$T_TMP/tk/lib/"
    cp "$OYG_SRC/scripts/watch-dns.sh" "$T_TMP/tk/scripts/"
    # shellcheck disable=SC2016 # expanded by the fake dns.sh
    printf '#!/bin/sh\necho "$1" >>"%s"\n' "$T_TMP/dns-ran" >"$T_TMP/tk/scripts/dns.sh"
    chmod 644 "$T_TMP/tk/scripts/dns.sh"
    echo dns.applied=1 >"$OYG_ROOT/state"
    OYG_WATCHDNS_INTERVAL=0 sh "$T_TMP/tk/scripts/watch-dns.sh" >/dev/null 2>&1 &
    w=$!
    n=0
    while [ ! -s "$T_TMP/dns-ran" ] && [ "$n" -lt 5 ]; do
        sleep 1
        n=$((n + 1))
    done
    kill "$w" 2>/dev/null
    wait "$w" 2>/dev/null
    assert_contains "$(cat "$T_TMP/dns-ran" 2>/dev/null)" "ensure"
}

# <dns.sh body>: recover-network.sh next to a dns.sh without the exec bit,
# as an installer that keeps the git mode leaves it.
_recover_with() {
    mkdir -p "$T_TMP/tk/scripts"
    cp "$OYG_SRC/scripts/recover-network.sh" "$T_TMP/tk/scripts/"
    printf '#!/bin/sh\n%s\n' "$1" >"$T_TMP/tk/scripts/dns.sh"
    chmod 644 "$T_TMP/tk/scripts/dns.sh"
    sh "$T_TMP/tk/scripts/recover-network.sh" 2>&1
}

test_rescue_script_runs_a_dns_sh_without_the_exec_bit() {
    out=$(_recover_with 'echo "dns stopped"')
    assert_contains "$out" "   dns stopped"
    assert_contains "$out" "OK   sinkhole stopped"
}

test_rescue_script_reports_a_failed_dns_stop() {
    out=$(_recover_with 'echo "umount failed"; exit 1')
    assert_contains "$out" "   umount failed"
    assert_contains "$out" "WARN dns.sh stop reported a problem"
    assert_not_contains "$out" "OK   sinkhole stopped"
}

# mountinfo: id parent dev root mountpoint ... The sink file is the root of
# the bind; the mount point is ConnMan's resolv.conf.
test_rescue_script_finds_the_sink_bind_by_its_source() {
    prog=$(sed -n "/resolv\\\\.conf\\\\.sinkhole/s/^[^']*'\\([^']*\\)'.*/\\1/p" "$OYG_SRC/scripts/recover-network.sh")
    [ -n "$prog" ] || fail "no mountinfo scan in recover-network.sh"
    got=$(printf '%s\n' \
        '24 18 179:13 / /var rw,relatime shared:9 - ext4 /dev/mmcblk0p13 rw' \
        '812 24 179:13 /lib/own-your-glass/resolv.conf.sinkhole /var/lib/misc/resolv.conf ro,relatime shared:9 - ext4 /dev/mmcblk0p13 rw' \
        | awk "$prog")
    assert_eq "$got" "/var/lib/misc/resolv.conf"
}

# The boot hook, the watchdog and DNS sink ON run dns.sh with no options set (#16).
test_the_upstream_fallback_outlives_a_start_without_it() {
    _load_dns
    RESOLV_SRC=$T_TMP/resolv.conf.sinkhole
    state_put network.dns_fallback 1
    _write_resolv_src 192.0.2.1
    assert_contains "$(cat "$RESOLV_SRC")" "nameserver 192.0.2.1"
}

_sink_with() {
    mkdir -p "$OYG_ROOT"
    sink=$(t_sleeper)
    _cmdline "$sink" node "$RESOLVER" "$@"
    echo "$sink" >"$STATE_PID"
}

# A fake rollback-c.sh that records how it was called; Variant C counts as
# mounted until it runs.
_variant_c_on() {
    mkdir -p "$OYG_ROOT"
    ROLLBACK_C=$T_TMP/rollback-c.sh
    printf '#!/bin/sh\necho "rollback NO_SINK=$ROLLBACK_NO_SINK" >>"%s/rolled"\n' "$T_TMP" >"$ROLLBACK_C"
    oyg_mounted() { [ "$1" = "$VARIANT_C_LAUNCHER" ] && [ ! -e "$T_TMP/rolled" ]; }
    : >"$OYG_ROOT/dns.bind"
}

# Under Variant C connmand runs with no DNS proxy, and LG's daemons ask
# 127.0.0.1:53 themselves: with the sink gone, a revert alone (the watchdog's
# last resort) left them with no DNS until a reboot.
test_a_revert_with_no_sink_left_also_undoes_variant_c() {
    _load_dns
    _variant_c_on
    cmd_revert >"$T_TMP/out" 2>&1
    assert_eq "$(cat "$T_TMP/rolled" 2>/dev/null)" "rollback NO_SINK=1"
    [ ! -e "$OYG_ROOT/dns.bind" ] || fail "dns.bind outlived Variant C"
}

test_a_revert_while_the_sink_runs_keeps_variant_c() {
    _load_dns
    _variant_c_on
    _sink_with --bind 127.0.0.1
    cmd_revert >"$T_TMP/out" 2>&1
    [ ! -e "$T_TMP/rolled" ] || fail "revert undid Variant C under a running sink"
    [ -e "$OYG_ROOT/dns.bind" ] || fail "revert dropped dns.bind under a running sink"
}

# stop reverts while the sink still holds 127.0.0.1:53, and undoes Variant C
# once it has let go.
test_stop_undoes_variant_c_once_the_sink_is_gone() {
    _load_dns
    _variant_c_on
    _sink_with --bind 127.0.0.1
    cmd_stop >"$T_TMP/out" 2>&1
    assert_eq "$(cat "$T_TMP/rolled" 2>/dev/null)" "rollback NO_SINK=1"
    ! t_alive "$sink" || fail "the sink still runs"
}
