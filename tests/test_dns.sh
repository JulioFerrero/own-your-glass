# BusyBox 1.24.1's nslookup (webOS 4) takes only `nslookup [HOST] [SERVER]`:
# any -option prints usage and fails. It numbers its answers ("Address 1:")
# where newer builds print "Address:". Both print the server's own address
# first; 9.9.9.9 stands in for it so a leak shows up.

# shellcheck disable=SC2016,SC2034 # stub bodies expand when they run; dns.sh reads the variables

_nslookup_answers='
case $host in
    es.nextlgsdp.com|probe.own-your-glass.invalid) addrs="0.0.0.0 ::" ;;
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
    assert_contains "$(calls)" "node $RESOLVER --probe 127.0.0.2 53 probe.own-your-glass.invalid"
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

# Without STRICT, or while the LG store is open, es.nextlgsdp.com resolves.
test_default_path_check_needs_only_the_sinks_own_name_blocked() {
    _load_dns
    # shellcheck disable=SC2016 # expanded by the stub
    stub nslookup 'case $1 in probe.own-your-glass.invalid) a="0.0.0.0 ::" ;; *) a=93.184.216.34 ;; esac
printf "Server:\t\t9.9.9.9\nAddress:\t9.9.9.9#53\n\nName:\t%s\n" "$1"
for x in $a; do echo "Address: $x"; done'
    _verify_default_path || fail "the check failed with the sink answering its own name"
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

# $@: the sink's argv after node and the script.
_sink_with() {
    mkdir -p "$OYG_ROOT"
    sink=$(t_sleeper)
    _cmdline "$sink" node "$RESOLVER" "$@"
    echo "$sink" >"$STATE_PID"
}

# A sink that reads the window, in the lookup path, with STRICT's store rules.
_store_ready() {
    sink_node
    : >"$T_TMP/sink_up"
    _resolver_rev() { echo 0123456789ab; }
    _sink_with --bind 127.0.0.2 --open "$OYG_ROOT/dns-open" --rev 0123456789ab "$@"
    state_put dns.applied 1
    printf '0.0.0.0 nextlgsdp.com\n::1 nextlgsdp.com\n0.0.0.0 lgwebostv.com\n' >"$HOSTS_FILE"
}

_open_until() {
    awk 'NR == 1 { print $1 }' "$OYG_ROOT/dns-open"
}

# Country hosts (de., ca.nextlgsdp.com) stay out: /etc/hosts lists them, and
# libc reads it before it asks the sink.
test_store_open_holds_the_store_hosts_open_for_15_minutes() {
    _load_dns
    _store_ready
    printf '0.0.0.0 nextlgsdp.com\n0.0.0.0 de.nextlgsdp.com\n0.0.0.0 lgwebostv.com\n' >"$HOSTS_FILE"
    now=$(date +%s)
    cmd_store_open >"$T_TMP/out" 2>&1 || fail "store-open failed: $(cat "$T_TMP/out")"
    assert_eq "$(awk '{ print $2 }' "$OYG_ROOT/dns-open" | sort | tr '\n' ' ')" \
        "eic-gfts.tv.wiselg.com lgwebostv.com nextlgsdp.com ngfts.tv.wiselg.com security.lgtvsdp.com "
    assert_eq "$(awk '{ print $1 }' "$OYG_ROOT/dns-open" | sort -u | wc -l | tr -d ' ')" "1" "one closing time"
    left=$(($(_open_until) - now - 900))
    [ "$left" -ge 0 ] && [ "$left" -le 2 ] || fail "open until $(_open_until), now $now"
    assert_eq "$(ls "$OYG_ROOT" | grep -c '^dns-open.')" "0" "a temp file was left behind"
    assert_contains "$(cat "$T_TMP/out")" "LG store open for 15 minutes"
}

test_store_open_takes_the_minutes_asked() {
    _load_dns
    _store_ready
    now=$(date +%s)
    cmd_store_open 5 >"$T_TMP/out" 2>&1 || fail "store-open 5 failed: $(cat "$T_TMP/out")"
    left=$(($(_open_until) - now - 300))
    [ "$left" -ge 0 ] && [ "$left" -le 2 ] || fail "open until $(_open_until), now $now"
    cmd_store_open 08 >"$T_TMP/out" 2>&1 || fail "store-open 08 failed: $(cat "$T_TMP/out")"
    left=$(($(_open_until) - now - 480))
    [ "$left" -ge 0 ] && [ "$left" -le 2 ] || fail "08: open until $(_open_until), now $now"
}

test_store_open_refuses_minutes_outside_1_to_60() {
    _load_dns
    _store_ready
    for m in 0 61 5m -3 1.5 100 99999999999999999999; do
        cmd_store_open "$m" >"$T_TMP/out" 2>&1
        assert_eq "$?" "64" "store-open $m"
        assert_contains "$(cat "$T_TMP/out")" "1 to 60"
    done
    [ ! -e "$OYG_ROOT/dns-open" ] || fail "a refused store-open opened the store"
}

test_store_open_with_dns_blocking_off_opens_nothing() {
    _load_dns
    mkdir -p "$OYG_ROOT"
    cmd_store_open >"$T_TMP/out" 2>&1 || fail "store-open failed: $(cat "$T_TMP/out")"
    assert_contains "$(cat "$T_TMP/out")" "DNS blocking is off"
    [ ! -e "$OYG_ROOT/dns-open" ] || fail "store-open wrote a window with no sink"
}

test_store_open_replaces_a_sink_too_old_for_the_window() {
    _load_dns
    _store_ready
    _cmdline "$sink" node "$RESOLVER" --bind 127.0.0.2 --hosts "$OYG_ROOT/hosts"
    old=$sink
    _start_resolver() { echo started >>"$T_TMP/started"; }
    cmd_store_open >"$T_TMP/out" 2>&1 || fail "store-open failed: $(cat "$T_TMP/out")"
    ! t_alive "$old" || fail "the old sink still runs"
    assert_eq "$(cat "$T_TMP/started")" "started"
    [ -s "$OYG_ROOT/dns-open" ] || fail "no window after the new sink started"
}

# The old sink is gone by then: the override alone would leave no DNS at all.
test_store_open_hands_dns_back_when_the_new_sink_does_not_start() {
    _load_dns
    _store_ready
    _cmdline "$sink" node "$RESOLVER" --bind 127.0.0.2
    _start_resolver() { return 1; }
    cmd_revert() { echo reverted >>"$T_TMP/reverted"; }
    cmd_store_open >"$T_TMP/out" 2>&1 && fail "store-open passed with no sink"
    assert_eq "$(cat "$T_TMP/reverted" 2>/dev/null)" "reverted"
    assert_contains "$(cat "$T_TMP/out")" "DNS blocking is off"
    [ ! -e "$OYG_ROOT/dns-open" ] || fail "store-open wrote a window with no sink"
}

test_start_hands_dns_back_when_the_new_sink_does_not_start() {
    _load_dns
    sink_node
    : >"$T_TMP/sink_up"
    _sink_with --bind 127.0.0.2
    _start_resolver() { return 1; }
    cmd_revert() { echo reverted >>"$T_TMP/reverted"; }
    cmd_apply() { echo applied >>"$T_TMP/reverted"; }
    cmd_start >"$T_TMP/out" 2>&1 && fail "start passed with no sink"
    assert_eq "$(cat "$T_TMP/reverted" 2>/dev/null)" "reverted"
}

# A pid file outlives a reboot and can name any process.
test_start_keeps_a_sink_it_cannot_tell_from_its_pid_file() {
    _load_dns
    sink_node
    : >"$T_TMP/sink_up"
    _sink_with
    _cmdline "$sink" /usr/sbin/connmand -n
    _start_resolver() { echo started >>"$T_TMP/started"; }
    cmd_apply() { :; }
    cmd_start >"$T_TMP/out" 2>&1 || fail "start failed: $(cat "$T_TMP/out")"
    [ ! -e "$T_TMP/started" ] || fail "start replaced a sink it could not see"
    t_alive "$sink" || fail "start killed pid $sink"
    [ -e "$STATE_PID" ] || fail "start dropped the pid file"
}

# Under Variant C a revert leaves the sink on 127.0.0.1:53, where LG's daemons
# still ask.
test_store_open_follows_a_running_sink_even_with_the_override_off() {
    _load_dns
    _store_ready
    state_put dns.applied 0
    cmd_store_open >"$T_TMP/out" 2>&1 || fail "store-open failed: $(cat "$T_TMP/out")"
    [ -s "$OYG_ROOT/dns-open" ] || fail "no window although a sink still runs"
}

test_store_open_keeps_an_old_sink_it_cannot_replace() {
    for case in no-node no-script; do
        _load_dns
        _store_ready
        _cmdline "$sink" node "$RESOLVER" --bind 127.0.0.2
        if [ "$case" = no-node ]; then
            have() { [ "$1" != node ]; }
        else
            RESOLVER=$T_TMP/missing/dnssink.js
        fi
        _start_resolver() { echo started >>"$T_TMP/started"; }
        cmd_store_open >"$T_TMP/out" 2>&1 && fail "$case: store-open passed"
        t_alive "$sink" || fail "$case: store-open stopped a sink it could not replace"
        [ ! -e "$T_TMP/started" ] || fail "$case: store-open started a sink"
        unset -f have 2>/dev/null
        kill "$sink" 2>/dev/null
    done
}

# SAFE blocks lgtvsdp.com: without the licence host no app installs (#9).
test_store_open_works_with_the_safe_list_alone() {
    _load_dns
    _store_ready
    printf '0.0.0.0 lgtvsdp.com\n::1 lgtvsdp.com\n0.0.0.0 doubleclick.net\n' >"$HOSTS_FILE"
    cmd_store_open >"$T_TMP/out" 2>&1 || fail "store-open failed: $(cat "$T_TMP/out")"
    assert_contains "$(cat "$OYG_ROOT/dns-open" 2>/dev/null)" " security.lgtvsdp.com"
}

test_store_open_without_the_strict_list_opens_nothing() {
    _load_dns
    _store_ready
    printf '0.0.0.0 doubleclick.net\n0.0.0.0 ibs.nextlgsdp.com\n' >"$HOSTS_FILE"
    cmd_store_open >"$T_TMP/out" 2>&1 || fail "store-open failed: $(cat "$T_TMP/out")"
    assert_contains "$(cat "$T_TMP/out")" "not blocked"
    [ ! -e "$OYG_ROOT/dns-open" ] || fail "store-open wrote a window for a store that is not blocked"
}

test_store_close_blocks_the_store_again() {
    _load_dns
    _store_ready
    cmd_store_open >/dev/null 2>&1
    cmd_store_close >"$T_TMP/out" 2>&1 || fail "store-close failed: $(cat "$T_TMP/out")"
    [ ! -e "$OYG_ROOT/dns-open" ] || fail "the window is still there"
    assert_contains "$(cat "$T_TMP/out")" "LG store blocked again"
}

test_stop_closes_the_store_window() {
    _load_dns
    _sink_with --open "$OYG_ROOT/dns-open"
    echo "$(($(date +%s) + 600)) nextlgsdp.com" >"$OYG_ROOT/dns-open"
    cmd_stop >"$T_TMP/out" 2>&1
    [ ! -e "$OYG_ROOT/dns-open" ] || fail "dns.sh stop left the store open"
}

# A boot, the watchdog or Turn on: the boot hook skips failclosed when the
# network module was never applied.
test_a_new_sink_starts_with_the_store_shut() {
    _load_dns
    mkdir -p "$OYG_ROOT"
    echo "$(($(date +%s) + 600)) nextlgsdp.com" >"$OYG_ROOT/dns-open"
    OYG_DNS_UPSTREAM=192.0.2.53
    # shellcheck disable=SC2016 # expanded by the stub
    stub node '[ "$2" = "--probe" ] && exit 0; exec sleep 30'
    _start_resolver >"$T_TMP/out" 2>&1 || fail "the sink did not start: $(cat "$T_TMP/out")"
    kill "$(cat "$STATE_PID")" 2>/dev/null
    [ ! -e "$OYG_ROOT/dns-open" ] || fail "a new sink found the store open"
}

test_start_replaces_a_sink_too_old_for_the_window() {
    _load_dns
    sink_node
    : >"$T_TMP/sink_up"
    _sink_with --bind 127.0.0.2 --hosts "$OYG_ROOT/hosts"
    old=$sink
    _start_resolver() { echo started >>"$T_TMP/started"; }
    cmd_apply() { :; }
    cmd_start >"$T_TMP/out" 2>&1 || fail "start failed: $(cat "$T_TMP/out")"
    ! t_alive "$old" || fail "the old sink still runs"
    assert_eq "$(cat "$T_TMP/started")" "started"
}

test_start_keeps_a_sink_running_the_current_dnssink() {
    _load_dns
    sink_node
    : >"$T_TMP/sink_up"
    _resolver_rev() { echo 0123456789ab; }
    _sink_with --bind 127.0.0.2 --open "$OYG_ROOT/dns-open" --rev 0123456789ab
    _start_resolver() { echo started >>"$T_TMP/started"; }
    cmd_apply() { :; }
    cmd_start >"$T_TMP/out" 2>&1 || fail "start failed: $(cat "$T_TMP/out")"
    t_alive "$sink" || fail "start stopped a sink that was up to date"
    [ ! -e "$T_TMP/started" ] || fail "start started a second sink"
}

# A sink keeps the code it started with, so after an update Apply would leave
# the old one running until a reboot.
test_start_replaces_a_sink_running_an_older_dnssink() {
    _load_dns
    sink_node
    : >"$T_TMP/sink_up"
    _resolver_rev() { echo 0123456789ab; }
    _sink_with --bind 127.0.0.2 --open "$OYG_ROOT/dns-open" --rev ba9876543210
    old=$sink
    _start_resolver() { echo started >>"$T_TMP/started"; }
    cmd_apply() { :; }
    cmd_start >"$T_TMP/out" 2>&1 || fail "start failed: $(cat "$T_TMP/out")"
    ! t_alive "$old" || fail "the old sink still runs"
    assert_eq "$(cat "$T_TMP/started")" "started"
    assert_contains "$(cat "$T_TMP/out")" "older dnssink.js"
}

test_without_md5sum_a_sink_that_reads_the_window_stays() {
    _load_dns
    sink_node
    : >"$T_TMP/sink_up"
    _resolver_rev() { :; }
    _sink_with --bind 127.0.0.2 --open "$OYG_ROOT/dns-open"
    _start_resolver() { echo started >>"$T_TMP/started"; }
    cmd_apply() { :; }
    cmd_start >"$T_TMP/out" 2>&1 || fail "start failed: $(cat "$T_TMP/out")"
    t_alive "$sink" || fail "start stopped a sink it could not compare"
    [ ! -e "$T_TMP/started" ] || fail "start started a second sink"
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

# watch-wake runs start when the TV wakes, at its busiest: one missed probe
# under load is not a death (watch-dns.sh waits for two).
test_start_gives_a_sink_that_misses_one_probe_another_chance() {
    _load_dns
    _store_ready
    stub node 'if [ "$2" = "--probe" ]; then [ -f "$T_TMP/missed" ] && exit 0; : >"$T_TMP/missed"; exit 1; fi'
    _start_resolver() { echo started >>"$T_TMP/started"; }
    cmd_apply() { :; }
    cmd_start >"$T_TMP/out" 2>&1 || fail "start failed: $(cat "$T_TMP/out")"
    t_alive "$sink" || fail "start replaced a sink that missed one probe"
    [ ! -e "$T_TMP/started" ] || fail "start started a second sink"
}

test_store_open_gives_a_sink_that_misses_one_probe_another_chance() {
    _load_dns
    _store_ready
    stub node 'if [ "$2" = "--probe" ]; then [ -f "$T_TMP/missed" ] && exit 0; : >"$T_TMP/missed"; exit 1; fi'
    cmd_store_open >"$T_TMP/out" 2>&1 || fail "store-open failed: $(cat "$T_TMP/out")"
    [ -s "$OYG_ROOT/dns-open" ] || fail "no window after one missed probe"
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

# Close and Turn off must act even when a run hangs: they wait for the lock,
# then go ahead without it.
test_store_close_and_stop_wait_for_the_lock_then_go_ahead() {
    _load_dns
    DNS_LOCK=$T_TMP/dns.lock
    DNS_LOCK_WAIT=1
    cmd_store_close() { echo "store-close $([ -d "$DNS_LOCK" ] && cat "$DNS_LOCK/pid")" >>"$T_TMP/ran"; }
    cmd_stop() { echo "stop $([ -d "$DNS_LOCK" ] && cat "$DNS_LOCK/pid")" >>"$T_TMP/ran"; }
    mkdir "$DNS_LOCK"
    holder=$(t_sleeper)
    echo "$holder" >"$DNS_LOCK/pid"
    (main store-close) >"$T_TMP/out" 2>&1 || fail "store-close failed: $(cat "$T_TMP/out")"
    (main stop) >>"$T_TMP/out" 2>&1 || fail "stop failed: $(cat "$T_TMP/out")"
    assert_contains "$(cat "$T_TMP/out")" "going ahead"
    assert_eq "$(cat "$T_TMP/ran")" "store-close $holder
stop $holder"
    assert_eq "$(cat "$DNS_LOCK/pid" 2>/dev/null)" "$holder"
    kill "$holder"
    : &
    gone=$!
    wait "$gone"
    echo "$gone" >"$DNS_LOCK/pid"
    rm "$T_TMP/ran"
    (main store-close) >"$T_TMP/out" 2>&1 || fail "store-close failed: $(cat "$T_TMP/out")"
    (main stop) >>"$T_TMP/out" 2>&1 || fail "stop failed: $(cat "$T_TMP/out")"
    case $(cat "$T_TMP/ran") in
        "store-close $gone"* | *"
stop $gone") fail "ran under a lock its holder left: $(cat "$T_TMP/ran")" ;;
        "store-close "[0-9]*"
stop "[0-9]*) ;;
        *) fail "ran without the lock: $(cat "$T_TMP/ran")" ;;
    esac
    [ ! -e "$DNS_LOCK" ] || fail "the lock outlived the run"
}

# The app runs its own toolkit copy, the boot hook and watchers the installed
# one: each sink is judged by the file it runs, so neither copy undoes the other.
_sink_of_its_own_copy() {
    _load_dns
    command -v md5sum >/dev/null 2>&1 || skip "needs md5sum"
    sink_node
    : >"$T_TMP/sink_up"
    mkdir -p "$T_TMP/app/scripts"
    echo 'app copy' >"$T_TMP/app/scripts/dnssink.js"
    _sink_with --bind 127.0.0.2
    _cmdline "$sink" node "$T_TMP/app/scripts/dnssink.js" --bind 127.0.0.2 --open "$OYG_ROOT/dns-open" \
        --rev "$(md5sum <"$T_TMP/app/scripts/dnssink.js" | cut -c1-12)"
    _start_resolver() { echo started >>"$T_TMP/started"; }
    cmd_apply() { :; }
}

test_a_sink_whose_own_file_is_unchanged_stays() {
    _sink_of_its_own_copy
    cmd_start >"$T_TMP/out" 2>&1 || fail "start failed: $(cat "$T_TMP/out")"
    t_alive "$sink" || fail "start replaced a sink whose own file is unchanged"
    [ ! -e "$T_TMP/started" ] || fail "start started a second sink"
}

test_a_sink_whose_own_file_changed_is_replaced() {
    _sink_of_its_own_copy
    echo 'app copy, updated' >"$T_TMP/app/scripts/dnssink.js"
    cmd_start >"$T_TMP/out" 2>&1 || fail "start failed: $(cat "$T_TMP/out")"
    ! t_alive "$sink" || fail "the sink still runs its old code"
    assert_eq "$(cat "$T_TMP/started" 2>/dev/null)" "started"
}

# A sink that runs but does not answer still holds the port.
test_start_stops_a_sink_that_does_not_answer_before_starting_another() {
    _load_dns
    sink_node
    _sink_with --bind 127.0.0.2 --open "$OYG_ROOT/dns-open"
    old=$sink
    _start_resolver() {
        if t_alive "$old"; then echo "old still up" >>"$T_TMP/started"; else echo started >>"$T_TMP/started"; fi
    }
    cmd_apply() { :; }
    cmd_start >"$T_TMP/out" 2>&1
    assert_eq "$(cat "$T_TMP/started")" "started"
}

test_start_hands_dns_back_when_a_sink_that_does_not_answer_cannot_be_replaced() {
    _load_dns
    sink_node
    _sink_with --bind 127.0.0.2 --open "$OYG_ROOT/dns-open"
    _start_resolver() { return 1; }
    cmd_revert() { echo reverted >>"$T_TMP/reverted"; }
    cmd_apply() { echo applied >>"$T_TMP/reverted"; }
    cmd_start >"$T_TMP/out" 2>&1 && fail "start passed with no sink"
    assert_eq "$(cat "$T_TMP/reverted" 2>/dev/null)" "reverted"
}

# start and store-open stop and start the sink: two at once would kill each
# other's.
test_start_and_store_open_wait_for_another_dns_sh_run() {
    _load_dns
    DNS_LOCK=$T_TMP/dns.lock
    DNS_LOCK_WAIT=1
    cmd_start() { [ -d "$DNS_LOCK" ] && echo "start locked" >>"$T_TMP/ran"; }
    cmd_store_open() { [ -d "$DNS_LOCK" ] && echo "store-open $*" >>"$T_TMP/ran"; }
    mkdir "$DNS_LOCK"
    holder=$(t_sleeper)
    echo "$holder" >"$DNS_LOCK/pid"
    (main start) >"$T_TMP/out" 2>&1 && fail "start ran while another run held the lock"
    (main store-open 5) >>"$T_TMP/out" 2>&1 && fail "store-open ran while another run held the lock"
    assert_contains "$(cat "$T_TMP/out")" "another dns.sh run still holds"
    [ ! -e "$T_TMP/ran" ] || fail "ran under someone else's lock: $(cat "$T_TMP/ran")"
    kill "$holder"
    # In a container nothing reaps the killed sleeper, and kill -0 still finds
    # it: a reaped child of this shell is surely gone.
    : &
    gone=$!
    wait "$gone"
    echo "$gone" >"$DNS_LOCK/pid"
    (main start) >"$T_TMP/out" 2>&1 || fail "start did not take a lock its holder left: $(cat "$T_TMP/out")"
    (main store-open 5) >>"$T_TMP/out" 2>&1 || fail "store-open failed: $(cat "$T_TMP/out")"
    assert_eq "$(cat "$T_TMP/ran")" "start locked
store-open 5"
    [ ! -e "$DNS_LOCK" ] || fail "the lock outlived the run"
}

test_the_revision_is_the_start_of_the_files_md5() {
    _load_dns
    command -v md5sum >/dev/null 2>&1 || skip "needs md5sum"
    printf 'x\n' >"$T_TMP/sink.js"
    RESOLVER=$T_TMP/sink.js
    assert_eq "$(_resolver_rev)" "401b30e3b8b5"
}

test_the_sink_starts_with_the_revision_of_its_file() {
    _load_dns
    mkdir -p "$OYG_ROOT"
    OYG_DNS_UPSTREAM=192.0.2.53
    _resolver_rev() { echo 0123456789ab; }
    # shellcheck disable=SC2016 # expanded by the stub
    stub node '[ "$2" = "--probe" ] && exit 0; exec sleep 30'
    _start_resolver >"$T_TMP/out" 2>&1 || fail "the sink did not start: $(cat "$T_TMP/out")"
    kill "$(cat "$STATE_PID")" 2>/dev/null
    assert_contains "$(calls)" "--rev 0123456789ab"
}

test_the_sink_starts_with_the_store_window_file() {
    _load_dns
    mkdir -p "$OYG_ROOT"
    OYG_DNS_UPSTREAM=192.0.2.53
    # shellcheck disable=SC2016 # expanded by the stub
    stub node '[ "$2" = "--probe" ] && exit 0; exec sleep 30'
    _start_resolver >"$T_TMP/out" 2>&1 || fail "the sink did not start: $(cat "$T_TMP/out")"
    kill "$(cat "$STATE_PID")" 2>/dev/null
    assert_contains "$(calls)" "--open $OYG_ROOT/dns-open"
}

test_status_says_how_long_the_store_stays_open() {
    _load_dns
    mkdir -p "$OYG_ROOT"
    echo "$(($(date +%s) + 600)) nextlgsdp.com" >"$OYG_ROOT/dns-open"
    assert_contains "$(cmd_status 2>&1)" "LG store open for 10 more min"
    rm "$OYG_ROOT/dns-open"
    assert_not_contains "$(cmd_status 2>&1)" "LG store"
}

test_store_open_with_a_dead_sink_says_to_wait_for_the_watchdog() {
    _load_dns
    _store_ready
    kill "$sink"
    rm -f "$STATE_PID"
    cmd_store_open >"$T_TMP/out" 2>&1 && fail "store-open passed with a dead sink"
    assert_contains "$(cat "$T_TMP/out")" "the watchdog"
    assert_not_contains "$(cat "$T_TMP/out")" "DNS blocking is off"
}
