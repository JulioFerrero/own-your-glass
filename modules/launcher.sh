OYG_MOD_LAUNCHER=1

# Findings: docs/FINDINGS.md F45, F50.

LAUNCHER_HLP_URI=luna://com.webos.service.homelaunchpoints
LAUNCHER_SAM_URI=luna://com.webos.applicationManager

# category:key=wanted; keys a firmware lacks are skipped. lmt is "limit ad
# tracking" (on = limited), aiNudge the Smart Tips pop-ups, livePlus the
# ACR-driven Live Plus. scripts/status-fast.sh parses this block, one entry
# per line.
LAUNCHER_SETTINGS='
general:homePromotion=off
general:screenSaverAd=off
general:adCookie=off
general:aiNudge=off
general:sportsAlarm=off
general:lmt=on
other:contentRecommendation=off
option:livePromotion=off
option:livePlus=off
option:webOSPromotionVideo=off
'

# Pushed apps that are not stubs: Rakuten TV, LG Streaming Week, 8 Ball Pool.
LAUNCHER_HIDE_IDS=${LAUNCHER_HIDE_IDS:-"ui30 webos.day com.miniclip.eightballpool"}

LAUNCHER_PUSHLIST_DIR=/var/palm/customization/launchpoints
LAUNCHER_HOME_APP=com.webos.app.home
LAUNCHER_HOME_XML=/usr/palm/applications/com.webos.app.home/data/flutter_assets/assets/home.xml
LAUNCHER_HOME_LOG=/tmp/var/log/home
# One per UI resolution; with promotions off the hero only ever shows these.
LAUNCHER_HERO_IMAGES=/usr/palm/applications/com.webos.app.home/data/flutter_assets/assets/images/*/bg_banner_img*.png
# Both are rewritten in place (same inode), so a live bind mount shows the change.
LAUNCHER_WALLPAPER="$OYG_ROOT/home-wallpaper.png"
LAUNCHER_XML_TRIMMED="$OYG_ROOT/home.xml"
# Next to the running oyg: the app's bundle when Clean runs before Apply
# hardening ever did.
LAUNCHER_WALLPAPER_DEFAULT="${OYG_HERE:-$OYG_ROOT}/etc/home-wallpaper.png"
# home.xml units, where 2160 is the full 4K height: 1450 docks the app bar
# near the bottom.
LAUNCHER_HERO_HEIGHT=1450
# Deleting herobanner or recommendedShelf breaks the layout parser
# (NoSuchMethodError, black home), so those get zero size instead. Zero size
# is not enough for qcardList: its labels still draw over the app bar.
LAUNCHER_DELETABLE="qcardList"
LAUNCHER_SETTINGS_BACKUP="$OYG_BACKUP/launcher-settings.orig"
LAUNCHER_XML_BACKUP="$OYG_BACKUP/home.xml.orig"
# "<token> <pid>" of a deferred home restart. A file, not state: the waiter
# runs beside the job that started it, and state writes take no lock.
LAUNCHER_WAITER_PID="$OYG_ROOT/launcher-home.pid"

_mod_launcher_spec() {
    category=${1%%:*}
    key=${1#*:}
    val=${key#*=}
    key=${key%%=*}
}

_mod_launcher_save_once() {
    oyg_dry && return 0
    grep -q "^$1:$2=" "$LAUNCHER_SETTINGS_BACKUP" 2>/dev/null && return 0
    printf '%s:%s=%s\n' "$1" "$2" "$3" >>"$LAUNCHER_SETTINGS_BACKUP" 2>/dev/null
}

_mod_launcher_targets() {
    stubs=$(oyg_luna "$LAUNCHER_SAM_URI/listApps" '{}' \
        | oyg_jlist apps id type | awk '$2 == "stub" { print $1 }')
    keep=$(oyg_option OYG_LAUNCHER_KEEP launcher.keep)
    for id in $LAUNCHER_HIDE_IDS $stubs; do
        case " $keep " in
            *" $id "*) continue ;;
        esac
        printf '%s\n' "$id"
    done | sort -u
}

_mod_launcher_lp_ids() {
    oyg_luna "$LAUNCHER_HLP_URI/$1" '{}' | oyg_jlist launchPoints id launchPointId
}

_mod_launcher_lp() {
    _lp_reply=$(oyg_luna "$LAUNCHER_HLP_URI/$1" "{\"launchPointId\":\"$2\"${3:-}}")
    printf '%s\n' "$_lp_reply" | oyg_jok
}

# Prints the dropped IDs. Fails, leaving the file alone, on anything but the
# shape LG writes: {"<key>":["<id>",...],...}.
_mod_launcher_prune() {
    flat=$(oyg_jflat <"$1") || return 1
    [ -n "$flat" ] || return 1
    printf '%s\n' "$flat" | awk -F'\t' '
        $1 ~ /^[^.[]+\[[0-9]+\]$/ && $2 !~ /["\\]/ { next }
        $1 ~ /^[^.[]+$/ && $2 == "[]" { next }
        { bad = 1 } END { exit bad }' || return 1
    grep -q '[[,][[:space:]]*[^]"[:space:]]' "$1" && return 1    # a non-string element
    keep=$(mktemp 2>/dev/null) || return 1
    cat >"$keep"
    printf '%s\n' $3 | awk -v k="$keep" '
        BEGIN { while ((getline l < k) > 0) keep[l] = 1 }
        { delete keep[$0] }
        END { for (i in keep) print i }' >"$keep.2" && mv "$keep.2" "$keep"
    printf '%s\n' "$flat" | awk -F'\t' -v k="$keep" -v out="$2" '
        BEGIN { while ((getline l < k) > 0) keep[l] = 1 }
        {
            key = $1; sub(/\[.*/, "", key)
            if (!(key in seen)) { seen[key] = 1; order[++m] = key; ids[key] = "" }
            if ($2 == "[]" && $1 == key) next
            if ($2 in keep) {
                if (ids[key] != "") ids[key] = ids[key] ","
                ids[key] = ids[key] "\"" $2 "\""
            } else {
                if (gone != "") gone = gone " "
                gone = gone $2
            }
        }
        END {
            s = "{"
            for (i = 1; i <= m; i++) {
                if (i > 1) s = s ","
                s = s "\"" order[i] "\":[" ids[order[i]] "]"
            }
            print s "}" > out
            print gone
        }'
    _p_rc=$?
    rm -f "$keep"
    return $_p_rc
}

