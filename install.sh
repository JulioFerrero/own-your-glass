#!/bin/sh
# install.sh — install own-your-glass onto a rooted LG webOS TV.
#
# Layout on device:
#   /var/lib/own-your-glass/         tool root (state, backups, log, watchers)
#   /var/lib/webosbrew/init.d/oyg    boot hook (executed by run-parts)
#
# Idempotent: re-running re-installs files but does not re-apply hardening.
# Use `oyg harden` after install to actually harden.

set -u

OYG_SRC=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OYG_DST=${OYG_DST:-/var/lib/own-your-glass}
INITD=${INITD:-/var/lib/webosbrew/init.d}
INIT_HOOK="$INITD/oyg"

log()  { printf '[install] %s\n' "$*"; }
warn() { printf '[install] WARN %s\n' "$*" >&2; }
err()  { printf '[install] ERR  %s\n' "$*" >&2; }
have() { type "$1" >/dev/null 2>&1; }

require_root() {
    if [ "$(id -u 2>/dev/null)" != "0" ]; then
        err "must be run as root on the device (or under sudo)"
        exit 1
    fi
}

# Firmware the toolkit has not been run on is refused (oyg_supported in
# lib/common.sh). A TV hardened before this check can still undo it with
# 'sh <this dir>/oyg restore'.
require_supported() {
    why=$(. "$OYG_SRC/lib/common.sh" && { oyg_supported || printf '%s' "$OYG_UNSUPPORTED"; })
    [ -z "$why" ] && return 0
    err "$why — not installing"
    err "to undo an earlier install: sh $OYG_SRC/oyg restore"
    exit 1
}

# other_oyg_present — true when the other project named Own Your Glass
# (github.com/fivefold3/own-your-glass, app org.ownyourglass.app) is on this
# TV. It is a separate toolkit that installs to the same folder, keeps a
# state folder where this one keeps a state file, and has its own boot hook:
# the two would overwrite each other's state, backups and logs.
OYG_OTHER_APP=${OYG_OTHER_APP:-/media/developer/apps/usr/palm/applications/org.ownyourglass.app}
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
    if ! mkdir -p "$OYG_DST" 2>/dev/null; then
        err "cannot create $OYG_DST (is /var writable?)"
        exit 1
    fi
}

