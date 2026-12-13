OYG_MOD_LOGS=1

# Voice transcripts reach /tmp/var/log/messages and /tmp/app.voice.log in
# plain text before anything can stop them: clearing both every
# OYG_LOG_INTERVAL seconds only limits how long they stay (F5).

LOG_INTERVAL=$(oyg_option OYG_LOG_INTERVAL logs.interval)
LOG_INTERVAL=${LOG_INTERVAL:-60}
MSG_LOG=/tmp/var/log/messages
VOICE_LOG=/tmp/app.voice.log
LOGS_WATCHER="$OYG_ROOT/watch-logs.sh"

_mod_logs_size() {
    stat -c '%s' "$1" 2>/dev/null || stat -f '%z' "$1" 2>/dev/null
}

mod_logs_harden() {
    require_root
    ensure_dirs
    for f in "$MSG_LOG" "$VOICE_LOG"; do
        if [ ! -e "$f" ]; then
            warn "logs: $f not present yet"
            continue
        fi
        sz=$(_mod_logs_size "$f")
        warn "logs: $f exists (size=${sz:-unknown}) — clearing now + periodically"
        if oyg_dry; then
            printf 'DRY-RUN: truncate %s\n' "$f"
        else
            : >"$f" 2>/dev/null || warn "logs: cannot truncate $f"
        fi
    done

    oyg_install_watcher logs "$OYG_ROOT/watch-logs.sh" "$LOGS_WATCHER" \
        || warn "logs: watcher install failed"
    state_put logs.watcher "$LOGS_WATCHER"
    state_put logs.interval "$LOG_INTERVAL"
    state_put logs.applied 1
    OYG_LOG_INTERVAL=$LOG_INTERVAL
    export OYG_LOG_INTERVAL
    oyg_watcher_start "$LOGS_WATCHER" || warn "logs: watcher did not start"
    warn "logs: this is DAMAGE LIMITATION — transcription happens before we can intervene"
}

mod_logs_restore() {
    oyg_watcher_stop "$LOGS_WATCHER"
    state_drop logs.watcher
    state_drop logs.interval
    state_drop logs.applied
}

mod_logs_status() {
    if [ "$(state_get logs.applied)" != "1" ]; then
        print_status N/A "logs: not hardened"
    else
        watcher=$(state_get logs.watcher)
        if [ -x "$watcher" ]; then
            print_status OK "logs: watcher installed ($watcher), every $(state_get logs.interval)s"
        else
            print_status PARTIAL "logs: watcher not executable"
        fi
    fi

    for f in "$MSG_LOG" "$VOICE_LOG"; do
        if [ ! -e "$f" ]; then
            print_status N/A "logs: $f absent"
            continue
        fi
        sz=$(_mod_logs_size "$f")
        if [ "${sz:-0}" = "0" ]; then
            print_status OK "logs: $f present, size=0 (freshly cleared)"
        else
            print_status PARTIAL "logs: $f present, size=$sz (between clears — residual transcript possible)"
        fi
    done
}
