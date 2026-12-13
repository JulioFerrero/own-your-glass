OYG_MOD_NETWORK=1

# /etc is read-only, so every change is a bind mount; this TV has no netfilter,
# so there is no iptables. Findings: docs/FINDINGS.md F14, F44, F48.

OYG_ETC=${OYG_ETC:-$OYG_ROOT/etc}
HOSTS_GEN="$OYG_ROOT/hosts"
HOSTS_GEN_INSPECT="$OYG_ROOT/hosts.generated"
HOSTS_TARGET=/etc/hosts
RESOLV_TARGET=/var/lib/misc/resolv.conf
DNS_BIND=$(oyg_dns_bind)
DNS_PORT=53

ROUTES_KEY=network.routes
RESOLV_ROUTES_KEY=network.resolv_routes
HOSTS_BIND_KEY=network.hosts_bind
RESOLV_BACKUP_KEY=network.resolv_backup
RESOLV_BACKUP_PATH_KEY=network.resolv_target

PUBLIC_RESOLVERS="8.8.8.8 8.8.4.4 1.1.1.1 1.0.0.1 9.9.9.9 208.67.222.222 208.67.220.220"
# Reached by IP, never through DNS (F48): the firmware update check and the
# RemoteOne remote-debug relay.
LG_HARDCODED_IPS="156.147.69.32 165.244.62.249 165.244.99.174"

# Each file starts SAFE; "# STRICT" and "# SAFE" lines switch the section.
_mod_network_domains() {
    for _d_file in "$OYG_ETC/blocklist-upstream-safe.txt" "$OYG_ETC/blocklist-oyg.txt"; do
        [ -r "$_d_file" ] || continue
        awk -v want="$1" '
            FNR == 1 { strict = 0 }
            { sub(/\r$/, ""); sub(/^[[:space:]]+/, "") }
            /^#/ {
                if (index($0, "# STRICT") == 1) strict = 1
                if (index($0, "# SAFE") == 1) strict = 0
                next
            }
            {
                d = $0
                sub(/[[:space:]].*$/, "", d)
                if (d == "") next
                if (want == "all" || (want == "safe" && !strict) || (want == "strict" && strict)) print d
            }' "$_d_file"
    done | sort -u
}

# Not getent: layer 1 answers every blocked name with 0.0.0.0 or ::1, and
# blackholing those only clutters the routing table.
_mod_network_resolve() {
    have nslookup || return 0
    nslookup "$1" 2>/dev/null | oyg_dns_answers | awk '
        /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ \
            && !/^(0\.|127\.|10\.|192\.168\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[01])\.)/ {
            print; exit
        }'
}

# Not `ip route get`: on this kernel it fails on a blackhole route
# ("RTNETLINK answers: Invalid argument").
_mod_network_blackholed() {
    ip route show "$1" 2>/dev/null | grep -q blackhole
}

_mod_network_blackhole() {
    if oyg_dry; then
        printf 'DRY-RUN: ip route add blackhole %s\n' "$2"
        return 0
    fi
    if ip route add blackhole "$2" 2>/dev/null; then
        ok "network: $1 — blackhole $2${3:+ ($3)}"
        return 0
    fi
    warn "network: $1 — failed to add blackhole for $2${3:+ ($3)}"
    return 1
}

_mod_network_unblackhole() {
    _n_left=""
    for _n_ip in $(state_get "$2"); do
        if ! _mod_network_blackholed "$_n_ip"; then
            ok "network: $1 — $_n_ip already not blackholed"
        elif oyg_dry; then
            printf 'DRY-RUN: ip route del blackhole %s\n' "$_n_ip"
        elif ip route del blackhole "$_n_ip" 2>/dev/null; then
            ok "network: $1 — removed blackhole $_n_ip"
        else
            warn "network: $1 — failed to del blackhole $_n_ip"
            _n_left="$_n_left $_n_ip"
        fi
    done
    if [ -n "$_n_left" ]; then
        state_put "$2" $_n_left
        return 1
    fi
    state_drop "$2"
}

