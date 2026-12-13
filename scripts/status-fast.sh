#!/bin/sh
# The app polls this, so no systemctl: stacked `oyg status` calls once left
# 274 orphans, and systemctl went from 0.02 s to ~88 s per call.

OYG_ROOT=/var/lib/own-your-glass
. "$(dirname -- "$0")/../lib/common.sh"

header() { printf '%s|HEADER|%s\n' "$1" "$2"; }

header SYSTEM "System"
[ -x "$OYG_ROOT/oyg" ] \
    || printf 'SYSTEM|NA|own-your-glass is not installed yet; Apply hardening installs it\n'
if ! OYG_FORCE_UNSUPPORTED=0 oyg_supported 2>/dev/null; then
    if [ -e "$OYG_ALLOW_UNSUPPORTED" ]; then
        printf 'SYSTEM|WARN|testing mode: %s, and Apply hardening runs anyway\n' "$OYG_UNSUPPORTED"
    else
        printf 'SYSTEM|WARN|%s: Apply hardening will refuse here (Undo still works)\n' "$OYG_UNSUPPORTED"
    fi
fi
printf 'SYSTEM|OK|load %s\n' "$(cut -d' ' -f1-3 /proc/loadavg | tr ' ' ',')"
mnt=$(wc -l </proc/mounts 2>/dev/null)
printf 'SYSTEM|OK|%s mounts (binds propagate into the 7 app jails)\n' "${mnt:-?}"
printf 'SYSTEM|OK|uptime %s\n' "$(cut -d. -f1 /proc/uptime | awk '{printf "%dh%02dm", $1/3600, ($1%3600)/60}')"

header NETWORK "Network blocking"
if oyg_mounted /etc/hosts; then
    printf 'NETWORK|OK|/etc/hosts sinkhole bind-mounted (%s entries)\n' \
        "$(awk 'NF>=2 && $1 ~ /^(0\.0\.0\.0|::1)$/' /etc/hosts 2>/dev/null | wc -l)"
else
    printf 'NETWORK|FAIL|/etc/hosts is NOT bind-mounted\n'
fi
bh=$(ip route show 2>/dev/null | grep -c blackhole)
[ "$bh" -gt 0 ] \
    && printf 'NETWORK|OK|%s blackhole route(s) for hardcoded resolvers\n' "$bh" \
    || printf 'NETWORK|WARN|no blackhole routes\n'
printf 'NETWORK|NA|DoH/443 + DoT/853 cannot be blocked on-device (no netfilter)\n'

header DNS "DNS sinkhole"
pid=$(cat "$OYG_ROOT/dns.pid" 2>/dev/null)
grep -q dnssink "/proc/${pid:-0}/cmdline" 2>/dev/null || pid=""
bind=$(oyg_dns_bind)
if [ -n "$pid" ]; then
    printf 'DNS|OK|resolver running (pid %s) on %s:53\n' "$pid" "$bind"
else
    printf 'DNS|FAIL|resolver not running\n'
fi
if oyg_mounted /etc/resolv.conf || oyg_mounted /var/lib/misc/resolv.conf; then
    printf 'DNS|OK|query path redirected (resolv.conf override mounted)\n'
    if [ "$(grep -c '^nameserver' /etc/resolv.conf 2>/dev/null)" = "1" ]; then
        printf 'DNS|OK|resolv.conf lists only the sink\n'
    else
        printf 'DNS|WARN|resolv.conf also lists the upstream — apps that query every server bypass the sink\n'
    fi
else
    printf 'DNS|WARN|no resolv.conf override — DNS bypasses the sink\n'
fi
up=$(state_get dns.upstream)
printf 'DNS|OK|upstream %s\n' "${up:-<unknown>}"
if [ -r "$OYG_ROOT/dns-audit.log" ]; then
    printf 'DNS|OK|%s names blocked so far\n' "$(wc -l < "$OYG_ROOT/dns-audit.log")"
fi
if left=$(oyg_store_window_left); then
    printf 'DNS|WARN|LG store open for %s more min (closes by itself)\n' "$left"
fi

header MICS "Microphones"
n=$(awk '$5 ~ /pcmC[01]D[0-9]*c/ { n++ } END { print n + 0 }' /proc/self/mountinfo 2>/dev/null)
caps=0
for f in /dev/snd/pcmC*c; do [ -e "$f" ] && caps=$((caps + 1)); done
if [ "$caps" -eq 0 ] && [ -d /dev/snd ]; then
    printf "MICS|NA|no built-in microphone (the remote's mic: see Voice)\n"
elif [ "$n" -gt 0 ]; then
    printf 'MICS|OK|%s capture endpoint(s) neutralised (/dev/null)\n' "$n"
else
    printf 'MICS|FAIL|no capture endpoints are bound\n'
fi

