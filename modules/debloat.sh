OYG_MOD_DEBLOAT=1

# Feature units, <id>|<unit>|<process> (F40, F48). mask is impossible (/etc is
# read-only), so the boot hook stops them again on every boot.
DEBLOAT_UNITS_SPEC='
mycar|com.webos.service.mycar.service|com.webos.service.mycar
familycare|com.webos.service.familycare.service|
buddyconnector|com.webos.service.buddyconnector.service|com.webos.service.buddyconnector
alwaysready|alwaysready.service|alwaysready
ai-inference-manager|ai-inference-manager.service|ai-inference-manager
avahi-daemon|avahi-daemon.service|avahi-daemon
avahi-adaptor|avahi-adaptor.service|avahi-adaptor
ruleengine|com.webos.service.ruleengine.service|com.webos.service.ruleengine
wowplay|wowplay.service|wowplay
cups-lpd|cups-lpd.socket|
dmost|dmost.service|dmost
ninfod|ninfod.service|ninfod
rdxd|rdxd.service|rdxd
service-logger|service-logger.service|service-logger
'

# Luna-launched binaries, chmod 000 and bound to /dev/null: <path>[|<process>].
# uploadd's LS2 service is Type=dynamic: ls-hubd respawns it on the next call,
# which only the bind stops (F40c). familycare runs as `iotjs .../index.js`, so
# it is found by command line: cmd:<program>:<argument>.
# Never add /usr/sbin/sdx: bound, it leaves the Settings UI dead without an
# error (F42). Nor ss.gateway: it hosts every LG JS service, DIAL included (F48).
DEBLOAT_BINARIES_SPEC='
/usr/bin/com.webos.app.voice
/usr/sbin/lg.thinqai.adapter
/usr/sbin/airessrvallocator
/usr/sbin/com.webos.service.iotproxy
/usr/sbin/sportsalarm
/usr/sbin/iconnectivity
/usr/sbin/uploadd|uploadd
/usr/sbin/amazon-alexa-adapter
/usr/sbin/performer
/usr/sbin/nlpmanager
/usr/palm/services/com.webos.service.familycare/index.js|cmd:iotjs:com.webos.service.familycare
'

# Only with aggressive services: iot-client is Type=dynamic as well (F48).
DEBLOAT_BINARIES_AGGRESSIVE_SPEC='
/usr/palm/services/com.webos.service.iotclient/iot-client
'

# Apps LG keeps loaded in the background (F51): <appId>|preload,close. The
# preload switch lives in memory only, so every boot turns it off again.
DEBLOAT_APPS_SPEC='
youtube.leanback.v4|preload,close
com.webos.app.lgchannels|preload,close
amazon.alexapr|close
'

DEBLOAT_SAM_URI=luna://com.webos.applicationManager
DEBLOAT_WAM_URI=luna://com.palm.webappmanager
DEBLOAT_PRELOAD_URI=luna://com.webos.service.preloadmanager
DEBLOAT_WAKE_WATCHER="$OYG_ROOT/scripts/watch-wake.sh"
DEBLOAT_UNITS_STOPPED_LIST="$OYG_ROOT/debloat.units.stopped"
DEBLOAT_PROCS_KILL_LIST="$OYG_ROOT/debloat.procs.kill"