# Added to what earlier runs recorded: after a STRICT run and then a plain
# one, restore must still remove the STRICT routes.
_mod_network_remember() {
    _m_key=$1
    shift
    state_put "$_m_key" "$(oyg_words $(state_get "$_m_key") "$@")"
}

# Older versions blackholed the sinkhole answers themselves without recording
# them, and the copies stack (seen: three of ::1).
_mod_network_strays() {
    for _s_ip in 0.0.0.0 ::1 ::; do
        case "$_s_ip" in *:*) _s_fam=-6 ;; *) _s_fam=-4 ;; esac
        _s_n=0
        while [ $_s_n -lt 10 ] && ip $_s_fam route show type blackhole 2>/dev/null \
            | awk -v r="$_s_ip" '$2 == r { f = 1 } END { exit !f }'; do
            if oyg_dry; then
                printf 'DRY-RUN: ip %s route del blackhole %s\n' "$_s_fam" "$_s_ip"
                break
            fi
            ip $_s_fam route del blackhole "$_s_ip" 2>/dev/null \
                || ip $_s_fam route del blackhole "$_s_ip" dev lo 2>/dev/null || break
            _s_n=$((_s_n + 1))
        done
        [ $_s_n -gt 0 ] && ok "network: layer3 — removed $_s_n stray blackhole route(s) for $_s_ip (added by an older version)"
    done
    return 0
}

# The last mountinfo line for a path is the mount in effect. webOSbrew binds
# its own hosts file when its "block updates" option is on: not ours to lift.
_mod_network_hosts_ours() {
    awk -v t="$HOSTS_TARGET" '$5 == t { r = $4 } END { exit (r ~ /own-your-glass\/hosts$/) ? 0 : 1 }' \
        /proc/self/mountinfo 2>/dev/null
}

_mod_network_resolv_saved() {
    bak=$(state_get "$RESOLV_BACKUP_KEY")
    target=$(state_get "$RESOLV_BACKUP_PATH_KEY")
    [ -n "$bak" ] && [ -n "$target" ] && [ -e "$bak" ]
}

_mod_network_dns_sh() {
    for _d_dir in "${OYG_HERE:-}" "${OYG_ROOT:-}"; do
        [ -n "$_d_dir" ] && [ -r "$_d_dir/scripts/dns.sh" ] || continue
        printf '%s' "$_d_dir/scripts/dns.sh"
        return 0
    done
    return 1
}

# 0100007F:0035 is 127.0.0.1:53 as /proc/net/udp writes it.
_mod_network_variant_c_on() {
    oyg_mounted /etc/systemd/system/scripts/connman.sh || return 1
    [ "$(oyg_dns_bind)" = "127.0.0.1" ] || return 1
    tr '\0' ' ' 2>/dev/null <"/proc/$(oyg_pids_named connmand | head -n 1)/cmdline" \
        | grep -qE ' (-r|--nodnsproxy) ' || return 1
    grep -q ' 0100007F:0035 ' /proc/net/udp 2>/dev/null
}

