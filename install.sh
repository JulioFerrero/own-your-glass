#!/bin/sh
set -u

OYG_SRC=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OYG_DST=${OYG_DST:-/var/lib/own-your-glass}
INITD=${INITD:-/var/lib/webosbrew/init.d}
# run-parts skips file names that contain a dot.
INIT_HOOK="$INITD/oyg"
OYG_OTHER_APP=${OYG_OTHER_APP:-/media/developer/apps/usr/palm/applications/org.ownyourglass.app}
BOOT_MODULES="capture mic voice logs remoteone apps policy"

log()  { printf '[install] %s\n' "$*"; }
warn() { printf '[install] WARN %s\n' "$*" >&2; }
err()  { printf '[install] ERR  %s\n' "$*" >&2; }

require_root() {
    [ "$(id -u 2>/dev/null)" = "0" ] && return 0
    err "must be run as root on the device (or under sudo)"
    exit 1
}

# In a subshell: lib/common.sh would bring its umask 077 into the installed
# tree, and its own log functions.
require_supported() {
    why=$(. "$OYG_SRC/lib/common.sh" && { oyg_supported || printf '%s' "$OYG_UNSUPPORTED"; })
    [ -z "$why" ] && return 0
    err "$why — not installing"
    err "to undo an earlier install: sh $OYG_SRC/oyg restore"
    exit 1
}

# The fivefold3/own-your-glass rewrite (app org.ownyourglass.app) installs to
# the same folder, with state/ as a folder and its own boot hook.
other_oyg_present() {
    [ -e "$INITD/own-your-glass" ] || [ -d "$OYG_DST/toolkit" ] || [ -d "$OYG_DST/state" ] \
        || [ -d "$OYG_OTHER_APP" ]
}

require_no_other_oyg() {
    other_oyg_present || return 0
    err "the other \"Own Your Glass\" (org.ownyourglass.app, github.com/fivefold3/own-your-glass) is on this TV"
    err "it is a different toolkit that uses the same folder, $OYG_DST — not installing over it"
    err "undo and uninstall it from its own app first, then run this again"
    exit 1
}

require_dst_writable() {
    mkdir -p "$OYG_DST" 2>/dev/null && return 0
    err "cannot create $OYG_DST (is /var writable?)"
    exit 1
}

# copy <mode> <dir> <file>... — a glob that matched nothing is skipped.
copy() {
    _c_mode=$1 _c_dir=$2
    shift 2
    for _c_f in "$@"; do
        [ -f "$_c_f" ] || continue
        cp "$_c_f" "$_c_dir/" && chmod "$_c_mode" "$_c_dir/${_c_f##*/}"
    done
}

install_files() {
    log "installing files to $OYG_DST"
    for d in lib modules etc backup watchers scripts; do
        mkdir -p "$OYG_DST/$d"
    done
    copy 0755 "$OYG_DST" "$OYG_SRC/oyg" "$OYG_SRC/uninstall.sh"
    copy 0644 "$OYG_DST/lib" "$OYG_SRC/lib/common.sh"
    copy 0644 "$OYG_DST/modules" "$OYG_SRC"/modules/*.sh
    copy 0644 "$OYG_DST/etc" "$OYG_SRC"/etc/*.txt "$OYG_SRC"/etc/*.png
    for f in "$OYG_SRC"/scripts/*.sh "$OYG_SRC"/scripts/*.py "$OYG_SRC"/scripts/*.js; do
        case ${f##*/} in
            build-app.sh|refresh-blocklist.sh) rm -f "$OYG_DST/scripts/${f##*/}" ;;
            *) copy 0755 "$OYG_DST/scripts" "$f" ;;
        esac
    done
    prune lib
    prune modules
    prune scripts
    rm -f "$OYG_DST/etc/domains.txt"
    [ "$OYG_SRC" = "$OYG_DST" ] || rm -f "$OYG_DST/install.sh"
}

