OYG_MOD_SERVICES=1

# <id>|<unit>|<process>. systemctl mask is impossible (/etc is a read-only
# overlay, F14a), so the boot hook stops the units and kills the processes
# again on every boot. A luna-launched unit is a dead one-shot: only killing
# its process stops the service (F33a).
SERVICES_SAFE_SPEC='
contentminer|contentminer.service|contentminer
objectdetection|objectdetection.service|objectdetection
adoverlay|adoverlay.service|adoverlay
acr|acr.service|acr
remotediag|remotediag.service|remotediag
'

SERVICES_AGGRESSIVE_SPEC='
iot-client|iot-client.service|iot-client
pushclient|com.webos.service.pushclient.service|com.webos.service.pushclient
'

SERVICES_STOPPED_LIST="$OYG_ROOT/services.stopped"
SERVICES_KILL_LIST="$OYG_ROOT/services.kill"

# _mod_services_specs [all] — "all" adds the aggressive specs, as
# OYG_AGGRESSIVE=1 does.
_mod_services_specs() {
    printf '%s\n' $SERVICES_SAFE_SPEC
    if [ "${1:-}" = all ] || [ "${OYG_AGGRESSIVE:-0}" = "1" ]; then
        printf '%s\n' $SERVICES_AGGRESSIVE_SPEC
    fi
}

# Sets id, unit and proc from one spec line.
_mod_services_fields() {
    id=${1%%|*}
    unit=${1#*|}
    proc=${unit#*|}
    unit=${unit%%|*}
    [ -n "$unit" ] || unit=$id
    [ -n "$proc" ] || proc=$id
}

# A dry run acts as if every process ran (pid 99999), so it shows the kill.
_mod_services_pids_for() {
    [ -n "$1" ] || return 0
    oyg_dry && { printf '99999\n'; return 0; }
    oyg_pids_named "$1"
}

mod_services_harden() {
    require_root
    ensure_dirs
    if [ "${OYG_AGGRESSIVE:-0}" = "1" ]; then
        warn "aggressive mode: also targeting iot-client + pushclient (may break ThinQ/voice/push)"
    else
        warn "aggressive mode OFF (set OYG_AGGRESSIVE=1 to also block: iot-client, pushclient)"
    fi
    if [ "$(oyg_init)" = none ]; then
        oyg_dry || { err "neither systemctl nor initctl found"; return 1; }
        warn "neither systemctl nor initctl found — dry-run will simulate unit states (inactive)"
    fi
    warn "services: enforcement is 'stop unit + kill process + re-apply on every boot' (systemctl mask is impossible on this device: read-only /etc)"

    rc=0
    for spec in $(_mod_services_specs); do
        _mod_services_fields "$spec"
        oyg_unit_down services "$id" "$unit" "$proc" "services.$id.prev" \
            "$SERVICES_STOPPED_LIST" "$SERVICES_KILL_LIST" _mod_services_pids_for || rc=1
    done
    state_put "services.applied" "1"
    return $rc
}

mod_services_restore() {
    require_root
    if [ "$(oyg_init)" = none ] && ! oyg_dry; then
        err "neither systemctl nor initctl found"
        return 1
    fi

    # All specs: a plain restore must undo an OYG_AGGRESSIVE=1 harden too.
    for spec in $(_mod_services_specs all); do
        _mod_services_fields "$spec"
        prev=$(state_get "services.$id.prev")
        if [ -z "$prev" ] \
            && ! grep -Fxq -- "$unit" "$SERVICES_STOPPED_LIST" 2>/dev/null \
            && ! grep -Fxq -- "$proc" "$SERVICES_KILL_LIST" 2>/dev/null; then
            continue
        fi
        was_active=${prev%%|*}
        was_active=${was_active%%/*}

        # "enabled" counts too: before 0.8.12 the state was recorded after the
        # boot hook had stopped the unit, so "inactive" there is not LG's.
        reason=""
        if [ "$was_active" = active ]; then
            reason="was running"
        elif ! oyg_dry && [ "$(oyg_unit_state "$unit" is-enabled)" = enabled ]; then
            reason="LG starts it at boot"
        fi
        if [ -z "$reason" ] || ! oyg_unit_here "$unit"; then
            ok "services: $id left stopped (not running before, not started at boot)"
        elif oyg_unit_start "$unit" 2>/dev/null; then
            ok "services: $id unit <$unit> started ($reason)"
        else
            warn "services: start $unit failed (LG starts it at the next boot)"
        fi

        if [ -n "$(_mod_services_pids_for "$proc")" ]; then
            ok "services: $id process <$proc> running"
        else
            ok "services: $id process <$proc> left stopped (on-demand service; will respawn if requested by the system)"
        fi

        oyg_list_drop "$SERVICES_STOPPED_LIST" "$unit"
        oyg_list_drop "$SERVICES_KILL_LIST" "$proc"
        state_drop "services.$id.prev"
    done
    oyg_lists_clear services "$SERVICES_STOPPED_LIST" "$SERVICES_KILL_LIST"
    state_drop "services.applied"
}

mod_services_status() {
    if [ "$(oyg_init)" = none ] && ! oyg_dry; then
        print_status N/A "neither systemctl nor initctl available"
        return
    fi
    applied=$(state_get "services.applied")

    for spec in $(_mod_services_specs); do
        _mod_services_fields "$spec"
        present=0
        oyg_unit_here "$unit" && present=1
        boot_stop=0
        grep -Fxq -- "$unit" "$SERVICES_STOPPED_LIST" 2>/dev/null && boot_stop=1
        boot_kill=0
        grep -Fxq -- "$proc" "$SERVICES_KILL_LIST" 2>/dev/null && boot_kill=1
        pids=$(_mod_services_pids_for "$proc" | oyg_join)

        unit_detail="unit=$(oyg_unit_state "$unit" is-active) enabled=$(oyg_unit_state "$unit" is-enabled)"
        proc_detail="process=stopped"
        [ -n "$pids" ] && proc_detail="process=running (pid $pids)"
        boot_detail="boot-enforced: stop=$boot_stop kill=$boot_kill"

        if [ -n "$pids" ]; then
            print_status FAIL "$id: $proc_detail, $unit_detail — $boot_detail"
        elif [ "$present" = 0 ] && [ "$boot_stop" = 0 ] && [ "$boot_kill" = 0 ]; then
            print_status N/A "$id: unit absent + process not found ($unit, $proc)"
        elif [ "$applied" = 1 ] && [ "$boot_stop" = 1 ] && [ "$boot_kill" = 1 ]; then
            print_status OK "$id: $unit_detail, $proc_detail — $boot_detail"
        elif [ "$applied" = 1 ]; then
            print_status PARTIAL "$id: $unit_detail, $proc_detail — $boot_detail (will resume after reboot)"
        elif [ "$present" = 0 ]; then
            print_status N/A "$id: unit absent + process not found ($unit, $proc)"
        else
            print_status FAIL "$id: $unit_detail, $proc_detail — $boot_detail"
        fi
    done
}
