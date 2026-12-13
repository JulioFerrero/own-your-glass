OYG_MOD_REMOTEONE=1

# LG's remote support (RemoteOne) is on while /mnt/lg/cmn_data/remoteDebug
# exists (F18). The gate is the owner's call: it is reported, never removed.
# OYG_AGGRESSIVE=1 also tightens its world-writable parent (F30).

REMOTEDEBUG=/mnt/lg/cmn_data/remoteDebug
CMN_DATA=/mnt/lg/cmn_data

mod_remoteone_harden() {
    require_root
    ensure_dirs
    state_put remoteone.applied 1

    if [ -e "$REMOTEDEBUG" ]; then
        state_put remoteone.gate.present 1
        warn "remoteone: $REMOTEDEBUG EXISTS — remote support gate is currently active"
        warn "remoteone: run 'oyg restore' only if you trust the vendor channel"
        warn "remoteone: this tool intentionally does NOT remove the gate (owners must decide)"
        return 0
    fi
    ok "remoteone: $REMOTEDEBUG absent (hardened)"

    if [ "${OYG_AGGRESSIVE:-0}" != "1" ]; then
        warn "remoteone: chmod $CMN_DATA requires OYG_AGGRESSIVE=1"
        return 0
    fi
    if [ -d "$CMN_DATA" ] && [ -w "$CMN_DATA" ]; then
        was=$(oyg_mode "$CMN_DATA" unknown)
        # Once: a second aggressive harden would record its own 0755.
        [ -n "$(state_get remoteone.cmndata.prev)" ] || state_put remoteone.cmndata.prev "$was"
        run chmod 0755 "$CMN_DATA" && ok "remoteone: $CMN_DATA -> 0755 (was $was)"
    else
        warn "remoteone: $CMN_DATA not writable"
        [ -n "$(state_get remoteone.cmndata.prev)" ] || state_put remoteone.cmndata.prev not-writable
    fi
}

mod_remoteone_restore() {
    require_root
    state_drop remoteone.gate.present
    state_drop remoteone.applied
    prev=$(state_get remoteone.cmndata.prev)
    case $prev in
        '' | not-writable | unknown)
            state_drop remoteone.cmndata.prev
            return 0 ;;
    esac
    if [ -d "$CMN_DATA" ]; then
        if ! oyg_chmod_back "$CMN_DATA" "$prev"; then
            warn "remoteone: could not chmod $prev $CMN_DATA (kept in state)"
            return 1
        fi
        ok "remoteone: $CMN_DATA restored to $prev"
    fi
    state_drop remoteone.cmndata.prev
}

mod_remoteone_status() {
    if [ -e "$REMOTEDEBUG" ]; then
        print_status FAIL "remoteone: $REMOTEDEBUG EXISTS — vendor remote-support gate active"
        print_status FAIL "remoteone: $(ls -ld "$REMOTEDEBUG" 2>/dev/null || echo "?")"
    elif [ "$(state_get remoteone.applied)" = "1" ]; then
        print_status OK "remoteone: $REMOTEDEBUG absent"
    else
        print_status N/A "remoteone: gate absent (not explicitly hardened)"
    fi

    if [ "${OYG_AGGRESSIVE:-0}" = "1" ] && [ -d "$CMN_DATA" ]; then
        cur=$(oyg_mode "$CMN_DATA" unknown)
        case $cur in
            755 | 750) print_status OK "remoteone: $CMN_DATA mode $cur" ;;
            *) print_status PARTIAL "remoteone: $CMN_DATA mode $cur" ;;
        esac
    fi
}