# What an earlier version installed and this one does not ship: oyg loads
# every file in modules/. A sink still running from a removed dnssink.py is
# swapped at its next restart.
prune() {
    for _p_f in "$OYG_DST/$1"/*; do
        [ -f "$_p_f" ] || continue
        [ -f "$OYG_SRC/$1/${_p_f##*/}" ] || rm -f "$_p_f"
    done
}

install_watcher_templates() {
    log "writing watcher templates"
    cat >"$OYG_DST/watch-capture.sh" <<'EOF'
#!/bin/sh
# The OLED depletion writer re-creates the file. A regular file only: any app
# can write to /tmp, and this root loop must not chmod what a symlink names.
while :; do
    if [ -f /tmp/capture.rgb ] && [ ! -L /tmp/capture.rgb ]; then
        chmod 000 /tmp/capture.rgb 2>/dev/null || chmod 0600 /tmp/capture.rgb 2>/dev/null
    fi
    sleep 3
done
EOF
    cat >"$OYG_DST/watch-logs.sh" <<'EOF'
#!/bin/sh
INTERVAL=${OYG_LOG_INTERVAL:-60}
while :; do
    [ -e /tmp/var/log/messages ] && : >/tmp/var/log/messages 2>/dev/null
    [ -e /tmp/app.voice.log ]      && : >/tmp/app.voice.log      2>/dev/null
    sleep "$INTERVAL"
done
EOF
    chmod 0755 "$OYG_DST/watch-capture.sh" "$OYG_DST/watch-logs.sh"
}