_mod_launcher_hero_targets() {
    for _h_img in $LAUNCHER_HERO_IMAGES; do
        [ -f "$_h_img" ] && printf '%s\n' "$_h_img"
    done
}

# Other Flutter apps run the same flutter-client binary.
_mod_launcher_home_pid() {
    for _h_pid in $(oyg_pids_named flutter-client); do
        tr '\0' ' ' 2>/dev/null <"/proc/$_h_pid/cmdline" | grep -q -- "-i $LAUNCHER_HOME_APP " || continue
        echo "$_h_pid"
        return 0
    done
    return 1
}

_mod_launcher_front() {
    oyg_luna "$LAUNCHER_SAM_URI/getForegroundAppInfo" '{}' | oyg_jget appId
}

_mod_launcher_home_in_front() {
    front=$(_mod_launcher_front)
    [ -z "$front" ] || [ "$front" = "$LAUNCHER_HOME_APP" ]
}

# closeByAppId only hides the home (a keepAlive app keeps its process), so the
# process is ended and a fresh one re-reads home.xml (no CRIU restore). Left to
# preloadmanager the new one comes 2 to 30 s later, with an empty screen if the
# home was in front; "preload":"full" is how preloadmanager starts it unseen.
_mod_launcher_restart_home() {
    p0=$(_mod_launcher_home_pid) || return 1
    front=$(_mod_launcher_front)
    kill -TERM "$p0" 2>/dev/null || return 1
    n=0
    while [ -d "/proc/$p0" ] && [ "$n" -lt 50 ]; do
        oyg_nap 0.1
        n=$((n + 1))
    done
    preload=',"preload":"full"'
    [ "$front" = "$LAUNCHER_HOME_APP" ] && preload=""
    oyg_luna "$LAUNCHER_SAM_URI/launch" "{\"id\":\"$LAUNCHER_HOME_APP\"$preload}" >/dev/null
    n=0
    while [ "$n" -lt 30 ]; do
        p1=$(_mod_launcher_home_pid) && [ "$p1" != "$p0" ] && return 0
        sleep 1
        n=$((n + 1))
    done
    return 1
}