mod_network_layer1_harden() {
    [ "${OYG_NETWORK_BLOCK:-0}" = "1" ] || return 0
    if [ ! -d "$OYG_ETC" ]; then
        err "network: $OYG_ETC not present — blocklists not installed"
        return 1
    fi
    section=safe
    if [ "${OYG_NETWORK_STRICT:-0}" = "1" ]; then
        section=all
        warn "network: STRICT section enabled — ThinQ / voice / AI / LG cloud blocked (BREAKS FEATURES)"
    fi
    # ::1 as well as 0.0.0.0: AAAA lookups went straight past an IPv4-only
    # list (F14f).
    hosts=$(
        printf '127.0.0.1 localhost\n'
        _mod_network_domains "$section" | awk '{ printf "0.0.0.0 %s\n::1 %s\n", $1, $1 }'
    )
    v4_count=$(printf '%s\n' "$hosts" | grep -c '^0\.0\.0\.0 ')
    v6_count=$(printf '%s\n' "$hosts" | grep -c '^::1 ')
    count=$((v4_count + v6_count))

    if oyg_dry; then
        ok "network: layer1 — would generate $count hosts entries at $HOSTS_GEN (v4=$v4_count v6=$v6_count)"
        printf 'DRY-RUN: mount --bind %s %s\n' "$HOSTS_GEN" "$HOSTS_TARGET"
        return 0
    fi
    printf '%s\n' "$hosts" >"$HOSTS_GEN" 2>/dev/null
    cp "$HOSTS_GEN" "$HOSTS_GEN_INSPECT" 2>/dev/null
    ok "network: layer1 — generated $count hosts entries at $HOSTS_GEN (v4=$v4_count v6=$v6_count)"
    # Under the toolkit's umask (077) the bound /etc/hosts would be root-only.
    chmod 0644 "$HOSTS_GEN" 2>/dev/null

    if _mod_network_hosts_ours; then
        ok "network: layer1 — /etc/hosts already bind-mounted; re-binding in place"
        umount "$HOSTS_TARGET" 2>/dev/null \
            || warn "network: layer1 — umount existing bind failed; continuing with mount"
    elif oyg_mounted "$HOSTS_TARGET"; then
        ok "network: layer1 — /etc/hosts carries another bind (webOSbrew?); ours goes on top and restore lifts only ours"
    fi
    if ! mount --bind "$HOSTS_GEN" "$HOSTS_TARGET" 2>/dev/null; then
        err "network: layer1 — mount --bind failed"
        return 1
    fi
    state_put "$HOSTS_BIND_KEY" "$HOSTS_GEN"
    ok "network: layer1 — bind-mounted $HOSTS_GEN over $HOSTS_TARGET"
}

mod_network_layer2_harden() {
    [ "${OYG_NETWORK_BLOCK:-0}" = "1" ] || return 0
    have ip || { err "network: ip command missing"; return 1; }
    warn "network: layer2 — blackholing hardcoded public resolvers (stops TV-bypassed DNS)."
    warn "network: layer2 — DoH/443 and DoT/853 CANNOT be blocked (no netfilter on this device)."
    targets=$PUBLIC_RESOLVERS
    [ "${OYG_NETWORK_STRICT:-0}" = "1" ] && targets="$targets $LG_HARDCODED_IPS"
    ours=" $(state_get "$RESOLV_ROUTES_KEY") "
    added=""
    for r in $targets; do
        if ! _mod_network_blackholed "$r"; then
            _mod_network_blackhole layer2 "$r" && added="$added $r"
            continue
        fi
        case "$ours" in
            *" $r "*) ok "network: layer2 — $r already blackholed" ;;
            *) ok "network: layer2 — $r already blackholed (not by own-your-glass; restore leaves it)" ;;
        esac
    done
    _mod_network_remember "$RESOLV_ROUTES_KEY" $added
    _mod_network_resolv_override
}

_mod_network_resolv_override() {
    [ "${OYG_DNS_OVERRIDE:-0}" = "1" ] || return 0
    # With layer 4 on, resolv.conf is its fail-closed sink file at boot: the
    # gateway written there would send lookups past the sink.
    if [ "${OYG_DNS_RESOLVER:-0}" = "1" ]; then
        ok "network: layer2 — resolv.conf override skipped (layer 4 manages resolv.conf)"
        return 0
    fi
    warn "network: layer2 — OYG_DNS_OVERRIDE=1 will rewrite $RESOLV_TARGET"
    if [ ! -e "$RESOLV_TARGET" ]; then
        warn "network: layer2 — $RESOLV_TARGET not present; cannot override"
        return 0
    fi
    # A bind mount here is layer 4's sink file: backed up, restore would write
    # the sink address into ConnMan's own file.
    if oyg_mounted "$RESOLV_TARGET" || oyg_mounted "$(oyg_canon "$RESOLV_TARGET")"; then
        warn "network: layer2 — $RESOLV_TARGET is bind-mounted (the DNS sink); override skipped"
        return 0
    fi
    if oyg_dry; then
        printf 'DRY-RUN: backup %s and write nameserver entry\n' "$RESOLV_TARGET"
        return 0
    fi
    bak="$OYG_BACKUP/resolv.conf.orig"
    if [ ! -e "$bak" ]; then
        cp "$RESOLV_TARGET" "$bak" 2>/dev/null \
            || { warn "network: layer2 — cannot back up $RESOLV_TARGET"; return 0; }
        state_put "$RESOLV_BACKUP_KEY" "$bak"
        state_put "$RESOLV_BACKUP_PATH_KEY" "$RESOLV_TARGET"
    fi
    gw=$(oyg_default_route via)
    if [ -z "$gw" ]; then
        gw="127.0.0.1"
        warn "network: layer2 — no default gateway found; defaulting nameserver to $gw"
    else
        ok "network: layer2 — using default gateway $gw as nameserver"
    fi
    if printf '# own-your-glass DNS override — restored by `oyg restore`\nnameserver %s\n' "$gw" \
        >"$RESOLV_TARGET" 2>/dev/null; then
        ok "network: layer2 — wrote $RESOLV_TARGET (nameserver $gw)"
    else
        warn "network: layer2 — failed to write $RESOLV_TARGET"
    fi
}

