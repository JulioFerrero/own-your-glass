# shellcheck disable=SC2016 # stub bodies expand when they run

_network() {
    as_root
    load_module network
}

# `ip route show <ip>` answers "blackhole <ip>" for the IPs in $T_TMP/routes.
_routes() {
    printf '%s\n' "$@" >"$T_TMP/routes"
    stub ip 'case "$1 $2" in
    "route show")
        [ -n "$3" ] || { sed "s/^/blackhole /" "$T_TMP/routes"; exit 0; }
        grep -qx "$3" "$T_TMP/routes" && echo "blackhole $3" ;;
    "route add") echo "$4" >>"$T_TMP/routes" ;;
    "route del") grep -qx "$4" "$T_TMP/undeletable" 2>/dev/null && exit 2; grep -vx "$4" "$T_TMP/routes" >"$T_TMP/r"; mv "$T_TMP/r" "$T_TMP/routes" ;;
esac'
}

# Under Variant C with no connmand running, the check reads /proc//cmdline.
test_variant_c_check_is_quiet_when_connmand_is_gone() {
    _network
    oyg_mounted() { return 0; }
    mkdir -p "$OYG_ROOT"
    echo 127.0.0.1 >"$OYG_ROOT/dns.bind"
    out=$(_mod_network_variant_c_on 2>&1)
    assert_eq "$out" ""
}

test_layer2_status_is_partial_with_fewer_routes_than_public_resolvers() {
    _network
    _routes 8.8.8.8 8.8.4.4
    out=$(mod_network_layer2_status)
    assert_contains "$out" "PARTIAL"
    assert_contains "$out" "expect at least 7"
}

test_layer2_status_is_ok_with_every_public_resolver_blackholed() {
    _network
    # shellcheck disable=SC2086 # one IP per word
    _routes $PUBLIC_RESOLVERS
    assert_contains "$(mod_network_layer2_status)" "OK"
}

test_harden_does_not_claim_layers_that_are_opt_in() {
    _network
    for l in 1 2 3 4; do eval "mod_network_layer${l}_harden() { :; }"; done
    out=$(OYG_NETWORK_BLOCK=1 mod_network_harden 2>&1)
    assert_not_contains "$out" "all three layers"
    assert_contains "$out" "OYG_NETWORK_BLOCK=1 (enabling layers 1 and 2; 3 and 4 are opt-in)"
}

# Layer 3's restore also runs when layer 4 comes on: a route layer 2 added,
# recorded by layer 3 too, would go with it.
test_layer3_records_only_the_routes_it_added() {
    _network
    _routes 8.8.8.8
    _mod_network_domains() { printf 'dns.example\nlg.example\n'; }
    _mod_network_resolve() { case $1 in dns.example) echo 8.8.8.8 ;; lg.example) echo 93.184.216.34 ;; esac; }
    OYG_NETWORK_BLOCK=1 OYG_NETWORK_IPBLOCK=1 mod_network_layer3_harden >"$T_TMP/out" 2>&1
    assert_eq "$(state_get network.routes)" "93.184.216.34"
    mod_network_layer3_restore >/dev/null 2>&1
    assert_eq "$(cat "$T_TMP/routes")" "8.8.8.8" "layer 3's restore"
}

test_a_route_restore_could_not_remove_stays_recorded() {
    _network
    _routes 93.184.216.34 93.184.216.35
    echo 93.184.216.34 >"$T_TMP/undeletable"
    state_put network.routes "93.184.216.34 93.184.216.35"
    mod_network_layer3_restore >/dev/null 2>&1 && fail "restore passed with a route left in place"
    assert_eq "$(state_get network.routes)" "93.184.216.34"
}

test_layer2_restore_puts_resolv_conf_back_without_ip() {
    _network
    mkdir -p "$OYG_BACKUP"
    echo 'nameserver 192.168.1.1' >"$OYG_BACKUP/resolv.conf.orig"
    echo 'nameserver 192.168.1.254' >"$T_TMP/resolv.conf"
    state_put network.resolv_backup "$OYG_BACKUP/resolv.conf.orig"
    state_put network.resolv_target "$T_TMP/resolv.conf"
    mod_network_layer2_restore >/dev/null 2>&1
    assert_eq "$(cat "$T_TMP/resolv.conf")" "nameserver 192.168.1.1"
    assert_eq "$(state_get network.resolv_backup)" ""
}