# The home log's stamps end in "Z" but are local time, like plain `date`. The
# first "Unable to load asset" for <app>/home.xml is normal: the home always
# tries that path before flutter_assets.
# A busy TV's home can take ~20 s to read its layout (19 s seen with the
# screen off): a shorter wait undoes a layout that was fine.
_mod_launcher_layout_ok() {
    n=0
    while [ "$n" -lt "${LAUNCHER_LAYOUT_WAIT:-30}" ]; do
        sleep 1
        n=$((n + 1))
        log_tail=$(awk -v s="[$1" 'substr($0, 1, 20) >= s' "$LAUNCHER_HOME_LOG" 2>/dev/null)
        printf '%s\n' "$log_tail" | grep 'readXmlFile Error' | grep -qv 'Unable to load asset' && return 1
        printf '%s\n' "$log_tail" | grep -q '\[readXmlFile\] widget' && return 0
    done
    return 1
}

# _mod_launcher_undo_layout <what went wrong>
_mod_launcher_undo_layout() {
    warn "launcher: $1 — undoing it"
    _mod_launcher_layout_restore
    return 1
}

# <check>=1: the home must take the trimmed layout, or the layout is undone.
_mod_launcher_restart_now() {
    since=$(oyg_now)
    if ! _mod_launcher_restart_home; then
        [ "$1" = "1" ] || { warn "launcher: the home did not restart — press Home"; return 1; }
        _mod_launcher_undo_layout "the home did not restart, so the trimmed layout went unchecked"
        return
    fi
    [ "$1" = "1" ] || return 0
    _mod_launcher_layout_ok "$since" && { ok "launcher: home restarted with $desc"; return 0; }
    _mod_launcher_undo_layout "the home did not take the trimmed layout"
}

_mod_launcher_cancel_deferred() {
    waiter=$(awk '{ print $2 }' "$LAUNCHER_WAITER_PID" 2>/dev/null)
    rm -f "$LAUNCHER_WAITER_PID"
    [ -n "$waiter" ] && grep -q oyg "/proc/$waiter/cmdline" 2>/dev/null && kill "$waiter" 2>/dev/null
    return 0
}

# A new home takes the screen once it is up, even preloaded, so while another
# app is in front (the control app running Apply, or a show) the restart waits
# for the home, for up to 30 min; after that the next boot shows the layout.
_mod_launcher_restart_or_defer() {
    _mod_launcher_cancel_deferred
    if _mod_launcher_home_in_front; then
        _mod_launcher_restart_now "$1"
        return
    fi
    ok "launcher: the home shows the new layout once you are back on it ($front is on screen)"
    token="$(date +%s).$$"
    printf '%s\n' "$token" >"$LAUNCHER_WAITER_PID"
    ( trap '' HUP
      mine() { [ "$(awk '{ print $1 }' "$LAUNCHER_WAITER_PID" 2>/dev/null)" = "$token" ]; }
      n=0
      while [ "$n" -lt 900 ]; do
          sleep 2
          n=$((n + 1))
          mine || exit 0
          _mod_launcher_home_in_front || continue
          rm -f "$LAUNCHER_WAITER_PID"
          log "launcher: back on the home — restarting it for the new layout"
          _mod_launcher_restart_now "$1"
          exit 0
      done
      mine && rm -f "$LAUNCHER_WAITER_PID"
      log "launcher: the home was not on screen for 30 min — the next boot shows the new layout" ) </dev/null >>"$OYG_LOG" 2>&1 &
    printf '%s %s\n' "$token" "$!" >"$LAUNCHER_WAITER_PID"
    return 0
}