mod_network_layer3_harden() {
    [ "${OYG_NETWORK_BLOCK:-0}" = "1" ] || return 0
    if [ "${OYG_NETWORK_IPBLOCK:-0}" != "1" ]; then
        ok "network: layer3 — skipped (set OYG_NETWORK_IPBLOCK=1 to enable)"
        return 0
    fi
    have ip || { err "network: ip command missing"; return 1; }
    # With the sink on, every blocked name fails already, and the IPs behind
    # them are CDN front-ends other apps share: blackholing them would cut
    # YouTube or Prime Video, not LG.
    if [ "${OYG_DNS_RESOLVER:-0}" = "1" ]; then
        mod_network_layer3_restore
        ok "network: layer3 — not needed while layer 4 (the DNS sink) is on"
        return 0
    fi
    section=safe
    [ "${OYG_NETWORK_STRICT:-0}" = "1" ] && section=all
    warn "network: layer3 — blackhole-routing per resolved IP. CDN IPs ROTATE; refresh often."
    warn "network: layer3 — this is a FALLBACK for daemons that bypass libc and DNS."
    added=""
    while IFS= read -r domain; do
        [ -n "$domain" ] || continue
        addr=$(_mod_network_resolve "$domain")
        if [ -z "$addr" ]; then
            warn "network: layer3 — $domain did not resolve; skipping"
        elif _mod_network_blackholed "$addr"; then
            ok "network: layer3 — $addr ($domain) already blackholed"
        elif _mod_network_blackhole layer3 "$addr" "$domain"; then
            added="$added $addr"
        fi
    done <<EOF
$(_mod_network_domains "$section")
EOF
    _mod_network_strays
    _mod_network_remember "$ROUTES_KEY" $added
}

# Through a resolv.conf bind mount, never through ConnMan: signalling or
# reloading connmand took this TV offline for ~30 min (scripts/dns.sh post-mortem).
mod_network_layer4_harden() {
    if [ "${OYG_DNS_RESOLVER:-0}" != "1" ]; then
        ok "network: layer4 — skipped (set OYG_DNS_RESOLVER=1 to install the on-device sinkhole resolver)"
        return 0
    fi
    have node || { warn "network: layer4 — node missing; cannot run the sinkhole"; return 0; }
    bin=$(_mod_network_dns_sh) || { warn "network: layer4 — scripts/dns.sh not found anywhere"; return 0; }
    warn "network: layer4 — installing sinkhole resolver on $DNS_BIND:$DNS_PORT and bind-mounting /etc/resolv.conf over it (no connmand interaction; auto-revert timer on apply)."
    if oyg_dry; then
        printf 'DRY-RUN: sh %s start\n' "$bin"
        return 0
    fi
    if sh "$bin" start; then
        ok "network: layer4 — dns.sh start succeeded"
    else
        warn "network: layer4 — dns.sh start failed (see $OYG_ROOT/dns.log)"
        return 1
    fi
    _mod_network_variant_c_harden "$bin"
}

