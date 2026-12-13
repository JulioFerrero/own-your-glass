OYG_MOD_VOICE=1

# The Magic Remote's mic is a raw Bluetooth HID stream on /dev/hidraw0, read
# only by voiceinput_hidraw: no ALSA device, so the mic module never sees it.
# The remote's buttons share that hidraw, so only its readers are cut (F37).

VOICE_TARGETS='
/usr/sbin/voiceinput_hidraw
/usr/sbin/voiceinput
/usr/sbin/voiceconductor
'

_mod_voice_pids_for() {
    oyg_pids_named "$1"
}

mod_voice_harden() {
    require_root
    ensure_dirs
    rc=0
    bound=0
    for path in $VOICE_TARGETS; do
        oyg_bind_null voice "$path" "voice.${path}.prev" "voice.${path}.bound"
        case $? in
            0) bound=$((bound + 1)) ;;
            1) rc=1 ;;
        esac
    done

    # Only after every bind: a dying process that re-execs one of them
    # finds /dev/null.
    for path in $VOICE_TARGETS; do
        name=$(basename "$path")
        if oyg_dry; then
            printf 'DRY-RUN: kill %s (TERM then KILL if needed)\n' "$name"
            continue
        fi
        [ -e "$path" ] || continue
        oyg_kill_named "$name" | while IFS= read -r line; do
            ok "voice: $name $line"
        done
    done

    [ "$bound" -gt 0 ] && state_put voice.applied 1
    return $rc
}

mod_voice_restore() {
    require_root
    rc=0
    for path in $VOICE_TARGETS; do
        oyg_unbind_null voice "$path" "voice.${path}.prev" "voice.${path}.bound" || rc=1
    done
    state_drop voice.applied
    return $rc
}

mod_voice_status() {
    any_ok=0
    any_fail=0
    for path in $VOICE_TARGETS; do
        name=$(basename "$path")
        if [ ! -e "$path" ]; then
            print_status N/A "voice: $name ($path) absent on this system"
            continue
        fi
        if ! oyg_mounted "$path"; then
            any_fail=1
            print_status FAIL "voice: $name ($path) NOT bound to /dev/null — pipeline live"
            continue
        fi
        still=$(_mod_voice_pids_for "$name" | oyg_join)
        if [ -n "$still" ]; then
            any_fail=1
            print_status FAIL "voice: $name ($path) bound but process still running (pids: $still)"
        else
            any_ok=1
            print_status OK "voice: $name ($path) bound to /dev/null, process gone"
        fi
    done

    [ "$any_fail" = "1" ] || return 0
    [ "$any_ok" = "1" ] && warn "voice: PARTIAL — some consumers bound, some not"
    return 1
}