# Early in boot the home is not up yet (preloadmanager starts it ~2 min after
# power-on, later from standby); it reads the trimmed home.xml when it starts.
_mod_launcher_check_first_start() {
    since=$(oyg_now)
    until _mod_launcher_home_pid >/dev/null; do
        oyg_mounted "$LAUNCHER_HOME_XML" || return 0
        sleep 2
    done
    if _mod_launcher_layout_ok "$since"; then
        ok "launcher: the home started with the trimmed layout"
    else
        _mod_launcher_undo_layout "the home did not take the trimmed layout"
    fi
}

# Only while nothing is mounted over home.xml: at every boot, so the home.xml
# of a firmware update replaces the saved one.
_mod_launcher_xml_backup() {
    if oyg_mounted "$LAUNCHER_HOME_XML"; then
        [ -e "$LAUNCHER_XML_BACKUP" ] && return 0
        warn "launcher: home.xml is already mounted over and no pristine copy exists — layout left alone"
        return 1
    fi
    if ! oyg_backup_once "$LAUNCHER_HOME_XML" "$LAUNCHER_XML_BACKUP"; then
        warn "launcher: cannot back up home.xml"
        return 1
    fi
    cmp -s "$LAUNCHER_HOME_XML" "$LAUNCHER_XML_BACKUP" && return 0
    cp -p "$LAUNCHER_HOME_XML" "$LAUNCHER_XML_BACKUP" \
        && ok "launcher: home.xml changed since it was saved (firmware update?) — saved the new one"
    return 0
}

# The 72-high margin is the spacer under the quick cards.
_mod_launcher_xml_script() {
    _x_zero='s/itemWidth="[0-9]+"/itemWidth="0"/
s/itemHeight="[0-9]+"/itemHeight="0"/
s/focusType="[a-z]+"/focusType="none"/
s/ autoFocus="[a-z]+"//'
    if [ "$1" = "wallpaper" ]; then
        printf '%s\n' "/<item id=\"qcardList\"/d
/<item id=\"margin\"[^>]*itemHeight=\"72\"/d
/<item id=\"recommendedShelf\"/{
$_x_zero
}
/<item id=\"(container|globalline|herobanner)\"/s/itemHeight=\"[0-9]+\"/itemHeight=\"$LAUNCHER_HERO_HEIGHT\"/"
        return 0
    fi
    _x_del=""
    _x_shrink=""
    for _x_id in $1; do
        case " $LAUNCHER_DELETABLE " in
            *" $_x_id "*) _x_del="$_x_del|$_x_id" ;;
            *) _x_shrink="$_x_shrink|$_x_id" ;;
        esac
    done
    [ -n "$_x_del" ] && printf '/<item id="(%s)"/d\n' "${_x_del#|}"
    [ -n "$_x_shrink" ] && printf '/<item id="(%s)"/{\n%s\n}\n' "${_x_shrink#|}" "$_x_zero"
    return 0
}

# Sets changed=1 when the trimmed home.xml changed or its mount went on.
_mod_launcher_xml_apply() {
    changed=0
    want="$LAUNCHER_XML_TRIMMED.want.$$"
    if ! sed -E "$(_mod_launcher_xml_script "$1")" "$LAUNCHER_XML_BACKUP" >"$want" 2>/dev/null; then
        rm -f "$want"
        warn "launcher: cannot build the trimmed home.xml"
        return 1
    fi
    if ! cmp -s "$want" "$LAUNCHER_XML_TRIMMED" 2>/dev/null; then
        cat "$want" >"$LAUNCHER_XML_TRIMMED" && changed=1
    fi
    rm -f "$want"
    chmod 0644 "$LAUNCHER_XML_TRIMMED" 2>/dev/null
    oyg_mounted "$LAUNCHER_HOME_XML" && return 0
    if ! run mount --bind "$LAUNCHER_XML_TRIMMED" "$LAUNCHER_HOME_XML"; then
        warn "launcher: bind-mount over home.xml failed"
        return 1
    fi
    changed=1
}