install_files() {
    log "installing files to $OYG_DST"
    mkdir -p "$OYG_DST/lib" "$OYG_DST/modules" "$OYG_DST/etc" "$OYG_DST/backup" "$OYG_DST/watchers" "$OYG_DST/scripts"
    cp "$OYG_SRC/oyg" "$OYG_DST/oyg"
    # On the TV too, so it can take itself off without the source tree.
    cp "$OYG_SRC/uninstall.sh" "$OYG_DST/uninstall.sh"
    cp "$OYG_SRC/lib/common.sh" "$OYG_DST/lib/common.sh"
    # Replaced by dnssink.js in 0.8.12 (a sink still running from it is
    # left alone and swapped at its next restart).
    rm -f "$OYG_DST/scripts/dnssink.py"
    for f in "$OYG_SRC/modules"/*.sh; do
        [ -f "$f" ] || continue
        cp "$f" "$OYG_DST/modules/$(basename "$f")"
    done
    for f in "$OYG_SRC/etc"/*.txt "$OYG_SRC/etc"/*.png; do
        [ -f "$f" ] || continue
        cp "$f" "$OYG_DST/etc/$(basename "$f")"
    done
    # scripts/ — operator tools that must be runnable from the device
    # (sniffer, DNS sinkhole resolver + wrapper + watchdog). Off-device
    # tools (workstation-only) are excluded so the TV copy stays lean.
    for f in "$OYG_SRC"/scripts/*.sh "$OYG_SRC"/scripts/*.py "$OYG_SRC"/scripts/*.js; do
        [ -f "$f" ] || continue
        case "$(basename "$f")" in
            build-app.sh|refresh-blocklist.sh) continue ;;
        esac
        cp "$f" "$OYG_DST/scripts/$(basename "$f")"
    done
    chmod 0755 "$OYG_DST/oyg" "$OYG_DST/uninstall.sh"
    chmod 0644 "$OYG_DST/lib/common.sh" 2>/dev/null || true
    for f in "$OYG_DST/etc"/*.txt "$OYG_DST/etc"/*.png; do
        [ -f "$f" ] || continue
        chmod 0644 "$f"
    done
    for f in "$OYG_DST/modules"/*.sh; do
        [ -f "$f" ] || continue
        chmod 0644 "$f"
    done
    for f in "$OYG_DST/scripts"/*.sh; do
        [ -f "$f" ] || continue
        chmod 0755 "$f"
    done
    for f in "$OYG_DST/scripts"/*.py "$OYG_DST/scripts"/*.js; do
        [ -f "$f" ] || continue
        chmod 0755 "$f"
    done
}

install_watcher_templates() {
    log "writing watcher templates"
    cat >"$OYG_DST/watch-capture.sh" <<'EOF'
#!/bin/sh
# watch-capture.sh — re-tighten /tmp/capture.rgb every loop.
# Re-applies the mode because the OLED depletion writer re-creates the file.
# A regular file only: every app can write to /tmp, and a symlink left at
# this name would make this root loop chmod whatever it points to.
while :; do
    if [ -f /tmp/capture.rgb ] && [ ! -L /tmp/capture.rgb ]; then
        chmod 000 /tmp/capture.rgb 2>/dev/null || chmod 0600 /tmp/capture.rgb 2>/dev/null
    fi
    sleep 3
done
EOF
    chmod 0755 "$OYG_DST/watch-capture.sh"

    cat >"$OYG_DST/watch-logs.sh" <<EOF
#!/bin/sh
# watch-logs.sh — periodic clear of plaintext logs.
# Interval: \${OYG_LOG_INTERVAL:-60}s
INTERVAL=\${OYG_LOG_INTERVAL:-60}
while :; do
    [ -e /tmp/var/log/messages ] && : >/tmp/var/log/messages 2>/dev/null
    [ -e /tmp/app.voice.log ]      && : >/tmp/app.voice.log      2>/dev/null
    sleep "\$INTERVAL"
done
EOF
    chmod 0755 "$OYG_DST/watch-logs.sh"
}

install_init_hook() {
    log "installing boot hook at $INIT_HOOK"
    if [ ! -d "$INITD" ]; then
        if ! mkdir -p "$INITD" 2>/dev/null; then
            warn "$INITD does not exist and cannot be created; skipping boot hook"
            warn "you will need to re-apply hardening manually after each reboot"
            return 0
        fi
    fi
    cat >"$INIT_HOOK" <<EOF
#!/bin/sh
# oyg boot hook — re-apply enabled hardening on every boot.
# Generated by own-your-glass/install.sh.
# Filename MUST NOT contain a dot — run-parts ignores dotfiles.
[ -x "$OYG_DST/oyg" ] || exit 0
BOOT_LOG=$OYG_DST/boot.log
STATE=$OYG_DST/state
STOPPED_LIST=$OYG_DST/services.stopped
KILL_LIST=$OYG_DST/services.kill
DEBLOAT_STOPPED_LIST=$OYG_DST/debloat.units.stopped
DEBLOAT_KILL_LIST=$OYG_DST/debloat.procs.kill
{
    date '+%Y-%m-%dT%H:%M:%S boot-hook start'
    # Bound each module so one that hangs cannot hold up the rest of the
    # hook (one boot's log stopped after policy and the sink never started).
    # BusyBox before 1.30 only takes 'timeout -t SECS'; given 'timeout 300'
    # it tries to run a program called 300 and no module runs at all.
    T=""
    if timeout 1 true 2>/dev/null; then
        T="timeout 300"
    elif timeout -t 1 true 2>/dev/null; then
        T="timeout -t 300"
    fi

    # DNS first. Every other module used to run before the sink came up, and
    # in that gap (~45 s) LG's servers filled the home screen and pushed app
    # installs. From here resolv.conf names only the sink (fail-closed);
    # dns.sh start, run by the network module below, rewrites it (the same
    # content unless OYG_DNS_FALLBACK=1) and disarms the auto-revert that
    # failclosed armed.
    if [ -r "\$STATE" ] && grep -q '^network.applied=1' "\$STATE" \\
        && grep -q '^network.dns_resolver=1' "\$STATE"; then
        sh $OYG_DST/scripts/dns.sh failclosed
    fi

    # Variant C persistence: connmand must come up with --nodnsproxy or its
    # proxy re-takes 127.0.0.1:53 and the sink cannot bind. The launcher
    # bind-mount does not survive reboot, so re-apply it here. The restart
    # drops Wi-Fi for 7-27 s; with resolv.conf already fail-closed, nothing
    # resolves through ConnMan in the meantime.
    # Only while the sink is wanted: dns.sh stop (Undo, DNS off, Restore
    # network) records network.dns_resolver=0 and removes dns.bind.
    if [ "\$(cat $OYG_DST/dns.bind 2>/dev/null)" = "127.0.0.1" ] \\
        && grep -q '^network.applied=1' "\$STATE" 2>/dev/null \\
        && grep -q '^network.dns_resolver=1' "\$STATE" 2>/dev/null \\
        && [ -x $OYG_DST/connman.sh.patched ] \\
        && ! awk '\$5=="/etc/systemd/system/scripts/connman.sh"{f=1} END{exit !f}' /proc/self/mountinfo; then
        echo "[boot-hook] C: mounting patched connman launcher (-r)"
        mount --bind $OYG_DST/connman.sh.patched /etc/systemd/system/scripts/connman.sh \\
            && systemctl daemon-reload \\
            && systemctl restart connman
        n=0
        while [ \$n -lt 90 ]; do
            ip route show default 2>/dev/null | grep -q '^default' && break
            sleep 1; n=\$((n + 1))
        done
        echo "[boot-hook] C: connman restarted (network wait \${n}s)"
        echo "[boot-hook] C: resolv.conf names: \$(grep '^nameserver' /etc/resolv.conf | tr '\n' ' ')"
    fi

    # Wait briefly for the network to come up. The /etc/hosts bind-mount
    # and any ip-route work need a routable interface.
    waited=0
    while [ \$waited -lt 30 ]; do
        if ip route show default 2>/dev/null | grep -q '^default'; then
            break
        fi
        sleep 1
        waited=\$((waited + 1))
    done
    net_up=0
    if ip route show default 2>/dev/null | grep -q '^default'; then
        net_up=1
    else
        echo "[boot-hook] WARN: no default route after 30s — network-dependent modules will be skipped"
    fi

    # Network re-apply: only when (a) the user previously hardened the
    # network module (state has network.applied=1), AND (b) the network is
    # up. We re-derive the opt-in flags from state so we don't need them in
    # the boot environment. Not wrapped in timeout: dns.sh start leaves the
    # resolver running in the background.
    if [ "\$net_up" = "1" ] && [ -r "\$STATE" ] \\
        && grep -q '^network.applied=1' "\$STATE"; then
        # The state file records which risky sub-flags the user enabled.
        # We export them so the network module's harden entry point will
        # accept the request at boot.
        export OYG_NETWORK_BLOCK=1
        if grep -q '^network.strict=1' "\$STATE"; then
            export OYG_NETWORK_STRICT=1
        fi
        if grep -q '^network.ipblock=1' "\$STATE"; then
            export OYG_NETWORK_IPBLOCK=1
        fi
        if grep -q '^network.dns_override=1' "\$STATE"; then
            export OYG_DNS_OVERRIDE=1
        fi
        if grep -q '^network.dns_resolver=1' "\$STATE"; then
            export OYG_DNS_RESOLVER=1
        fi
        if grep -q '^network.variant_c=1' "\$STATE"; then
            export OYG_DNS_VARIANT_C=1
        fi
        $OYG_DST/oyg harden --only network
        # The network module's layer 4 (dns.sh start) is idempotent: it
        # brings the resolver up FIRST and only then points resolv.conf at
        # it, and it disarms the auto-revert timer on success. This hook
        # restarts connmand only for Variant C above; dns.sh itself NEVER
        # signals, reloads or restarts it (see the post-mortem in
        # scripts/dns.sh).
    fi

    # Re-apply capture (this re-establishes the bind-mount on
    # /usr/bin/vtCaptureTestSuite, which does NOT survive a reboot, and
    # re-tightens /tmp/capture.rgb via the watcher), mic (re-binds
    # /dev/null over every ALSA capture PCM node — also does NOT survive
    # a reboot), voice (re-binds /dev/null over the Magic Remote mic
    # pipeline binaries — also does NOT survive a reboot; /dev/hidraw0
    # is deliberately untouched because the mic button rides the same
    # HID channel as every other remote button), logs, remoteone,
    # apps (re-merges the curated blocklist — the application manager
    # may rewrite its <REGION>.json list on its own, so we
    # have to re-add our entries on every boot), and policy
    # (re-declines LG consents because the system silently re-accepts
    # them when related components update; re-touches the webOSbrew
    # update-blocker flag because touch is idempotent and the file does
    # not survive a firmware reset).
    # Each only while wanted: 'oyg harden' records <module>.wanted=1 and
    # 'oyg restore' (Undo hardening) drops it, so an undone module stays
    # undone after a reboot.
    for m in capture mic voice logs remoteone apps policy; do
        if ! grep -q "^\$m.wanted=1" "\$STATE" 2>/dev/null; then
            echo "[boot-hook] \$m: not hardened — skipped"
            continue
        fi
        \$T $OYG_DST/oyg harden --only "\$m" || echo "[boot-hook] WARN: \$m failed or timed out"
    done

    # Launcher re-apply: only when the user previously hardened it (state has
    # launcher.applied=1). Settings and hidden apps persist on their own, but
    # LG keeps pushing apps and the home.xml bind-mount does not survive a
    # reboot. The home usually has not started yet at this point
    # (preloadmanager starts it ~2 min after power-on), so it reads the
    # trimmed layout itself; the module checks that in the background.
    # The trim itself comes from state (launcher.trim) inside the module.
    if [ -r "\$STATE" ] && grep -q '^launcher.applied=1' "\$STATE"; then
        export OYG_LAUNCHER=1
        \$T $OYG_DST/oyg harden --only launcher || echo "[boot-hook] WARN: launcher failed or timed out"
    fi

    # Enforce previously-stopped services. systemctl mask is impossible
    # on this device (read-only /etc), so the model is "stop now + stop
    # on every boot". The harden run above re-populates the list, so we
    # read it here and re-stop each entry, through systemd (webOS 10) or
    # upstart (webOS 4) via oyg_unit_stop. Tolerant of services that are
    # already inactive and of a missing file (nothing to enforce).
    # Without lib/common.sh (a broken install) the rest of the hook still
    # runs, with systemctl as before.
    OYG_ROOT=$OYG_DST
    if [ -r $OYG_DST/lib/common.sh ]; then
        . $OYG_DST/lib/common.sh
    else
        oyg_unit_stop() { systemctl stop "\$1"; }
        oyg_unit_query() { echo unknown; }
        oyg_unit_present() { return 0; }
    fi
    # restop <list> <label> — stop each unit in <list>. Upstart starts some
    # jobs on late events (rest-boot-done), so "was not running" is told
    # apart from "stopped" and a late pass below stops them again.
    restop() {
        [ -r "\$1" ] || return 0
        while IFS= read -r svc; do
            case "\$svc" in
                ''|\#*) continue ;;
            esac
            # The list names every target; skip the ones this TV lacks.
            oyg_unit_present "\$svc" || continue
            was=\$(oyg_unit_query "\$svc" is-active)
            if ! oyg_unit_stop "\$svc" 2>/dev/null; then
                echo "[boot-hook] WARN: \$2: could not stop \$svc"
            elif [ "\$was" = inactive ]; then
                echo "[boot-hook] \$2: \$svc was not running"
            else
                echo "[boot-hook] \$2: stopped \$svc"
            fi
        done <"\$1"
    }
    restop "\$STOPPED_LIST" services

    # Kill previously-recorded process names. REQUIRED for luna-launched
    # services (e.g. iot-client) whose systemd unit is only a one-shot
    # wrapper that exits 0 immediately — systemctl stop is a no-op on
    # the running process. ls-hubd may respawn them on demand; this is
    # best-effort control, not a permanent disable. Tolerant of a missing
    # file (nothing to enforce) and of a process that isn't running.
    if [ -r "\$KILL_LIST" ]; then
        while IFS= read -r proc; do
            [ -z "\$proc" ] && continue
            case "\$proc" in
                \#*) continue ;;
            esac
            pids=\$(pidof "\$proc" 2>/dev/null) || pids=\$(pgrep -x -- "\$proc" 2>/dev/null) || pids=""
            if [ -z "\$pids" ]; then
                echo "[boot-hook] no such process: \$proc"
                continue
            fi
            for p in \$pids; do
                kill -TERM "\$p" 2>/dev/null && echo "[boot-hook] TERM \$proc (pid \$p)"
            done
            sleep 1
            survivors=\$(pidof "\$proc" 2>/dev/null) || survivors=\$(pgrep -x -- "\$proc" 2>/dev/null) || survivors=""
            for p in \$survivors; do
                kill -KILL "\$p" 2>/dev/null && echo "[boot-hook] KILL \$proc (pid \$p)"
            done
            remaining=\$(pidof "\$proc" 2>/dev/null) || remaining=\$(pgrep -x -- "\$proc" 2>/dev/null) || remaining=""
            if [ -n "\$remaining" ]; then
                echo "[boot-hook] WARN: \$proc still running after TERM+KILL (pid \$remaining)"
            fi
        done <"\$KILL_LIST"
    fi

    # Debloat re-apply: only when the user previously hardened the debloat
    # module (state has debloat.applied=1). Unlike the network module,
    # this does NOT depend on the network being up — debloat is purely
    # local process + bind-mount work. Gated on state rather than run on
    # every boot so that 'oyg restore' (Undo hardening) stays undone after a
    # reboot. We also re-enforce the persisted debloat.units.stopped + debloat.procs.kill
    # lists using the same TERM/KILL pattern as services, so any process
    # that the system respawned since boot is killed again.
    if [ -r "\$STATE" ] && grep -q '^debloat.applied=1' "\$STATE"; then
        $OYG_DST/oyg harden --only debloat
        # LG loads some apps after this hook is done (the Alexa overlay came
        # up 73 s into one boot), so the background-app pass runs once more.
        ( sleep 120; echo "[boot-hook] debloat: late pass for background apps"
          OYG_DEBLOAT_APPS_ONLY=1 $OYG_DST/oyg harden --only debloat ) </dev/null >>\$BOOT_LOG 2>&1 &
    fi
    restop "\$DEBLOAT_STOPPED_LIST" debloat
    # Once boot has settled. Undo deletes both lists, so after an Undo this
    # stops nothing.
    ( sleep \${OYG_HOOK_LATE_SECS:-120}
      restop "\$STOPPED_LIST" "services, late"
      restop "\$DEBLOAT_STOPPED_LIST" "debloat, late" ) </dev/null >>\$BOOT_LOG 2>&1 &
    if [ -r "\$DEBLOAT_KILL_LIST" ]; then
        while IFS= read -r proc; do
            [ -z "\$proc" ] && continue
            case "\$proc" in
                \#*) continue ;;
            esac
            pids=\$(pidof "\$proc" 2>/dev/null) || pids=\$(pgrep -x -- "\$proc" 2>/dev/null) || pids=""
            if [ -z "\$pids" ]; then
                echo "[boot-hook] debloat: no such process: \$proc"
                continue
            fi
            for p in \$pids; do
                kill -TERM "\$p" 2>/dev/null && echo "[boot-hook] debloat TERM \$proc (pid \$p)"
            done
            sleep 1
            survivors=\$(pidof "\$proc" 2>/dev/null) || survivors=\$(pgrep -x -- "\$proc" 2>/dev/null) || survivors=""
            for p in \$survivors; do
                kill -KILL "\$p" 2>/dev/null && echo "[boot-hook] debloat KILL \$proc (pid \$p)"
            done
            remaining=\$(pidof "\$proc" 2>/dev/null) || remaining=\$(pgrep -x -- "\$proc" 2>/dev/null) || remaining=""
            if [ -n "\$remaining" ]; then
                echo "[boot-hook] WARN: debloat \$proc still running after TERM+KILL (pid \$remaining)"
            fi
        done <"\$DEBLOAT_KILL_LIST"
    fi

    # Perms re-apply: only when the user previously hardened the perms
    # module (state has perms.applied=1). perms is purely local — it
    # chmods vendor + webOSbrew code paths — so it does NOT depend on
    # the network being up. We re-export OYG_AGGRESSIVE=1 from state so
    # the perms module's harden entry point will accept the request at
    # boot (the module refuses without the flag because changing vendor
    # + webOSbrew paths is invasive). webOSbrew updates may re-extract
    # these paths in mode 0777 between boots, so the chmod needs to be
    # re-applied every boot — which is why this lives in the hook.
    # Operator flow: run 'OYG_AGGRESSIVE=1 oyg harden --only perms'
    # after install; that sets perms.applied=1 and the installer does
    # NOT run it for them.
    if [ -r "\$STATE" ] && grep -q '^perms.applied=1' "\$STATE"; then
        export OYG_AGGRESSIVE=1
        $OYG_DST/oyg harden --only perms
    fi
    date '+%Y-%m-%dT%H:%M:%S boot-hook done'
} >\$BOOT_LOG 2>&1
EOF
    chmod 0755 "$INIT_HOOK"
    log "boot hook installed at $INIT_HOOK (re-applies what is hardened and not undone: network first, then capture/mic/voice/logs/remoteone/apps/policy, services, launcher, debloat, perms)"
}

# migrate_wanted — TVs hardened by a version before 0.8.12 have no
# <module>.wanted keys, which the boot hook now needs. A module whose
# <module>.applied=1 is still recorded was hardened and not undone.
migrate_wanted() {
    st="$OYG_DST/state"
    [ -r "$st" ] || return 0
    for m in capture mic voice logs remoteone apps policy; do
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