# Sets id, unit and proc from a units spec line.
_mod_debloat_unit_fields() {
    id=${1%%|*}
    unit=${1#*|}
    proc=${unit#*|}
    unit=${unit%%|*}
    [ -n "$unit" ] || unit=$id
}

# Sets path and proc from a binaries spec line.
_mod_debloat_bin_fields() {
    path=${1%%|*}
    case $1 in
        *'|'?*) proc=${1#*|} ;;
        *) proc=${path##*/} ;;
    esac
}

# Aggressive services now, or in an earlier run: iot-client is then in the
# services module's boot kill list.
_mod_debloat_aggressive() {
    [ "${OYG_AGGRESSIVE:-0}" = "1" ] && return 0
    grep -qx 'iot-client' "$OYG_ROOT/services.kill" 2>/dev/null
}

_mod_debloat_binaries() {
    printf '%s\n' $DEBLOAT_BINARIES_SPEC
    if _mod_debloat_aggressive; then
        printf '%s\n' $DEBLOAT_BINARIES_AGGRESSIVE_SPEC
    fi
}

_mod_debloat_argv_matches() {
    # 2> first: the < of a process gone mid-scan fails before a later 2> applies.
    tr '\0' '\n' 2>/dev/null <"$1" | {
        IFS= read -r argv0 || exit 1
        [ "${argv0##*/}" = "$2" ] || exit 1
        while IFS= read -r arg; do
            case "$arg" in
                "$3" | "$3"/* | */"$3" | */"$3"/*) exit 0 ;;
            esac
        done
        exit 1
    }
}

_mod_debloat_pids_for() {
    case $1 in
        cmd:*) ;;
        *) oyg_pids_named "$1"; return ;;
    esac
    _p_exe=${1#cmd:}
    _p_arg=${_p_exe#*:}
    _p_exe=${_p_exe%%:*}
    for _p_dir in "$OYG_PROC"/[0-9]*; do
        [ "${_p_dir##*/}" = "$$" ] && continue
        _mod_debloat_argv_matches "$_p_dir/cmdline" "$_p_exe" "$_p_arg" \
            && printf '%s\n' "${_p_dir##*/}"
    done
    return 0
}

_mod_debloat_kill() {
    oyg_kill_named "$2" _mod_debloat_pids_for \
        | while IFS= read -r _k_line; do ok "debloat: $1 — $_k_line"; done
}

# _mod_debloat_retire_stale [all] — unbinds what the spec no longer names
# (an older spec, aggressive turned off); with "all", everything it bound.
_mod_debloat_retire_stale() {
    current=""
    [ "${1:-}" = all ] || current=$(_mod_debloat_binaries | cut -d'|' -f1)
    sed -n -E 's/^debloat\.bin\.(.*)\.(prev|bound)=.*/\1/p' "$OYG_STATE" 2>/dev/null | sort -u |
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        printf '%s\n' "$current" | grep -qxF -- "$path" && continue
        if oyg_mounted "$path"; then
            run umount "$path" 2>/dev/null && ok "debloat: $path no longer targeted — unbound"
        fi
        # Still bound: a chmod would land on /dev/null; try again next time.
        ! oyg_dry && oyg_mounted "$path" && continue
        prev=$(state_get "debloat.bin.$path.prev")
        [ -n "$prev" ] && [ -e "$path" ] && run chmod "$prev" "$path" 2>/dev/null
        state_drop "debloat.bin.$path.prev"
        state_drop "debloat.bin.$path.bound"
    done
}

_mod_debloat_apps_snapshot() {
    DEBLOAT_FG=$(oyg_luna "$DEBLOAT_SAM_URI/getForegroundAppInfo" '{}' | oyg_jget appId)
    DEBLOAT_RUNNING=$(oyg_luna "$DEBLOAT_SAM_URI/running" '{}' | oyg_jlist running id)
    # True/False: what the state file has always held, and restore reads.
    DEBLOAT_PRELOAD=$(oyg_luna "$DEBLOAT_PRELOAD_URI/getPreloadPolicy" '{}' \
        | oyg_jlist applications id isEnabled | sed 's/ true$/ True/; s/ false$/ False/')
}

_mod_debloat_preload_get() {
    printf '%s\n' "$DEBLOAT_PRELOAD" | awk -v a="$1" '$1 == a { print $2; exit }'
}

_mod_debloat_preload_set() {
    if oyg_dry; then
        printf 'DRY-RUN: setPreloadPolicy %s isEnabled=%s\n' "$1" "$2"
        return 0
    fi
    oyg_luna "$DEBLOAT_PRELOAD_URI/setPreloadPolicy" \
        "{\"application\":{\"id\":\"$1\",\"isEnabled\":$2}}" | oyg_jok
}

_mod_debloat_app_state() {
    if [ "$DEBLOAT_FG" = "$1" ]; then
        printf 'foreground'
    elif printf '%s\n' "$DEBLOAT_RUNNING" | grep -qxF -- "$1"; then
        printf 'background'
    fi
}

# killApp first: SAM's closeByAppId answers returnValue:true for amazon.alexapr
# and leaves it running, and a killed renderer is back in 2 s (F51).
_mod_debloat_app_close() {
    if oyg_dry; then
        printf 'DRY-RUN: killApp %s\n' "$1"
        return 0
    fi
    oyg_luna "$DEBLOAT_WAM_URI/killApp" "{\"appId\":\"$1\"}" >/dev/null
    sleep 1
    _mod_debloat_apps_snapshot
    [ "$(_mod_debloat_app_state "$1")" = background ] || return 0
    oyg_luna "$DEBLOAT_SAM_URI/closeByAppId" "{\"id\":\"$1\"}" >/dev/null
    sleep 1
    _mod_debloat_apps_snapshot
    [ "$(_mod_debloat_app_state "$1")" != background ]
}

# Preload off before the close, or the preload manager loads the app
# straight back.
_mod_debloat_apps_harden() {
    arc=0
    _mod_debloat_apps_snapshot
    for spec in $DEBLOAT_APPS_SPEC; do
        app=${spec%%|*}
        how=",${spec#*|},"
        case $how in *,preload,*)
            cur=$(_mod_debloat_preload_get "$app")
            if [ -z "$cur" ]; then
                ok "debloat: $app — not in the preload list"
            else
                [ -n "$(state_get "debloat.preload.$app.prev")" ] \
                    || state_put "debloat.preload.$app.prev" "$cur"
                if [ "$cur" = False ]; then
                    ok "debloat: $app — preload already off"
                elif _mod_debloat_preload_set "$app" false; then
                    ok "debloat: $app — preload switched off"
                else
                    err "debloat: $app — could not switch its preload off"
                    arc=1
                fi
            fi ;;
        esac
        case $how in *,close,*)
            case $(_mod_debloat_app_state "$app") in
                foreground)
                    ok "debloat: $app — on screen, left open" ;;
                background)
                    if _mod_debloat_app_close "$app"; then
                        ok "debloat: $app — closed (it was loaded in the background)"
                    else
                        err "debloat: $app — still loaded after killApp and closeByAppId"
                        arc=1
                    fi ;;
                *)
                    ok "debloat: $app — not loaded" ;;
            esac ;;
        esac
    done
    return $arc
}

