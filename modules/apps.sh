OYG_MOD_APPS=1

# A listed app is not deleted, but SAM treats it as not installed: getAppInfo
# answers "Invalid appId" and nothing can launch it, LG's own flows included.
# Only list apps nothing needs (F41).

APPS_DIR_STOCK=/var/preferences/com.webos.applicationManager/blockedSystemAppList
APPS_DIR=${APPS_DIR:-$APPS_DIR_STOCK}
APPS_KEY=blocked_system_applist
# webOS 4's sam reads only blockedAppList/<REGION>.json, key blocked_applist: its
# binary never mentions blockedSystemAppList.
APPS_SAM=${APPS_SAM:-/usr/sbin/sam}
if [ "$APPS_DIR" = "$APPS_DIR_STOCK" ] && [ -f "$APPS_SAM" ] && ! grep -q blockedSystemAppList "$APPS_SAM" 2>/dev/null \
    && grep -q blockedAppList "$APPS_SAM" 2>/dev/null; then
    APPS_DIR=${APPS_DIR%/*}/blockedAppList
    APPS_KEY=blocked_applist
fi
APPS_BACKUP_DIR=${APPS_BACKUP_DIR:-"$OYG_BACKUP"}

# com.webos.app.overlaycontainer* stay off this list: they host every overlay
# window, and blocking them killed the quick-settings panel with no error.
APPS_GROUP_AD_ACR='
com.webos.app.acrcomponent com.webos.app.acrhdmi1 com.webos.app.acrhdmi2 com.webos.app.acrhdmi3
com.webos.app.acrhdmi4 com.webos.app.acroverlay com.webos.app.adoverlay com.webos.app.adoverlayex
com.webos.app.adhdmi1 com.webos.app.adhdmi2 com.webos.app.adhdmi3 com.webos.app.adhdmi4
com.webos.app.fooddelivery com.webos.app.fooddeliveryex com.webos.app.fooddeliveryhdmi1
com.webos.app.fooddeliveryhdmi2 com.webos.app.fooddeliveryhdmi3 com.webos.app.fooddeliveryhdmi4
com.webos.app.overlaymembership com.webos.app.videoads com.webos.app.cmp-client com.webos.app.newandhot
'
# The invisible front-end of RemoteOne, LG's remote support.
APPS_GROUP_REMOTE='
com.webos.app.remoteservice
'
APPS_GROUP_SDK='
com.webos.exampleapp.enyoapp.epg com.webos.exampleapp.groupowner com.webos.exampleapp.nav
com.webos.exampleapp.qmlapp.client.negative.one com.webos.exampleapp.qmlapp.client.negative.two
com.webos.exampleapp.qmlapp.client.positive.one com.webos.exampleapp.qmlapp.client.positive.two
com.webos.exampleapp.qmlapp.discover com.webos.exampleapp.qmlapp.epg
com.webos.exampleapp.qmlapp.hbbtv com.webos.exampleapp.qmlapp.livetv com.webos.exampleapp.qmlapp.search
com.webos.exampleapp.systemui
'
APPS_GROUP_DEMO='
com.webos.app.store-demo com.webos.app.sync-demo
'
# Blocked by earlier versions, so harden takes them back out unless LG's own
# list (the backup) had them: LG's service menu, recovery, service diagnostics
# and webOS upgrade apps.
APPS_RETIRED='
com.webos.app.factorywin com.webos.app.quickrecovery
com.webos.app.svcdiagnostics com.webos.app.renewupdate
'

_mod_apps_curated() {
    printf '%s\n' $APPS_GROUP_AD_ACR $APPS_GROUP_REMOTE $APPS_GROUP_SDK $APPS_GROUP_DEMO
}

_mod_apps_count() {
    printf '%s\n' "$1" | awk '/./ { n++ } END { print n + 0 }'
}

# _mod_apps_has <lines> <id>
_mod_apps_has() {
    printf '%s\n' "$1" | grep -Fxq -- "$2"
}

# A dry run counts every app as installed, to show the whole plan.
_mod_apps_installed() {
    oyg_dry || [ -d "/usr/palm/applications/$1" ] || [ -d "/media/system/apps/$1" ]
}

# The list already there wins; a new one is named after the TV's country, as
# LG's own list is (smartServiceCountryCode3: USA, GBR, ...).
_mod_apps_pick_file() {
    for _a_f in "$APPS_DIR"/*.json; do
        [ -e "$_a_f" ] && { printf '%s\n' "$_a_f"; return 0; }
    done
    if [ -n "${OYG_APPS_REGION:-}" ]; then
        _a_region=$OYG_APPS_REGION
    else
        _a_region=$(oyg_luna luna://com.webos.settingsservice/getSystemSettings \
            '{"category":"option","keys":["smartServiceCountryCode3"]}' \
            | oyg_jget settings.smartServiceCountryCode3)
        case $_a_region in
            [A-Z][A-Z][A-Z]) ;;
            *) _a_region=ESP ;;
        esac
    fi
    printf '%s/%s.json\n' "$APPS_DIR" "$_a_region"
}

_mod_apps_region() {
    _a_r=${1##*/}
    _a_r=${_a_r%.json}
    printf '%s\n' "${_a_r:-unknown}"
}