# Sets wchanged=1 when the picture changed or a mount went on.
_mod_launcher_wallpaper_harden() {
    wchanged=0
    src=""
    case "${OYG_LAUNCHER_WALLPAPER:-}" in
        "") [ "$(state_get launcher.wallpaper)" = "custom" ] && [ -s "$LAUNCHER_WALLPAPER" ] \
                || src=$LAUNCHER_WALLPAPER_DEFAULT ;;
        default) src=$LAUNCHER_WALLPAPER_DEFAULT; state_drop launcher.wallpaper ;;
        *) src=$OYG_LAUNCHER_WALLPAPER; state_put launcher.wallpaper custom ;;
    esac
    if [ -n "$src" ] && ! cmp -s "$src" "$LAUNCHER_WALLPAPER" 2>/dev/null; then
        [ -s "$src" ] || { warn "launcher: wallpaper $src not found"; return 1; }
        cat "$src" >"$LAUNCHER_WALLPAPER" && chmod 0644 "$LAUNCHER_WALLPAPER" || return 1
        wchanged=1
    fi
    for t in $(_mod_launcher_hero_targets); do
        oyg_mounted "$t" && continue
        run mount --bind "$LAUNCHER_WALLPAPER" "$t" || { warn "launcher: bind-mount over $t failed"; return 1; }
        wchanged=1
    done
    return 0
}

# Sets wchanged=1 when a stock picture came back.
_mod_launcher_wallpaper_restore() {
    wchanged=0
    for t in $(_mod_launcher_hero_targets); do
        oyg_mounted "$t" || continue
        run umount "$t" && wchanged=1
    done
    return 0
}

_mod_launcher_settings_harden() {
    for spec in $LAUNCHER_SETTINGS; do
        _mod_launcher_spec "$spec"
        cur=$(oyg_setting_get "$category" "$key")
        if [ -z "$cur" ]; then
            ok "launcher: setting $category.$key not on this firmware — skipped"
            continue
        fi
        if ! _mod_launcher_save_once "$category" "$key" "$cur"; then
            warn "launcher: cannot record $category.$key in $LAUNCHER_SETTINGS_BACKUP — left as $cur"
            continue
        fi
        if [ "$cur" = "$val" ]; then
            ok "launcher: $category.$key already $val"
        elif oyg_dry; then
            printf 'DRY-RUN: setSystemSettings %s.%s %s -> %s\n' "$category" "$key" "$cur" "$val"
        elif oyg_setting_set "$category" "$key" "$val"; then
            ok "launcher: $category.$key $cur -> $val"
        else
            warn "launcher: could not set $category.$key (still $cur)"
        fi
    done
}

_mod_launcher_apps_harden() {
    targets=$(_mod_launcher_targets)
    hidden=$(state_get launcher.hidden)
    qcards=$(state_get launcher.qcards)
    visible=$(_mod_launcher_lp_ids listLaunchPoints)
    cards=$(_mod_launcher_lp_ids listQCards)
    for id in $targets; do
        lp=$(printf '%s\n' "$visible" | awk -v i="$id" '$1 == i { print $2; exit }')
        if [ -n "$lp" ]; then
            if oyg_dry; then
                printf 'DRY-RUN: hideLaunchPoint %s\n' "$lp"
            elif _mod_launcher_lp hideLaunchPoint "$lp"; then
                ok "launcher: hid $id from the app bar ($lp)"
                hidden="$hidden $lp"
            else
                warn "launcher: hideLaunchPoint $lp failed"
            fi
        fi
        # <launchPointId>@<position>, so restore puts the card back where it was.
        qc=$(printf '%s\n' "$cards" | awk -v i="$id" '$1 == i { print $2 "@" (NR - 1); exit }')
        if [ -n "$qc" ]; then
            if oyg_dry; then
                printf 'DRY-RUN: removeQCard %s\n' "$qc"
            elif _mod_launcher_lp removeQCard "${qc%@*}"; then
                ok "launcher: removed the quick card of $id ($qc)"
                qcards="$qcards $qc"
            else
                warn "launcher: removeQCard $qc failed"
            fi
        fi
    done
    oyg_dry && return 0
    state_put launcher.hidden "$(oyg_words $hidden)"
    state_put launcher.qcards "$(oyg_words $qcards)"
}