mod_debloat_harden() {
    require_root
    ensure_dirs
    unit_specs=$DEBLOAT_UNITS_SPEC
    if [ "$(oyg_init)" = none ]; then
        if oyg_dry; then
            warn "debloat: neither systemctl nor initctl found — dry-run will simulate unit states (inactive)"
        else
            warn "debloat: neither systemctl nor initctl found — services skipped"
            unit_specs=""
        fi
    fi

    # The boot hook's late pass, for apps LG loads after the hook. Checked
    # under the run lock, so a wake during 'oyg restore' cannot re-apply.
    if [ "${OYG_DEBLOAT_APPS_ONLY:-0}" = "1" ]; then
        if [ "$(state_get debloat.applied)" != "1" ]; then
            ok "debloat: not applied — background-app pass skipped"
            return 0
        fi
        _mod_debloat_apps_harden
        return
    fi

    rc=0
    for spec in $unit_specs; do
        _mod_debloat_unit_fields "$spec"
        oyg_unit_down debloat "$id" "$unit" "$proc" "debloat.unit.$id.prev" \
            "$DEBLOAT_UNITS_STOPPED_LIST" "$DEBLOAT_PROCS_KILL_LIST" _mod_debloat_pids_for || rc=1
    done

    _mod_debloat_retire_stale
    for spec in $(_mod_debloat_binaries); do
        _mod_debloat_bin_fields "$spec"
        oyg_bind_null debloat "$path" "debloat.bin.$path.prev" "debloat.bin.$path.bound"
        [ $? = 1 ] && rc=1
    done
    # Killed after every bind, so a process that re-execs its binary as it
    # dies hits the bind.
    for spec in $(_mod_debloat_binaries); do
        _mod_debloat_bin_fields "$spec"
        if oyg_dry; then
            printf 'DRY-RUN: kill %s (TERM then KILL if needed)\n' "$proc"
        elif [ -e "$path" ]; then
            _mod_debloat_kill "$proc" "$proc"
        fi
    done

    _mod_debloat_apps_harden || rc=1
    state_put "debloat.applied" "1"
    oyg_watcher_start "$DEBLOAT_WAKE_WATCHER" || warn "debloat: wake watcher did not start"
    return $rc
}

