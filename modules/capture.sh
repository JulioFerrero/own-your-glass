OYG_MOD_CAPTURE=1

# com.webos.service.oledepl rewrites /tmp/capture.rgb, a 640x360 RGB24 frame
# of the screen, every ~3 s, and app sandboxes can read it (F9, F19). /usr
# is read-only, but a /dev/null bind over vtCaptureTestSuite holds (F14e).

CAPTURE_PATH=${CAPTURE_PATH:-/tmp/capture.rgb}
VTCAP_BIN=/usr/bin/vtCaptureTestSuite
CAPTURE_WATCHER="$OYG_ROOT/watch-capture.sh"

# /tmp is writable by every app: a symlink planted at that name would turn
# the root chmod and chattr onto whatever it points to.
_capture_is_file() {
    [ -f "$CAPTURE_PATH" ] && [ ! -L "$CAPTURE_PATH" ]
}

# Leaves the strategy it used in $strategy.
_capture_harden_file() {
    strategy=none
    if [ ! -e "$CAPTURE_PATH" ]; then
        warn "$CAPTURE_PATH does not exist yet (writer may run on demand)"
        state_put capture.file "$CAPTURE_PATH"
        state_put capture.file.missing_at_harden 1
    fi
    if [ -L "$CAPTURE_PATH" ]; then
        warn "capture: $CAPTURE_PATH is a symlink, not LG's capture file — left alone"
    fi

    if _capture_is_file && have chattr; then
        if run chattr +i "$CAPTURE_PATH" 2>/dev/null; then
            strategy=chattr-immutable
            if oyg_dry; then
                ok "capture: would chattr +i $CAPTURE_PATH"
            else
                ok "capture: chattr +i applied to $CAPTURE_PATH"
            fi
            return 0
        fi
        ok "capture: no chattr +i on this filesystem — chmod plus the watcher instead"
    fi

    if _capture_is_file; then
        was=$(oyg_mode "$CAPTURE_PATH" unknown)
        # Once, and never the toolkit's own 000 from an earlier harden this boot.
        case $was in
            0 | 00 | 000 | 0000 | unknown) ;;
            *) [ -n "$(state_get capture.file.mode.orig)" ] || state_put capture.file.mode.orig "$was" ;;
        esac
        if oyg_dry; then
            run chmod 000 "$CAPTURE_PATH"
            ok "capture: would chmod 000 $CAPTURE_PATH (now $was)"
        elif run chmod 000 "$CAPTURE_PATH" 2>/dev/null; then
            ok "capture: chmod 000 applied to $CAPTURE_PATH (was $was)"
        elif run chmod 0600 "$CAPTURE_PATH" 2>/dev/null; then
            ok "capture: chmod 0600 applied to $CAPTURE_PATH (was $was)"
        else
            warn "capture: chmod denied on $CAPTURE_PATH"
        fi
    fi
    strategy=chmod+watcher
    oyg_install_watcher capture "$OYG_ROOT/watch-capture.sh" "$CAPTURE_WATCHER" \
        || warn "capture: watcher install failed"
    state_put capture.watcher "$CAPTURE_WATCHER"
    oyg_watcher_start "$CAPTURE_WATCHER" || warn "capture: watcher did not start"
}

_capture_harden_vtcap() {
    if [ ! -e "$VTCAP_BIN" ]; then
        state_put capture.vtcap.mode.orig absent
        state_put capture.vtcap.neutralised absent
        return 0
    fi
    if ! oyg_dry && oyg_mounted "$VTCAP_BIN"; then
        ok "capture: vtCaptureTestSuite already bind-mounted (re-apply idempotent)"
        state_put capture.vtcap.neutralised bind
        state_put capture.vtcap.bind "$VTCAP_BIN"
        return 0
    fi

    # Only while unbound: through the bind, stat reads /dev/null's mode.
    was=$(oyg_mode "$VTCAP_BIN" unknown)
    [ -n "$(state_get capture.vtcap.mode.orig)" ] || state_put capture.vtcap.mode.orig "$was"
    if run mount --bind /dev/null "$VTCAP_BIN" 2>/dev/null; then
        if oyg_dry; then
            ok "capture: vtCaptureTestSuite would be bind-mounted to /dev/null (was mode $was)"
        else
            ok "capture: vtCaptureTestSuite bind-mounted to /dev/null (was mode $was)"
        fi
        state_put capture.vtcap.neutralised bind
        state_put capture.vtcap.bind "$VTCAP_BIN"
    elif [ -w "$VTCAP_BIN" ] && run chmod 000 "$VTCAP_BIN" 2>/dev/null; then
        ok "capture: vtCaptureTestSuite chmod 000 (was $was)"
        state_put capture.vtcap.neutralised chmod
    else
        err "capture: cannot neutralise $VTCAP_BIN (bind-mount failed and not writable)"
        state_put capture.vtcap.neutralised failed
    fi
}

mod_capture_harden() {
    require_root
    ensure_dirs
    _capture_harden_file
    _capture_harden_vtcap
    state_put capture.strategy "$strategy"
    state_put capture.applied 1
}