_mod_apps_backup_for() {
    printf '%s/%s.%s.json\n' "$APPS_BACKUP_DIR" "${APPS_DIR##*/}" "$(_mod_apps_region "$1")"
}

# One ID per line. LG writes the list as one minified line.
_mod_apps_listed() {
    [ -r "$1" ] || return 0
    awk -v key="\"$APPS_KEY\"" '{
        kn = index($0, key)
        if (kn == 0) next
        rest = substr($0, kn)
        lb = index(rest, "[")
        if (lb == 0) next
        rest = substr(rest, lb + 1)
        rb = index(rest, "]")
        if (rb == 0) next
        arr = substr(rest, 1, rb - 1)
        gsub(/^"|"$/, "", arr)
        gsub(/","/, "\n", arr)
        n = split(arr, ids, "\n")
        for (i = 1; i <= n; i++) {
            id = ids[i]
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", id)
            gsub(/^"|"$/, "", id)
            if (id != "" && index(id, " ") == 0) print id
        }
    }' "$1" 2>/dev/null
}

# _mod_apps_write <file> <backup> — the IDs on stdin, as LG's JSON list.
_mod_apps_write() {
    _a_tmp=$(mktemp 2>/dev/null) || return 1
    if ! awk -v k="$APPS_KEY" '
            BEGIN { printf "{\"%s\":[", k }
            $0 != "" { printf "%s\"%s\"", sep, $0; sep = "," }
            END { print "]}" }' >"$_a_tmp" 2>/dev/null; then
        rm -f "$_a_tmp" 2>/dev/null
        return 1
    fi
    oyg_replace "$1" "$_a_tmp" "$2" 2>/dev/null
}