_mod_launcher_pushlist_harden() {
    installed=$(oyg_luna "$LAUNCHER_SAM_URI/listApps" '{}' | oyg_jlist apps id)
    [ -n "$installed" ] || { warn "launcher: listApps returned nothing — push list left alone"; return 0; }
    targets=$(_mod_launcher_targets)
    for f in "$LAUNCHER_PUSHLIST_DIR"/*/applist.json; do
        [ -f "$f" ] || continue
        region=${f%/applist.json}
        region=${region##*/}
        if oyg_dry; then
            printf 'DRY-RUN: prune %s to installed, non-hidden apps\n' "$f"
            continue
        fi
        bak="$OYG_BACKUP/launcher-applist.$region.json.orig"
        oyg_backup_once "$f" "$bak" || { warn "launcher: cannot back up $f"; continue; }
        tmp="$f.oyg.$$"
        removed=$(printf '%s\n' "$installed" | _mod_launcher_prune "$f" "$tmp" "$targets") \
            && oyg_replace "$f" "$tmp" "$bak" || {
            rm -f "$tmp"
            warn "launcher: $f left as it is (not the shape this module rewrites, or not writable)"
            continue
        }
        if [ -n "$removed" ]; then
            ok "launcher: push list $region — dropped $removed"
        else
            ok "launcher: push list $region — nothing left to drop"
        fi
    done
}

_mod_launcher_layout_harden() {
    trim=$(oyg_option OYG_LAUNCHER_TRIM launcher.trim)
    case "$trim" in
        "")
            ok "launcher: layout untouched (OYG_LAUNCHER_TRIM=1 turns the hero into a wallpaper over the app bar)"
            return 0 ;;
        0)
            oyg_mounted "$LAUNCHER_HOME_XML" || ok "launcher: layout already stock"
            _mod_launcher_layout_restore
            return 0 ;;
        # The last is what Clean recorded in app 0.8.7 and earlier.
        1|wallpaper|"herobanner qcardList recommendedShelf")
            trim=wallpaper
            desc="the wallpaper layout" ;;
        *)
            desc="$trim hidden" ;;
    esac
    [ -f "$LAUNCHER_HOME_XML" ] || { warn "launcher: $LAUNCHER_HOME_XML not found — layout left alone"; return 0; }
    if oyg_dry; then
        printf 'DRY-RUN: home.xml with %s, bind-mount it, restart the home\n' "$desc"
        return 0
    fi
    _mod_launcher_xml_backup || return 1
    _mod_launcher_xml_apply "$trim" || return 1
    if [ "$trim" != "wallpaper" ]; then
        _mod_launcher_wallpaper_restore
    elif ! _mod_launcher_wallpaper_harden; then
        warn "launcher: wallpaper not in place — undoing the layout"
        _mod_launcher_layout_restore
        return 1
    fi
    [ "$wchanged" = "1" ] && changed=1
    state_put launcher.trim "$trim"
    [ "$changed" = "1" ] || { ok "launcher: layout already in place ($desc)"; return 0; }
    if ! _mod_launcher_home_pid >/dev/null; then
        ok "launcher: home.xml with $desc; the home is not running yet and reads it when it starts (checked in the background, result in $OYG_LOG)"
        ( trap '' HUP; _mod_launcher_check_first_start ) </dev/null >>"$OYG_LOG" 2>&1 &
        return 0
    fi
    _mod_launcher_restart_or_defer 1
}