# Variant C: connmand without its DNS proxy (-r) and the sink on 127.0.0.1:53,
# so LG services that ask ConnMan directly are filtered too (F44).
_mod_network_variant_c_harden() {
    [ "${OYG_DNS_VARIANT_C:-0}" = "1" ] || return 0
    if [ "$(oyg_init)" != systemd ]; then
        ok "network: Variant C skipped — it needs systemd (webOS 10); the DNS sink works without it"
        return 0
    fi
    if oyg_dry; then
        printf 'DRY-RUN: sh %s/go-c.sh (Variant C)\n' "$(dirname "$1")"
        return 0
    fi
    if _mod_network_variant_c_on; then
        ok "network: Variant C already on (ConnMan's DNS proxy off, the sink on 127.0.0.1:53)"
        return 0
    fi
    warn "network: Variant C — restarting ConnMan with its DNS proxy off; Wi-Fi drops for 7-30 s"
    if sh "$(dirname "$1")/go-c.sh" </dev/null; then
        ok "network: Variant C on"
    else
        warn "network: Variant C did not go on and was rolled back (see $OYG_ROOT/go-c.log)"
        return 1
    fi
}

mod_network_harden() {
    if [ "${OYG_NETWORK_BLOCK:-0}" != "1" ]; then
        warn "network: OYG_NETWORK_BLOCK!=1 — refusing to apply network mitigation by default"
        warn "network: set OYG_NETWORK_BLOCK=1 oyg harden --only network to enable"
        return 0
    fi
    require_root
    ensure_dirs

    warn "network: OYG_NETWORK_BLOCK=1 (enabling layers 1 and 2; 3 and 4 are opt-in)."
    [ "${OYG_NETWORK_STRICT:-0}" = "1" ] \
        && warn "network: OYG_NETWORK_STRICT=1 — ThinQ / voice / AI / LG cloud will be BLOCKED." \
        || ok "network: STRICT section skipped (set OYG_NETWORK_STRICT=1 to also block ThinQ etc.)"
    [ "${OYG_NETWORK_IPBLOCK:-0}" = "1" ] \
        && warn "network: OYG_NETWORK_IPBLOCK=1 — layer 3 (per-domain IP blackhole) ENABLED." \
        || ok "network: layer 3 disabled (set OYG_NETWORK_IPBLOCK=1 to enable per-IP blackhole)"
    [ "${OYG_DNS_OVERRIDE:-0}" = "1" ] \
        && warn "network: OYG_DNS_OVERRIDE=1 — will rewrite /var/lib/misc/resolv.conf." \
        || ok "network: resolv.conf override disabled (set OYG_DNS_OVERRIDE=1 to enable)"
    [ "${OYG_DNS_RESOLVER:-0}" = "1" ] \
        && warn "network: OYG_DNS_RESOLVER=1 — layer 4 (sinkhole resolver + /etc/resolv.conf override) ENABLED." \
        || ok "network: layer 4 disabled (set OYG_DNS_RESOLVER=1 to install the sinkhole resolver + resolv.conf override)"

    # Layer 4 before layer 3: the sink should be up early, and layer 3's
    # lookups go nowhere while resolv.conf is fail-closed at boot.
    mod_network_layer1_harden || warn "network: layer1 failed"
    mod_network_layer2_harden || warn "network: layer2 failed"
    mod_network_layer4_harden || warn "network: layer4 failed"
    mod_network_layer3_harden || warn "network: layer3 failed"

    state_put network.applied 1
    state_put network.strict "${OYG_NETWORK_STRICT:-0}"
    state_put network.ipblock "${OYG_NETWORK_IPBLOCK:-0}"
    state_put network.dns_override "${OYG_DNS_OVERRIDE:-0}"
    state_put network.dns_resolver "${OYG_DNS_RESOLVER:-0}"
    state_put network.variant_c "${OYG_DNS_VARIANT_C:-0}"
}

