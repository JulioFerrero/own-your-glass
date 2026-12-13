#!/bin/sh
set -u

OYG_DST=${OYG_DST:-/var/lib/own-your-glass}
INIT_HOOK=${INIT_HOOK:-/var/lib/webosbrew/init.d/oyg}
OYG_OTHER_APP=${OYG_OTHER_APP:-/media/developer/apps/usr/palm/applications/org.ownyourglass.app}

log()  { printf '[uninstall] %s\n' "$*"; }
warn() { printf '[uninstall] WARN %s\n' "$*" >&2; }
err()  { printf '[uninstall] ERR  %s\n' "$*" >&2; }

require_root() {
    [ "$(id -u 2>/dev/null)" = "0" ] && return 0
    err "must be run as root on the device (or under sudo)"
    exit 1
}

# The BusyBox 1.24.1 that OpenEmbedded built for webOS 4 has no pkill.
kill_matching() {
    if type pkill >/dev/null 2>&1; then
        pkill -f "$1" 2>/dev/null
        return 0
    fi
    for d in /proc/[0-9]*; do
        [ "${d#/proc/}" = "$$" ] && continue
        tr '\0' ' ' <"$d/cmdline" 2>/dev/null | grep -qF -- "$1" && kill -TERM "${d#/proc/}" 2>/dev/null
    done
    return 0
}

stop_watchers() {
    log "asking any running watchers to exit"
    for w in watch-capture.sh watch-logs.sh scripts/watch-wake.sh watchers; do
        kill_matching "$OYG_DST/$w"
    done
}

# No opt-in flags needed: restore only puts back what harden recorded.
restore_hardening() {
    if [ ! -x "$OYG_DST/oyg" ]; then
        warn "oyg binary missing at $OYG_DST/oyg — skipping restore"
        return 0
    fi
    log "restoring prior state"
    "$OYG_DST/oyg" restore && return 0
    warn "one or more modules could not be restored (see above)"
    return 1
}

remove_init_hook() {
    log "removing boot hook"
    if [ ! -e "$INIT_HOOK" ]; then
        log "no boot hook present"
    elif rm -f "$INIT_HOOK"; then
        log "removed $INIT_HOOK"
    else
        warn "could not remove $INIT_HOOK"
    fi
}

# The fivefold3/own-your-glass rewrite (app org.ownyourglass.app) installs to
# the same folder, with state/ as a folder and its own boot hook.
other_oyg_present() {
    [ -e "${INIT_HOOK%/*}/own-your-glass" ] || [ -d "$OYG_DST/toolkit" ] || [ -d "$OYG_DST/state" ] \
        || [ -d "$OYG_OTHER_APP" ]
}

remove_tool_tree() {
    if other_oyg_present; then
        warn "the other \"Own Your Glass\" (org.ownyourglass.app) uses $OYG_DST too — the folder is kept"
        warn "this toolkit's boot hook is gone and its changes are undone; its files stay until you remove that app"
        return 0
    fi
    log "removing $OYG_DST"
    if [ -d "$OYG_DST" ]; then
        rm -rf "$OYG_DST" || warn "could not fully remove $OYG_DST"
    else
        log "no tool tree present"
    fi
    for f in /var/lib/own-your-glass/services.stopped /var/lib/own-your-glass/services.kill; do
        [ -e "$f" ] || continue
        if rm -f "$f"; then
            log "removed $f"
        else
            warn "could not remove $f"
        fi
    done
}

main() {
    require_root
    stop_watchers
    if restore_hardening; then
        remove_init_hook
        remove_tool_tree
        log "uninstall complete"
        return 0
    fi
    # The backups are the only way back to what the TV had: they stay, and the
    # boot hook goes so nothing is re-applied.
    remove_init_hook
    err "uninstall stopped: $OYG_DST is kept, with the backups and state the failed restores need"
    err "fix what the warnings name, or reboot, then run 'sh $OYG_DST/uninstall.sh' again"
    exit 1
}

main "$@"