mod_launcher_harden() {
    if [ "${OYG_LAUNCHER:-0}" != "1" ]; then
        ok "launcher: skipped (opt-in: OYG_LAUNCHER=1; add OYG_LAUNCHER_TRIM=1 for the wallpaper layout)"
        return 0
    fi
    require_root
    have luna-send || { warn "launcher: luna-send missing"; return 1; }
    launcher_rc=0
    _mod_launcher_settings_harden || launcher_rc=1
    _mod_launcher_apps_harden || launcher_rc=1
    _mod_launcher_pushlist_harden || launcher_rc=1
    _mod_launcher_layout_harden || launcher_rc=1
    oyg_option_save OYG_LAUNCHER_KEEP launcher.keep
    oyg_dry || state_put launcher.applied 1
    return $launcher_rc
}

_mod_launcher_settings_restore() {
    [ -r "$LAUNCHER_SETTINGS_BACKUP" ] || { ok "launcher: no saved settings"; return 0; }
    left=$(mktemp 2>/dev/null) || { warn "launcher: no temp file — settings not restored"; return 1; }
    while IFS= read -r spec; do
        [ -n "$spec" ] || continue
        _mod_launcher_spec "$spec"
        if oyg_dry; then
            printf 'DRY-RUN: setSystemSettings %s.%s -> %s\n' "$category" "$key" "$val"
        elif oyg_setting_set "$category" "$key" "$val"; then
            ok "launcher: $category.$key restored to $val"
        else
            warn "launcher: could not restore $category.$key (kept in $LAUNCHER_SETTINGS_BACKUP)"
            printf '%s\n' "$spec" >>"$left"
        fi
    done <"$LAUNCHER_SETTINGS_BACKUP"
    if [ -s "$left" ]; then
        mv -f "$left" "$LAUNCHER_SETTINGS_BACKUP"
        return 1
    fi
    rm -f "$left"
    oyg_dry || oyg_retire_backup "$LAUNCHER_SETTINGS_BACKUP"
    return 0
}

_mod_launcher_apps_restore() {
    left_lp=""
    left_qc=""
    for lp in $(state_get launcher.hidden); do
        if oyg_dry; then
            printf 'DRY-RUN: unhideLaunchPoint %s\n' "$lp"
        elif _mod_launcher_lp unhideLaunchPoint "$lp"; then
            ok "launcher: unhid $lp"
        elif [ "$(printf '%s\n' "$_lp_reply" | oyg_jget errorText)" = "Invalid launchpoint ID" ]; then
            # LG's answer once the app behind the launch point is gone.
            ok "launcher: $lp no longer exists (its app is gone) — nothing to unhide"
        else
            warn "launcher: unhideLaunchPoint $lp failed"
            left_lp="$left_lp $lp"
        fi
    done
    # Lowest position first, so each card lands where it was; an entry with no
    # @<position> goes first.
    for qc in $(state_get launcher.qcards | tr ' ' '\n' \
                | awk -F@ 'NF { p = 0; if (NF > 1) p = $2; print p " " $0 }' | sort -n | awk '{ print $2 }'); do
        lp=${qc%@*}
        pos=0
        case "$qc" in *@*) pos=${qc##*@} ;; esac
        if oyg_dry; then
            printf 'DRY-RUN: addQCard %s at %s\n' "$lp" "$pos"
        elif _mod_launcher_lp addQCard "$lp" ",\"position\":$pos"; then
            ok "launcher: quick card $lp added back at position $pos"
        else
            warn "launcher: addQCard $lp failed"
            left_qc="$left_qc $qc"
        fi
    done
    oyg_dry && return 0
    if [ -n "$left_lp$left_qc" ]; then
        state_put launcher.hidden "$(oyg_words $left_lp)"
        state_put launcher.qcards "$(oyg_words $left_qc)"
        return 1
    fi
    state_drop launcher.hidden
    state_drop launcher.qcards
}