# Uses id and unit.
_mod_debloat_unit_start() {
    prev=$(state_get "debloat.unit.$id.prev")
    was_active=${prev%%|*}
    was_active=${was_active%%/*}
    is_enabled=$(oyg_unit_state "$unit" is-enabled)
    # "enabled" counts too: an older version recorded the state after the
    # boot hook had stopped the unit.
    reason=""
    if [ "$was_active" = active ]; then
        reason="recorded active"
    elif [ "$is_enabled" = enabled ] && oyg_unit_here "$unit" && ! oyg_dry; then
        reason="unit is enabled"
    fi
    if [ -z "$reason" ]; then
        ok "debloat: $id left stopped (recorded=$was_active, enabled=$is_enabled)"
        return 0
    fi
    oyg_unit_stop "$unit" 2>/dev/null
    oyg_unit_here "$unit" || return 0
    if ! oyg_unit_start "$unit" 2>/dev/null; then
        warn "debloat: start $unit failed (will leave stopped)"
        return 1
    fi
    ok "debloat: $id unit <$unit> started (restored: $reason)"
}

# Closed apps are not reopened: LG loads them again when it wants them.
_mod_debloat_apps_restore() {
    for spec in $DEBLOAT_APPS_SPEC; do
        app=${spec%%|*}
        prev=$(state_get "debloat.preload.$app.prev")
        [ -n "$prev" ] || continue
        v=false
        case $prev in True|true) v=true ;; esac
        if _mod_debloat_preload_set "$app" "$v"; then
            ok "debloat: $app — preload set back to $v"
            state_drop "debloat.preload.$app.prev"
        else
            warn "debloat: $app — could not set its preload back to $v (the next boot resets it)"
        fi
    done
}

mod_debloat_restore() {
    require_root
    oyg_watcher_stop "$DEBLOAT_WAKE_WATCHER"
    rc=0

    for spec in $DEBLOAT_UNITS_SPEC; do
        _mod_debloat_unit_fields "$spec"
        _mod_debloat_unit_start || rc=1
        if [ -z "$proc" ]; then
            ok "debloat: $id has no process column; nothing to restart"
        elif [ -n "$(_mod_debloat_pids_for "$proc")" ]; then
            ok "debloat: $id process <$proc> running"
        else
            ok "debloat: $id process <$proc> left stopped (on-demand — will respawn if requested)"
        fi
        oyg_list_drop "$DEBLOAT_UNITS_STOPPED_LIST" "$unit"
        oyg_list_drop "$DEBLOAT_PROCS_KILL_LIST" "$proc"
        state_drop "debloat.unit.$id.prev"
    done

    for spec in $(_mod_debloat_binaries); do
        _mod_debloat_bin_fields "$spec"
        oyg_unbind_null debloat "$path" "debloat.bin.$path.prev" "debloat.bin.$path.bound" || rc=1
    done
    _mod_debloat_retire_stale all
    _mod_debloat_apps_restore

    oyg_lists_clear debloat "$DEBLOAT_UNITS_STOPPED_LIST" "$DEBLOAT_PROCS_KILL_LIST"
    if ! oyg_dry; then
        for k in $(sed -n 's/^\(debloat\.unit\.[^=]*\.prev\)=.*/\1/p' "$OYG_STATE" 2>/dev/null); do
            state_drop "$k"
        done
    fi
    state_drop "debloat.applied"
    return $rc
}

mod_debloat_status() {
    disabled_count=0

    for spec in $DEBLOAT_UNITS_SPEC; do
        _mod_debloat_unit_fields "$spec"
        present=0
        oyg_unit_here "$unit" && present=1
        is_active=$(oyg_unit_state "$unit" is-active)
        boot_stop=0
        grep -Fxq -- "$unit" "$DEBLOAT_UNITS_STOPPED_LIST" 2>/dev/null && boot_stop=1
        boot_kill=0
        [ -n "$proc" ] && grep -Fxq -- "$proc" "$DEBLOAT_PROCS_KILL_LIST" 2>/dev/null && boot_kill=1
        pids=$(_mod_debloat_pids_for "$proc" | oyg_join)

        if [ -z "$proc" ]; then
            proc_detail="process=n/a (pidof would not match on this device)"
        elif [ -n "$pids" ]; then
            proc_detail="process=running (pid $pids)"
        else
            proc_detail="process=stopped"
        fi
        detail="unit=$is_active enabled=$(oyg_unit_state "$unit" is-enabled), $proc_detail — boot-enforced: stop=$boot_stop kill=$boot_kill"

        if [ -n "$pids" ]; then
            print_status FAIL "$id: $detail"
        elif [ "$present" = 0 ] && [ "$boot_stop" = 0 ] && [ "$boot_kill" = 0 ]; then
            print_status N/A "$id: unit absent + process not found ($unit, ${proc:-<none>})"
        elif [ "$is_active" = active ]; then
            print_status FAIL "$id: $detail"
        elif [ "$present" = 0 ]; then
            print_status N/A "$id: $unit absent ($unit)"
        else
            disabled_count=$((disabled_count + 1))
            print_status OK "$id: $detail"
        fi
    done

    for spec in $(_mod_debloat_binaries); do
        _mod_debloat_bin_fields "$spec"
        if [ ! -e "$path" ]; then
            print_status N/A "$proc ($path) absent on this system"
            continue
        fi
        if ! oyg_mounted "$path"; then
            print_status FAIL "$proc ($path) NOT bound to /dev/null — preload live"
            continue
        fi
        still=$(_mod_debloat_pids_for "$proc" | oyg_join)
        if [ -n "$still" ]; then
            print_status FAIL "$proc ($path) bound but process still running (pids: $still)"
        else
            disabled_count=$((disabled_count + 1))
            print_status OK "$proc ($path) bound to /dev/null, process gone"
        fi
    done

    _mod_debloat_apps_snapshot
    for spec in $DEBLOAT_APPS_SPEC; do
        app=${spec%%|*}
        how=",${spec#*|},"
        case $how in *,preload,*)
            case $(_mod_debloat_preload_get "$app") in
                False) print_status OK "$app: preload off" ;;
                True) print_status FAIL "$app: preload on — LG loads it again after every close" ;;
                *) print_status N/A "$app: not in the preload list" ;;
            esac ;;
        esac
        case $how in *,close,*)
            case $(_mod_debloat_app_state "$app") in
                background) print_status FAIL "$app: loaded in the background" ;;
                foreground) print_status OK "$app: on screen (in use)" ;;
                *) print_status OK "$app: not loaded" ;;
            esac ;;
        esac
    done

    if [ "$disabled_count" -gt 0 ]; then
        ok "debloat: $disabled_count target(s) currently disabled"
    fi
}