mod_network_layer1_restore() {
    l1_rc=0
    if ! _mod_network_hosts_ours; then
        ok "network: layer1 — /etc/hosts was not bind-mounted by own-your-glass"
    elif oyg_dry; then
        printf 'DRY-RUN: umount %s\n' "$HOSTS_TARGET"
    else
        # Older versions could stack copies; a webOSbrew bind underneath stays.
        n=0
        while [ "$n" -lt 5 ] && _mod_network_hosts_ours; do
            umount "$HOSTS_TARGET" 2>/dev/null || break
            n=$((n + 1))
        done
        if _mod_network_hosts_ours; then
            warn "network: layer1 — umount failed"
            l1_rc=1
        else
            ok "network: layer1 — umounted $HOSTS_TARGET"
        fi
    fi
    if [ -f "$HOSTS_GEN" ]; then
        if oyg_dry; then
            printf 'DRY-RUN: rm %s\n' "$HOSTS_GEN"
        elif rm -f "$HOSTS_GEN" 2>/dev/null; then
            ok "network: layer1 — removed generated $HOSTS_GEN"
        else
            warn "network: layer1 — could not remove $HOSTS_GEN"
        fi
    fi
    state_drop "$HOSTS_BIND_KEY"
    return $l1_rc
}

mod_network_layer2_restore() {
    l2_rc=0
    if ! have ip; then
        err "network: ip missing"
        l2_rc=1
    elif ! _mod_network_unblackhole layer2 "$RESOLV_ROUTES_KEY"; then
        l2_rc=1
    fi
    _mod_network_resolv_saved || return $l2_rc
    if oyg_dry; then
        printf 'DRY-RUN: cp %s %s\n' "$bak" "$target"
    elif cp "$bak" "$target" 2>/dev/null; then
        ok "network: layer2 — restored $target from $bak"
        rm -f "$bak" 2>/dev/null
        state_drop "$RESOLV_BACKUP_KEY"
        state_drop "$RESOLV_BACKUP_PATH_KEY"
    else
        warn "network: layer2 — restore of $target failed (backup kept at $bak)"
        l2_rc=1
    fi
    return $l2_rc
}

mod_network_layer3_restore() {
    have ip || { err "network: ip missing"; return 1; }
    l3_rc=0
    _mod_network_unblackhole layer3 "$ROUTES_KEY" || l3_rc=1
    _mod_network_strays
    return $l3_rc
}

# No state check: the auto-revert or the watchdog can drop dns.applied while
# the sink or Variant C still run.
mod_network_layer4_restore() {
    bin=$(_mod_network_dns_sh) || return 0
    if oyg_dry; then
        printf 'DRY-RUN: sh %s stop\n' "$bin"
        return 0
    fi
    if sh "$bin" stop; then
        ok "network: layer4 — dns.sh stop succeeded"
    else
        warn "network: layer4 — dns.sh stop failed"
        return 1
    fi
}

mod_network_restore() {
    require_root
    have ip || warn "network: ip missing — layer 2 + 3 routes cannot be removed (will leak until reboot)"
    net_rc=0
    mod_network_layer4_restore || net_rc=1
    mod_network_layer3_restore || net_rc=1
    mod_network_layer2_restore || net_rc=1
    mod_network_layer1_restore || net_rc=1
    for _n_key in applied strict ipblock dns_override dns_resolver dns_fallback variant_c; do
        state_drop "network.$_n_key"
    done
    return $net_rc
}

mod_network_layer1_status() {
    if oyg_mounted "$HOSTS_TARGET"; then
        print_status OK "network: layer1 — /etc/hosts bind-mounted from $(state_get "$HOSTS_BIND_KEY")"
    else
        print_status FAIL "network: layer1 — /etc/hosts NOT bind-mounted"
    fi
}

mod_network_layer2_status() {
    bh_count=$(ip route show 2>/dev/null | grep -c '^blackhole')
    pub_count=$(printf '%s\n' "$PUBLIC_RESOLVERS" | wc -w | tr -d ' ')
    if [ "$bh_count" = "0" ]; then
        print_status FAIL "network: layer2 — no blackhole routes in kernel routing table"
    elif [ "$bh_count" -lt "$pub_count" ] 2>/dev/null; then
        print_status PARTIAL "network: layer2 — $bh_count blackhole route(s) active (expect at least $pub_count public-resolver blackholes)"
    else
        print_status OK "network: layer2 — $bh_count blackhole route(s) active in kernel"
    fi
}