_mod_launcher_pushlist_restore() {
    push_rc=0
    for bak in "$OYG_BACKUP"/launcher-applist.*.json.orig; do
        [ -f "$bak" ] || continue
        region=${bak##*/launcher-applist.}
        region=${region%.json.orig}
        f="$LAUNCHER_PUSHLIST_DIR/$region/applist.json"
        if oyg_dry; then
            printf 'DRY-RUN: cp %s %s\n' "$bak" "$f"
        elif cp -p "$bak" "$f"; then
            ok "launcher: push list $region restored"
            oyg_retire_backup "$bak"
        else
            warn "launcher: could not restore $f (backup kept at $bak)"
            push_rc=1
        fi
    done
    return $push_rc
}

_mod_launcher_layout_restore() {
    if oyg_dry; then
        printf 'DRY-RUN: umount %s and the hero pictures, restart the home\n' "$LAUNCHER_HOME_XML"
        return 0
    fi
    back=0
    if oyg_mounted "$LAUNCHER_HOME_XML"; then
        run umount "$LAUNCHER_HOME_XML" && { ok "launcher: stock home.xml back"; back=1; }
    fi
    _mod_launcher_wallpaper_restore
    [ "$wchanged" = "1" ] && { ok "launcher: stock hero picture back"; back=1; }
    state_drop launcher.trim
    if [ "$back" = "1" ] && _mod_launcher_home_pid >/dev/null; then
        _mod_launcher_restart_or_defer 0
    else
        _mod_launcher_cancel_deferred
    fi
}

mod_launcher_restore() {
    require_root
    launcher_rc=0
    _mod_launcher_layout_restore || launcher_rc=1
    _mod_launcher_pushlist_restore || launcher_rc=1
    _mod_launcher_apps_restore || launcher_rc=1
    _mod_launcher_settings_restore || launcher_rc=1
    state_drop launcher.applied
    state_drop launcher.wallpaper
    state_drop launcher.keep
    return $launcher_rc
}

_mod_launcher_layout_status() {
    trim=$(state_get launcher.trim)
    if [ -z "$trim" ]; then
        print_status N/A "launcher: layout untouched"
    elif ! oyg_mounted "$LAUNCHER_HOME_XML"; then
        print_status FAIL "launcher: layout ($trim) recorded but home.xml is not mounted over"
    elif [ "$trim" != "wallpaper" ]; then
        print_status OK "launcher: layout with $trim hidden"
    else
        pictures=0
        bound=0
        for t in $(_mod_launcher_hero_targets); do
            pictures=$((pictures + 1))
            oyg_mounted "$t" && bound=$((bound + 1))
        done
        if [ "$bound" -eq "$pictures" ]; then
            print_status OK "launcher: wallpaper layout ($bound hero pictures replaced)"
        else
            print_status FAIL "launcher: wallpaper layout, but only $bound of $pictures hero pictures replaced"
        fi
    fi
}

mod_launcher_status() {
    if [ "$(state_get launcher.applied)" != "1" ]; then
        print_status N/A "launcher: not applied (opt-in: OYG_LAUNCHER=1)"
        return 0
    fi
    for spec in $LAUNCHER_SETTINGS; do
        _mod_launcher_spec "$spec"
        cur=$(oyg_setting_get "$category" "$key")
        if [ -z "$cur" ]; then
            print_status N/A "launcher: $category.$key not on this firmware"
        elif [ "$cur" = "$val" ]; then
            print_status OK "launcher: $category.$key=$cur"
        else
            print_status FAIL "launcher: $category.$key=$cur (want $val)"
        fi
    done
    visible=$(_mod_launcher_lp_ids listLaunchPoints | awk '{ print $1 }')
    for id in $(_mod_launcher_targets); do
        printf '%s\n' "$visible" | grep -qx "$id" && print_status FAIL "launcher: $id still on the app bar"
    done
    print_status OK "launcher: hidden: $(state_get launcher.hidden)"
    _mod_launcher_layout_status
}