# With no backup: every ID this module adds goes, retired ones too, and the
# rest is LG's own list.
_mod_apps_strip_ours() {
    _a_ours=$(printf '%s\n' $(_mod_apps_curated) $APPS_RETIRED | oyg_join)
    _a_all=$(_mod_apps_listed "$1")
    _a_kept=$(printf '%s\n' "$_a_all" | awk -v ours="$_a_ours" '
        BEGIN { n = split(ours, o, " "); for (i = 1; i <= n; i++) drop[o[i]] = 1 }
        $0 != "" && !($0 in drop)')
    _a_left=$(_mod_apps_count "$_a_kept")
    _a_gone=$(_mod_apps_count "$_a_all")
    _a_gone=$((_a_gone - _a_left))
    if oyg_dry; then
        printf 'DRY-RUN: drop %s toolkit ID(s) from %s, keep %s\n' "$_a_gone" "$1" "$_a_left"
        return 0
    fi
    if ! printf '%s\n' "$_a_kept" | _mod_apps_write "$1" ""; then
        warn "apps: could not rewrite $1"
        return 1
    fi
    ok "apps: dropped $_a_gone toolkit ID(s) from $1, kept $_a_left of LG's"
}

mod_apps_harden() {
    require_root
    ensure_dirs

    target=$(_mod_apps_pick_file)
    if [ ! -d "$APPS_DIR" ]; then
        run mkdir -p "$APPS_DIR" 2>/dev/null || { err "apps: cannot create $APPS_DIR"; return 1; }
        state_put "apps.dir_created" "$APPS_DIR"
    fi
    region=$(_mod_apps_region "$target")
    backup=$(_mod_apps_backup_for "$target")
    state_put "apps.path" "$target"
    state_put "apps.region" "$region"
    state_put "apps.backup" "$backup"
    ok "apps: managing $target (region=$region)"

    if [ -e "$backup" ]; then
        ok "apps: backup already present at $backup (preserved)"
    elif [ -e "$target" ]; then
        oyg_backup_once "$target" "$backup" \
            || { err "apps: could not back up $target — refusing to rewrite"; return 1; }
        oyg_dry || ok "apps: backed up $target to $backup"
    elif oyg_dry; then
        printf 'DRY-RUN: write sentinel %s\n' "$backup"
    else
        # Tells restore to delete the list instead of copying this over it.
        {
            printf '# apps: no original %s existed at harden time\n' "$target"
            printf 'SENTINEL=absent\n'
        } >"$backup" 2>/dev/null || warn "apps: could not write sentinel backup"
    fi

    existing=$(_mod_apps_listed "$target")
    original=$(_mod_apps_listed "$backup")
    unblocked=
    for id in $APPS_RETIRED; do
        _mod_apps_has "$original" "$id" && continue
        _mod_apps_has "$existing" "$id" || continue
        existing=$(printf '%s\n' "$existing" | grep -Fxv -- "$id")
        unblocked="$unblocked $id"
    done

    curated_total=0
    added=0
    skipped=0
    present=
    skipped_list=
    for id in $(_mod_apps_curated); do
        curated_total=$((curated_total + 1))
        if _mod_apps_installed "$id"; then
            added=$((added + 1))
            present="$present $id"
        else
            skipped=$((skipped + 1))
            skipped_list="${skipped_list:+$skipped_list }$id"
        fi
    done
    existing_kept=$(_mod_apps_count "$existing")
    merged=$(printf '%s\n' "$existing" $present | awk '/./' | sort -u)

    state_put "apps.curated.total" "$curated_total"
    state_put "apps.curated.added" "$added"
    state_put "apps.curated.skipped" "$skipped"
    state_put "apps.curated.skipped.list" "$skipped_list"
    state_put "apps.existing.kept" "$existing_kept"

    if oyg_dry; then
        printf 'DRY-RUN: write merged list (%s unique IDs) to %s\n' "$(_mod_apps_count "$merged")" "$target"
        ok "apps: would hide $added curated app(s) (skipped $skipped absent); preserved $existing_kept pre-existing"
        [ -z "$unblocked" ] || ok "apps: would unblock$unblocked (blocked by an earlier version)"
    else
        if ! printf '%s\n' "$merged" | _mod_apps_write "$target" "$backup"; then
            err "apps: failed to write $target — restore from $backup if needed"
            return 1
        fi
        ok "apps: wrote $target — $added curated added ($skipped skipped), $existing_kept pre-existing preserved"
        [ -z "$unblocked" ] || ok "apps: unblocked$unblocked (blocked by an earlier version)"
        [ "$skipped" -eq 0 ] || ok "apps: $skipped curated ID(s) not on this TV (nothing to hide): $skipped_list"
    fi
    state_put "apps.applied" "1"
    return 0
}

mod_apps_restore() {
    require_root

    target=$(state_get "apps.path")
    [ -n "$target" ] || target=$(_mod_apps_pick_file 2>/dev/null)
    backup=$(state_get "apps.backup")
    [ -n "$backup" ] || backup=$(_mod_apps_backup_for "$target")

    rc=0
    if [ ! -e "$backup" ]; then
        if [ -e "$target" ]; then
            warn "apps: no backup at $backup — taking the toolkit's IDs out of $target instead"
            _mod_apps_strip_ours "$target" || rc=1
        else
            ok "apps: no backup and no $target — nothing to restore"
        fi
    elif [ ! -e "$target" ]; then
        warn "apps: $target missing; nothing to restore"
    elif grep -q '^SENTINEL=absent' "$backup" 2>/dev/null; then
        if oyg_dry; then
            printf 'DRY-RUN: rm -f %s\n' "$target"
        elif run rm -f "$target" 2>/dev/null; then
            ok "apps: removed $target (no original existed; sentinel backup)"
            oyg_retire_backup "$backup"
        else
            warn "apps: could not remove $target — manual cleanup required"
            rc=1
        fi
    else
        oyg_put_back "$target" "$backup" "apps: " || rc=1
    fi

    # Kept while the folder is still there, so a later Undo tries again.
    created=$(state_get "apps.dir_created")
    if [ -n "$created" ] && [ -d "$created" ] && [ -z "$(ls -A "$created" 2>/dev/null)" ]; then
        if oyg_dry; then
            printf 'DRY-RUN: rmdir %s\n' "$created"
        elif run rmdir "$created" 2>/dev/null; then
            ok "apps: removed $created (harden created it)"
        fi
    fi
    [ -n "$created" ] && [ -d "$created" ] || state_drop "apps.dir_created"

    # Kept after a failed revert, so a later Undo tries again.
    [ "$rc" -eq 0 ] || return "$rc"
    for _a_key in path region backup curated.total curated.added curated.skipped \
        curated.skipped.list existing.kept applied; do
        state_drop "apps.$_a_key"
    done
    return $rc
}

mod_apps_status() {
    target=$(state_get "apps.path")
    [ -n "$target" ] || target=$(_mod_apps_pick_file 2>/dev/null)
    if [ -z "$target" ] || [ ! -e "$target" ]; then
        print_status N/A "apps: target file absent ($target)"
        return
    fi

    listed=$(_mod_apps_listed "$target")
    n_listed=$(_mod_apps_count "$listed")
    curated_n=0
    for id in $(_mod_apps_curated); do
        _mod_apps_has "$listed" "$id" && curated_n=$((curated_n + 1))
    done
    curated_total=$(state_get "apps.curated.total")
    [ -n "$curated_total" ] || curated_total=$(_mod_apps_count "$(_mod_apps_curated)")
    skipped=$(state_get "apps.curated.skipped")
    region=$(state_get "apps.region")
    [ -n "$region" ] || region=$(_mod_apps_region "$target")

    if [ "$(state_get "apps.applied")" = "1" ]; then
        # Apps not on this firmware were never added, so they cannot count.
        if [ "$curated_n" -ge "$((curated_total - ${skipped:-0}))" ]; then
            print_status OK "apps: $n_listed blocked (region=$region, $curated_n/$curated_total curated present)"
        else
            print_status PARTIAL "apps: $n_listed blocked but only $curated_n/$curated_total curated present (region=$region)"
        fi
        return
    fi
    if [ "$n_listed" = "0" ]; then
        print_status N/A "apps: $target has zero blocked entries (not yet hardened)"
        return
    fi
    print_status FAIL "apps: $target has $n_listed blocked entr(y/ies) (not yet hardened; $curated_n/$curated_total curated present)"
    skipped_list=$(state_get "apps.curated.skipped.list")
    [ -z "$skipped_list" ] || warn "apps: $skipped curated ID(s) absent on this device last run: $skipped_list"
}