install_init_hook() {
    log "installing boot hook at $INIT_HOOK"
    if ! mkdir -p "$INITD" 2>/dev/null; then
        warn "$INITD does not exist and cannot be created; skipping boot hook"
        warn "you will need to re-apply hardening manually after each reboot"
        return 0
    fi
    {
        printf "#!/bin/sh\nOYG_DST='%s'\nBOOT_MODULES='%s'\n" "$OYG_DST" "$BOOT_MODULES"
        cat <<'EOF'
[ -x "$OYG_DST/oyg" ] || exit 0
OYG=$OYG_DST/oyg
STATE=$OYG_DST/state
BOOT_LOG=$OYG_DST/boot.log
SERVICES_STOPPED=$OYG_DST/services.stopped
SERVICES_KILL=$OYG_DST/services.kill
DEBLOAT_STOPPED=$OYG_DST/debloat.units.stopped
DEBLOAT_KILL=$OYG_DST/debloat.procs.kill

on() {
    grep -q "^$1=1" "$STATE" 2>/dev/null
}

route_up() {
    ip route show default 2>/dev/null | grep -q '^default'
}

# wait_route <secs> — leaves the seconds it waited in $waited.
wait_route() {
    waited=0
    until route_up; do
        [ "$waited" -lt "$1" ] || return 1
        sleep 1
        waited=$((waited + 1))
    done
}

# restop <list> <label> — /etc is read-only, so no systemctl mask: units are
# stopped on every boot. Upstart starts some jobs on late events
# (rest-boot-done): "was not running" is told apart, and a late pass runs.
restop() {
    [ -r "$1" ] || return 0
    while IFS= read -r svc; do
        case $svc in ''|\#*) continue ;; esac
        oyg_unit_present "$svc" || continue
        was=$(oyg_unit_query "$svc" is-active)
        if ! oyg_unit_stop "$svc" 2>/dev/null; then
            echo "[boot-hook] WARN: $2: could not stop $svc"
        elif [ "$was" = inactive ]; then
            echo "[boot-hook] $2: $svc was not running"
        else
            echo "[boot-hook] $2: stopped $svc"
        fi
    done <"$1"
}

# rekill <list> <label> — luna-launched services (iot-client) run under a
# one-shot unit that exits at once, so stopping the unit leaves them running.
rekill() {
    [ -r "$1" ] || return 0
    while IFS= read -r proc; do
        case $proc in ''|\#*) continue ;; esac
        pids=$(oyg_pids_named "$proc")
        if [ -z "$pids" ]; then
            echo "[boot-hook] $2: no such process: $proc"
            continue
        fi
        for p in $pids; do
            kill -TERM "$p" 2>/dev/null && echo "[boot-hook] $2: TERM $proc (pid $p)"
        done
        sleep 1
        for p in $(oyg_pids_named "$proc"); do
            kill -KILL "$p" 2>/dev/null && echo "[boot-hook] $2: KILL $proc (pid $p)"
        done
        left=$(oyg_pids_named "$proc" | tr '\n' ' ')
        [ -z "$left" ] || echo "[boot-hook] WARN: $2: $proc still running after TERM+KILL (pid ${left% })"
    done <"$1"
}

# Appended to, like the late passes: a main block still writing when they
# start would write over their lines.
: >"$BOOT_LOG"
{
    date '+%Y-%m-%dT%H:%M:%S boot-hook start'
    export OYG_ROOT="$OYG_DST"
    if [ -r "$OYG_DST/lib/common.sh" ]; then
        . "$OYG_DST/lib/common.sh"
    else
        # A broken install still stops and kills what the lists name.
        oyg_unit_present() { return 0; }
        oyg_unit_query() { echo unknown; }
        oyg_unit_stop() { systemctl stop "$1"; }
        oyg_pids_named() { pidof "$1" 2>/dev/null || pgrep -x -- "$1" 2>/dev/null; }
        oyg_mounted() { awk -v t="$1" '$5 == t { f = 1 } END { exit !f }' /proc/self/mountinfo; }
    fi

    # One hung module must not hold up the rest: one boot's log stopped after
    # policy and the sink never started. BusyBox before 1.30 only takes
    # 'timeout -t SECS'; given 'timeout 300' it runs a program called 300.
    T=""
    if timeout 1 true 2>/dev/null; then
        T="timeout 300"
    elif timeout -t 1 true 2>/dev/null; then
        T="timeout -t 300"
    fi

    # DNS first: while the other modules ran (~45 s), LG's servers filled the
    # home screen and pushed app installs. failclosed names only the sink;
    # dns.sh start (network module) rewrites resolv.conf and disarms the
    # auto-revert failclosed arms.
    if on network.applied && on network.dns_resolver; then
        sh "$OYG_DST/scripts/dns.sh" failclosed
    fi

    # Variant C: connmand must start with --nodnsproxy or its proxy takes
    # 127.0.0.1:53 from the sink, and the launcher bind does not survive a
    # reboot. The restart drops Wi-Fi for 7-27 s; resolv.conf is fail-closed
    # by then. dns.sh itself never restarts connmand (post-mortem in dns.sh).
    if [ "$(cat "$OYG_DST/dns.bind" 2>/dev/null)" = "127.0.0.1" ] \
        && on network.applied && on network.dns_resolver \
        && [ -x "$OYG_DST/connman.sh.patched" ] \
        && ! oyg_mounted /etc/systemd/system/scripts/connman.sh; then
        echo "[boot-hook] C: mounting patched connman launcher (-r)"
        mount --bind "$OYG_DST/connman.sh.patched" /etc/systemd/system/scripts/connman.sh \
            && systemctl daemon-reload \
            && systemctl restart connman
        wait_route 90
        echo "[boot-hook] C: connman restarted (network wait ${waited}s)"
        echo "[boot-hook] C: resolv.conf names: $(grep '^nameserver' /etc/resolv.conf | tr '\n' ' ')"
    fi

    # Not under timeout: dns.sh start leaves the resolver running in the
    # background.
    if ! wait_route 30; then
        echo "[boot-hook] WARN: no default route after 30s — network-dependent modules will be skipped"
    elif on network.applied; then
        export OYG_NETWORK_BLOCK=1
        on network.strict && export OYG_NETWORK_STRICT=1
        on network.ipblock && export OYG_NETWORK_IPBLOCK=1
        on network.dns_override && export OYG_DNS_OVERRIDE=1
        on network.dns_resolver && export OYG_DNS_RESOLVER=1
        on network.variant_c && export OYG_DNS_VARIANT_C=1
        "$OYG" harden --only network
    fi

    # Binds do not survive a reboot; LG rewrites <REGION>.json and re-accepts
    # consents on its own.
    for m in $BOOT_MODULES; do
        if ! on "$m.wanted"; then
            echo "[boot-hook] $m: not hardened — skipped"
            continue
        fi
        $T "$OYG" harden --only "$m" || echo "[boot-hook] WARN: $m failed or timed out"
    done

    # preloadmanager starts the home ~2 min after power-on, so it usually
    # reads the trimmed layout itself.
    if on launcher.applied; then
        export OYG_LAUNCHER=1
        $T "$OYG" harden --only launcher || echo "[boot-hook] WARN: launcher failed or timed out"
    fi

    restop "$SERVICES_STOPPED" services
    rekill "$SERVICES_KILL" services

    if on debloat.applied; then
        "$OYG" harden --only debloat
        # LG loads some apps after this hook is done (the Alexa overlay came
        # up 73 s into one boot).
        ( sleep 120; echo "[boot-hook] debloat: late pass for background apps"
          OYG_DEBLOAT_APPS_ONLY=1 "$OYG" harden --only debloat ) </dev/null >>"$BOOT_LOG" 2>&1 &
    fi
    restop "$DEBLOAT_STOPPED" debloat
    ( sleep "${OYG_HOOK_LATE_SECS:-120}"
      restop "$SERVICES_STOPPED" "services, late"
      restop "$DEBLOAT_STOPPED" "debloat, late" ) </dev/null >>"$BOOT_LOG" 2>&1 &
    rekill "$DEBLOAT_KILL" debloat

    # webOSbrew updates may re-extract these paths as 0777.
    if on perms.applied; then
        export OYG_AGGRESSIVE=1
        "$OYG" harden --only perms
    fi
    date '+%Y-%m-%dT%H:%M:%S boot-hook done'
} >>"$BOOT_LOG" 2>&1
EOF
    } >"$INIT_HOOK"
    chmod 0755 "$INIT_HOOK"
    log "boot hook installed at $INIT_HOOK (re-applies what is hardened and not undone: network first, then capture/mic/voice/logs/remoteone/apps/policy, launcher, services, debloat, perms)"
}