mod_capture_restore() {
    require_root
    # First, or it re-tightens the file within 3 s.
    oyg_watcher_stop "$CAPTURE_WATCHER"
    crc=0

    orig=$(state_get capture.file.mode.orig)
    # Older versions could record their own 000; LG's writer creates the
    # file 0644.
    case $orig in 0 | 00 | 000 | 0000) orig=644 ;; esac
    if [ -n "$orig" ] && [ "$orig" != "unknown" ] && _capture_is_file; then
        run chmod "$orig" "$CAPTURE_PATH" 2>/dev/null && ok "capture: $CAPTURE_PATH mode restored to $orig"
    fi
    if [ "$(state_get capture.strategy)" = "chattr-immutable" ] && _capture_is_file && have chattr; then
        run chattr -i "$CAPTURE_PATH" 2>/dev/null && ok "capture: immutable flag cleared"
    fi

    case $(state_get capture.vtcap.neutralised) in
        bind)
            bind_path=$(state_get capture.vtcap.bind)
            if [ -n "$bind_path" ] && oyg_mounted "$bind_path"; then
                if run umount "$bind_path" 2>/dev/null; then
                    ok "capture: vtCaptureTestSuite bind-mount umounted ($bind_path)"
                else
                    warn "capture: could not umount $bind_path — manual cleanup required"
                    crc=1
                fi
            fi
            ;;
        chmod)
            vtor=$(state_get capture.vtcap.mode.orig)
            case $vtor in
                '' | not-writable | absent) ;;
                *)
                    [ -e "$VTCAP_BIN" ] && run chmod "$vtor" "$VTCAP_BIN" 2>/dev/null \
                        && ok "capture: vtCaptureTestSuite mode restored to $vtor" ;;
            esac
            ;;
    esac

    for k in capture.strategy capture.file capture.file.missing_at_harden capture.file.mode.orig \
             capture.vtcap.mode.orig capture.vtcap.neutralised capture.vtcap.bind capture.watcher \
             capture.applied; do
        state_drop "$k"
    done
    return $crc
}

# _capture_status_file <strategy>
_capture_status_file() {
    if [ -L "$CAPTURE_PATH" ]; then
        print_status FAIL "capture: $CAPTURE_PATH is a symlink, not LG's capture file — left alone; something on the TV put it there"
    elif [ "$1" = "chattr-immutable" ] && [ -e "$CAPTURE_PATH" ]; then
        if lsattr "$CAPTURE_PATH" 2>/dev/null | awk '{print $1}' | grep -q 'i'; then
            print_status OK "capture: $CAPTURE_PATH is immutable (chattr +i)"
        else
            print_status PARTIAL "capture: immutable flag missing on $CAPTURE_PATH"
        fi
    elif [ -e "$CAPTURE_PATH" ]; then
        cur=$(oyg_mode "$CAPTURE_PATH" unknown)
        case $cur in
            0) print_status OK "capture: $CAPTURE_PATH mode 000 + watcher installed" ;;
            600) print_status OK "capture: $CAPTURE_PATH mode 0600 + watcher installed" ;;
            *) print_status PARTIAL "capture: $CAPTURE_PATH mode $cur (watcher should re-tighten)" ;;
        esac
    else
        print_status OK "capture: hardened (writer inactive); strategy=$1"
    fi
}

_capture_status_vtcap() {
    case $(state_get capture.vtcap.neutralised) in
        bind)
            if oyg_dry; then
                print_status OK "capture: vtCaptureTestSuite bind-mounted to /dev/null (dry-run)"
            elif oyg_mounted "$VTCAP_BIN"; then
                print_status OK "capture: vtCaptureTestSuite bind-mounted to /dev/null"
            else
                print_status PARTIAL "capture: vtCaptureTestSuite bind state lost (re-apply)"
            fi
            ;;
        chmod)
            cur=$(oyg_mode "$VTCAP_BIN" unknown)
            if [ "$cur" = "0" ] || [ "$cur" = "600" ]; then
                print_status OK "capture: vtCaptureTestSuite mode $cur"
            else
                print_status PARTIAL "capture: vtCaptureTestSuite mode $cur"
            fi
            ;;
        failed)
            print_status FAIL "capture: vtCaptureTestSuite could not be neutralised (bind-mount failed and not writable)"
            ;;
        absent) ;;
        *)
            if [ "$(state_get capture.vtcap.mode.orig)" = "not-writable" ]; then
                print_status N/A "capture: vtCaptureTestSuite not writable (vendor ro)"
            else
                print_status N/A "capture: vtCaptureTestSuite not hardened"
            fi
            ;;
    esac
}

mod_capture_status() {
    if [ "$(state_get capture.applied)" != "1" ]; then
        print_status N/A "capture: not hardened"
        if [ -e "$CAPTURE_PATH" ]; then
            cur=$(oyg_mode "$CAPTURE_PATH" unknown)
            print_status FAIL "capture: $CAPTURE_PATH is mode $cur (world-readable?)"
        fi
        return
    fi
    _capture_status_file "$(state_get capture.strategy)"
    if [ -e "$VTCAP_BIN" ]; then
        _capture_status_vtcap
    fi
}