mod_network_layer3_status() {
    routes=$(state_get "$ROUTES_KEY")
    if [ -z "$routes" ]; then
        if [ "$(state_get network.dns_resolver)" = "1" ]; then
            print_status N/A "network: layer3 — not needed while layer 4 (the DNS sink) is on"
        elif [ "$(state_get network.ipblock)" = "1" ]; then
            print_status PARTIAL "network: layer3 — opted in but no per-domain routes recorded"
        else
            print_status N/A "network: layer3 — not enabled (set OYG_NETWORK_IPBLOCK=1)"
        fi
        return 0
    fi
    up=0
    down=0
    for r in $routes; do
        if _mod_network_blackholed "$r"; then up=$((up + 1)); else down=$((down + 1)); fi
    done
    if [ "$down" = "0" ]; then
        print_status OK "network: layer3 — $up/$((up + down)) per-domain blackhole routes active"
    else
        print_status PARTIAL "network: layer3 — $up/$((up + down)) per-domain blackhole routes active ($down missing)"
    fi
}

_mod_network_resolv_status() {
    _mod_network_resolv_saved || return 0
    if [ ! -e "$target" ]; then
        print_status FAIL "network: layer2 — resolv.conf override target $target missing"
    elif cmp -s "$bak" "$target" 2>/dev/null; then
        print_status N/A "network: layer2 — resolv.conf override REVERTED (matches pre-override backup)"
    else
        print_status OK "network: layer2 — resolv.conf override active (differs from $bak)"
    fi
}

mod_network_layer4_status() {
    if [ "$(state_get dns.applied)" != "1" ]; then
        if [ "$(state_get network.dns_resolver)" = "1" ]; then
            print_status PARTIAL "network: layer4 — opted in but dns.applied!=1 (resolv.conf override missing)"
        else
            print_status N/A "network: layer4 — not enabled (set OYG_DNS_RESOLVER=1)"
        fi
        return 0
    fi
    dns_bin=$(_mod_network_dns_sh) || dns_bin=
    if oyg_sink_probe "${dns_bin%/*}/dnssink.js" "$DNS_BIND" "$DNS_PORT"; then
        print_status OK "network: layer4 — resolver answering on $DNS_BIND:$DNS_PORT"
    else
        print_status FAIL "network: layer4 — resolver NOT answering on $DNS_BIND:$DNS_PORT"
    fi
    first_ns=$(awk '$1 == "nameserver" { print $2; exit }' /etc/resolv.conf 2>/dev/null)
    if [ "$first_ns" = "$DNS_BIND" ]; then
        print_status OK "network: layer4 — /etc/resolv.conf carries nameserver $DNS_BIND first"
    else
        print_status FAIL "network: layer4 — /etc/resolv.conf first nameserver is ${first_ns:-<none>}, not $DNS_BIND"
    fi
    if oyg_mounted /var/lib/misc/resolv.conf || oyg_mounted /etc/resolv.conf; then
        print_status OK "network: layer4 — resolv.conf override bind-mounted"
    else
        print_status PARTIAL "network: layer4 — resolv.conf content set but not bind-mounted (watchdog re-asserts)"
    fi
}

# The binds and routes are checked live: another run can rewrite the state
# keys while they are still in place.
mod_network_status() {
    if ! have ip; then
        print_status N/A "network: ip command missing — cannot verify layer 2/3 blackhole routes"
        if oyg_mounted "$HOSTS_TARGET"; then
            print_status OK "network: layer1 — /etc/hosts bind-mounted from $(state_get "$HOSTS_BIND_KEY") (layer 2/3 not verified, ip missing)"
        else
            print_status FAIL "network: no verification possible (ip missing, /etc/hosts not bind-mounted)"
        fi
        return 0
    fi
    mod_network_layer1_status
    mod_network_layer2_status
    mod_network_layer3_status
    _mod_network_resolv_status
    mod_network_layer4_status
}