# Hardened before 0.8.12: no <module>.wanted keys yet, and <module>.applied=1
# means hardened and not undone.
migrate_wanted() {
    st="$OYG_DST/state"
    [ -r "$st" ] || return 0
    for m in $BOOT_MODULES; do
        grep -q "^$m.wanted=" "$st" && continue
        grep -q "^$m.applied=1" "$st" && printf '%s.wanted=1\n' "$m" >>"$st"
    done
    return 0
}

main() {
    require_root
    require_supported
    require_no_other_oyg
    require_dst_writable
    install_files
    migrate_wanted
    install_watcher_templates
    install_init_hook
    cat <<EOF

== install complete ==

Next steps on device:

  # 1. list available modules
  $OYG_DST/oyg list

  # 2. dry-run the safe modules
  $OYG_DST/oyg harden --dry-run

  # 3. apply the safe modules (services, capture, mic, logs, remoteone)
  #    NOTE: services uses 'stop + boot-enforce' (mask is impossible on
  #    this device because /etc is a read-only overlay).
  $OYG_DST/oyg harden

  # 4. opt-in risky modules
  OYG_AGGRESSIVE=1 $OYG_DST/oyg harden --only services
  OYG_AGGRESSIVE=1 $OYG_DST/oyg harden --only perms
  OYG_NETWORK_BLOCK=1 $OYG_DST/oyg harden --only network

  # 5. verify
  $OYG_DST/oyg verify

Boot hook: $INIT_HOOK
EOF
}

main "$@"