header VOICE "Voice / transcription"
nv=0
for b in /usr/sbin/voiceinput /usr/sbin/voiceinput_hidraw /usr/sbin/voiceconductor; do
    oyg_mounted "$b" && nv=$((nv + 1))
done
vrun=""
for p in voiceinput voiceinput_hidraw voiceconductor; do
    [ -n "$(oyg_pids_named "$p")" ] && vrun="$vrun $p"
done
if [ -n "$vrun" ]; then
    printf 'VOICE|FAIL|still running:%s\n' "$vrun"
elif [ "$nv" -ge 3 ]; then
    printf 'VOICE|OK|%s voice binaries neutralised\n' "$nv"
else
    printf 'VOICE|WARN|only %s of 3 voice binaries are bound\n' "$nv"
fi

# The lists below are read from the installed modules, so they cannot drift.
header DEBLOAT "Debloat"
debloat_spec() {
    sed -n "/^$1='/,/^'/p" "$OYG_ROOT/modules/debloat.sh" 2>/dev/null
}
# cmd: entries (familycare) are left out: only the module's argv scan finds them.
debloat_procs() {
    debloat_spec DEBLOAT_UNITS_SPEC | grep '|' | cut -d'|' -f3
    debloat_spec DEBLOAT_BINARIES_SPEC | awk -F'|' '/^\// {
        p = $2; if (p == "") { p = $1; sub(/.*\//, "", p) }
        if (p !~ /^cmd:/) print p }'
}
nb=0; nt=0
for b in $(debloat_spec DEBLOAT_BINARIES_SPEC | grep '^/' | cut -d'|' -f1); do
    [ -e "$b" ] || continue
    nt=$((nt + 1))
    oyg_mounted "$b" && nb=$((nb + 1))
done
printf 'DEBLOAT|%s|%s of %s neutralised binaries bound\n' "$([ "$nb" -ge "$nt" ] && echo OK || echo WARN)" "$nb" "$nt"
alive=""
for p in $(debloat_procs); do
    [ -n "$(oyg_pids_named "$p")" ] && alive="$alive $p"
done
[ -z "$alive" ] \
    && printf 'DEBLOAT|OK|0 unwanted services running\n' \
    || printf 'DEBLOAT|WARN|still running:%s\n' "$alive"
spec=$(debloat_spec DEBLOAT_APPS_SPEC | grep '|')
if [ -n "$spec" ]; then
    fg=$(oyg_luna luna://com.webos.applicationManager/getForegroundAppInfo '{}' | oyg_jget appId)
    running=$(oyg_luna luna://com.webos.applicationManager/running '{}' | oyg_jlist running id)
    pre=$(oyg_luna luna://com.webos.service.preloadmanager/getPreloadPolicy '{}' | oyg_jlist applications id isEnabled)
    loaded=""; want=0; on=""
    for sp in $spec; do
        app=${sp%%|*}; how=",${sp#*|},"
        case $how in *,close,*)
            [ "$app" != "$fg" ] && printf '%s\n' "$running" | grep -qxF -- "$app" && loaded="$loaded $app" ;;
        esac
        case $how in *,preload,*)
            v=$(printf '%s\n' "$pre" | awk -v a="$app" '$1 == a { print $2; exit }')
            if [ -n "$v" ]; then
                want=$((want + 1))
                [ "$v" = "true" ] && on="$on $app"
            fi ;;
        esac
    done
    if [ -n "$loaded" ]; then
        printf 'DEBLOAT|WARN|loaded in the background:%s\n' "$loaded"
    else
        printf 'DEBLOAT|OK|0 unwanted apps loaded in the background\n'
    fi
    if [ "$want" -gt 0 ]; then
        if [ -n "$on" ]; then
            printf 'DEBLOAT|WARN|LG preload still on:%s\n' "$on"
        else
            printf 'DEBLOAT|OK|LG preload off for %s of %s apps\n' "$want" "$want"
        fi
    fi
fi

header APPS "Hidden apps"
# One <REGION>.json per TV (ESP, GBR, ...).
list=$(state_get apps.path)
[ -n "$list" ] || for list in /var/preferences/com.webos.applicationManager/blockedSystemAppList/*.json; do break; done
if [ -r "$list" ]; then
    n=$(oyg_jflat <"$list" | grep -cE '^blocked_(system_)?applist\[')
    printf 'APPS|OK|%s apps hidden from the launcher\n' "${n:-?}"
else
    printf 'APPS|FAIL|blocklist not found\n'
fi

header LAUNCHER "Home screen"
if [ "$(state_get launcher.applied)" = "1" ]; then
    total=0; good=0
    for sp in $(sed -n "/^LAUNCHER_SETTINGS='/,/^'/p" "$OYG_ROOT/modules/launcher.sh" 2>/dev/null | grep ':'); do
        cat=${sp%%:*}; kv=${sp#*:}
        got=$(oyg_setting_get "$cat" "${kv%%=*}")
        [ -n "$got" ] || continue
        total=$((total + 1))
        [ "$got" = "${kv#*=}" ] && good=$((good + 1))
    done
    printf 'LAUNCHER|%s|%s of %s LG ad and promo settings off\n' \
        "$([ "$good" = "$total" ] && echo OK || echo FAIL)" "$good" "$total"
    hidden=$(state_get launcher.hidden)
    if [ -n "$hidden" ]; then
        lps=$(oyg_luna luna://com.webos.service.homelaunchpoints/listLaunchPoints '{}' | oyg_jlist launchPoints launchPointId)
        nh=0; back=0
        for lp in $hidden; do
            nh=$((nh + 1))
            printf '%s\n' "$lps" | grep -qxF -- "$lp" && back=$((back + 1))
        done
        if [ "$back" -gt 0 ]; then
            printf 'LAUNCHER|FAIL|%s of %s pushed apps are back on the app bar\n' "$back" "$nh"
        else
            printf 'LAUNCHER|OK|%s pushed apps hidden from the app bar\n' "$nh"
        fi
    fi
else
    printf 'LAUNCHER|WARN|LG ad settings and pushed apps untouched (Apply hardening handles them)\n'
fi
trim=$(state_get launcher.trim)
assets=/usr/palm/applications/com.webos.app.home/data/flutter_assets/assets
if [ -z "$trim" ]; then
    printf 'LAUNCHER|NA|stock layout (Home screen: Clean sets the wallpaper layout)\n'
elif ! oyg_mounted "$assets/home.xml"; then
    printf 'LAUNCHER|FAIL|clean layout recorded but not in place\n'
elif [ "$trim" = "wallpaper" ]; then
    # Anchored: the same pictures are mounted again inside every app jail.
    n=$(awk -v d="$assets/images/" 'index($5, d) == 1 && $5 ~ /bg_banner_img/ { print $5 }' /proc/self/mountinfo 2>/dev/null | sort -u | wc -l)
    t=$(ls "$assets"/images/*/bg_banner_img*.png 2>/dev/null | wc -l)
    printf 'LAUNCHER|%s|wallpaper layout, apps docked below (%s of %s hero pictures replaced)\n' \
        "$([ "$n" -ge "$t" ] && [ "$n" -gt 0 ] && echo OK || echo FAIL)" "$n" "$t"
else
    printf 'LAUNCHER|OK|clean layout: %s hidden\n' "$trim"
fi

header POLICY "Consents / policy"
if [ -f /var/luna/preferences/webosbrew_telnet_disabled ]; then
    printf 'POLICY|OK|telnet disabled\n'
else
    printf 'POLICY|FAIL|telnet is NOT disabled\n'
fi
if [ -f /var/luna/preferences/webosbrew_block_updates ]; then
    printf 'POLICY|OK|system-update blocker set\n'
else
    printf 'POLICY|WARN|update blocker missing\n'
fi
[ "$(oyg_setting_get option hbbTV)" = "off" ] \
    && printf 'POLICY|OK|HbbTV red-button apps off\n' \
    || printf 'POLICY|WARN|HbbTV on (red-button apps load third-party trackers)\n'
if [ "$(oyg_setting_get network allowMobileDeviceAccess)" = "false" ] && oyg_mounted /etc/xinetd.d/ssg_https; then
    printf 'POLICY|OK|phone remote control (SSAP, port 3001) off\n'
else
    printf 'POLICY|WARN|phone remote control (SSAP, port 3001) reachable from the LAN\n'
fi
if [ -e /mnt/lg/cmn_data/admanager/cookie/ad_cookie ]; then
    oyg_mounted /mnt/lg/cmn_data/admanager/cookie/ad_cookie \
        && printf 'POLICY|OK|LG ad cookie emptied\n' \
        || printf 'POLICY|WARN|LG ad cookie in place\n'
fi
# With OYG_TOS_IDS set, only the listed consents are declined (#16).
tos=$(state_get policy.eula.allow)
acc=0
for f in /mnt/lg/cmn_data/sdp/eula-service/eula.json /mnt/lg/cache/sdp/eula-service/eula.json \
         /mnt/lg/user/sdp/eula-service/eula.json; do
    [ -r "$f" ] || continue
    a=$(oyg_jlist statusList managementTypeCode status <"$f" | awk -v ids="$tos" '
        BEGIN { n = split(ids, x, " "); for (i = 1; i <= n; i++) w[x[i]] = 1 }
        $2 == "A" && (n == 0 || ($1 in w)) { c++ } END { print c + 0 }')
    acc=$((acc + ${a:-0}))
done
if [ "$acc" -ne 0 ]; then
    printf 'POLICY|FAIL|%s consent(s) still accepted\n' "$acc"
elif [ -n "$tos" ]; then
    printf 'POLICY|OK|0 of the chosen consents accepted (%s)\n' "$tos"
else
    printf 'POLICY|OK|0 of 18 consents accepted\n'
fi
