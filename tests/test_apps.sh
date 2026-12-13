# Container only: apps count as present when /usr/palm/applications/<id> exists.

PREFS=/var/preferences/com.webos.applicationManager

_tv() {
    container_only
    rm -rf "$PREFS" /usr/palm/applications "$T_TMP/sam"
    mkdir -p "$PREFS/blockedAppList" /usr/palm/applications/com.webos.app.adoverlay \
        /usr/palm/applications/com.webos.app.store-demo
    printf '{"blocked_applist":["com.webos.app.naver-clova"]}' >"$PREFS/blockedAppList/USA.json"
    printf '%s\n' "$@" >"$T_TMP/sam"
    APPS_SAM=$T_TMP/sam
    export APPS_SAM
    as_root
    load_module apps
}

# The 43UM7300's sam (webOS 4) has blockedAppList, never blockedSystemAppList.
_webos4() { _tv "blockedAppList"; }
_webos10() { _tv "blockedSystemAppList" "blockedAppList"; }

_harden_with_no_list() {
    _webos4
    rm -rf "$PREFS/blockedAppList"
    [ -z "${1:-}" ] || luna_says "$1"
    load_module apps
    mod_apps_harden >/dev/null 2>&1
}

_has_list() {
    [ -f "$PREFS/blockedAppList/$1" ] || fail "$1 expected: $(ls "$PREFS/blockedAppList" 2>&1)"
}

test_webos4_hides_apps_in_the_list_sam_reads() {
    _webos4
    mod_apps_harden >"$T_TMP/out" 2>&1 || fail "harden failed: $(cat "$T_TMP/out")"
    list=$(cat "$PREFS/blockedAppList/USA.json")
    assert_contains "$list" '"blocked_applist":['
    assert_contains "$list" '"com.webos.app.adoverlay"'
    assert_contains "$list" '"com.webos.app.store-demo"'
}

test_webos4_keeps_lgs_own_entries() {
    _webos4
    mod_apps_harden >/dev/null 2>&1
    assert_contains "$(cat "$PREFS/blockedAppList/USA.json")" '"com.webos.app.naver-clova"'
}

test_webos4_writes_nothing_to_blocked_system_app_list() {
    _webos4
    mod_apps_harden >/dev/null 2>&1
    assert_eq "$(ls "$PREFS/blockedSystemAppList" 2>/dev/null)" ""
}

test_webos4_undo_restores_the_exact_file() {
    _webos4
    before=$(cksum <"$PREFS/blockedAppList/USA.json")
    mod_apps_harden >/dev/null 2>&1
    mod_apps_restore >"$T_TMP/out" 2>&1
    assert_eq "$(cksum <"$PREFS/blockedAppList/USA.json")" "$before"
}

test_webos4_status_reports_the_region_list() {
    _webos4
    mod_apps_harden >/dev/null 2>&1
    out=$(mod_apps_status 2>&1)
    assert_contains "$out" "OK       apps:"
    assert_contains "$out" "region=USA"
}

test_webos10_still_uses_blocked_system_app_list() {
    _webos10
    mod_apps_harden >/dev/null 2>&1
    assert_contains "$(cat "$PREFS/blockedSystemAppList/ESP.json")" '"blocked_system_applist":['
    assert_eq "$(cat "$PREFS/blockedAppList/USA.json")" '{"blocked_applist":["com.webos.app.naver-clova"]}'
}

test_without_sam_the_webos10_layout_is_kept() {
    _tv
    rm -f "$T_TMP/sam"
    load_module apps
    mod_apps_harden >/dev/null 2>&1
    [ -f "$PREFS/blockedSystemAppList/ESP.json" ] || fail "webOS 10 layout expected"
}

# The 65UJ6300 (webOS 3.9): sam reads blockedAppList, but the folder does not
# exist yet, and the new list must be named after the TV's country.
test_a_new_list_is_named_after_the_tvs_country() {
    _harden_with_no_list '{"returnValue":true,"settings":{"smartServiceCountryCode3":"USA"}}'
    _has_list USA.json
}

test_without_a_country_the_old_default_stays() {
    _harden_with_no_list '{"returnValue":false}'
    _has_list ESP.json
}

test_a_country_code_that_is_not_one_falls_back_to_esp() {
    _harden_with_no_list '{"returnValue":true,"settings":{"smartServiceCountryCode3":null}}'
    _has_list ESP.json
}

test_a_region_set_by_hand_is_used_as_given() {
    OYG_APPS_REGION=EU
    export OYG_APPS_REGION
    _harden_with_no_list
    _has_list EU.json
}

# A failed revert once dropped the record, so the next Undo had nothing to go on.
test_a_failed_undo_keeps_the_record_for_the_next_one() {
    _webos4
    mod_apps_harden >/dev/null 2>&1
    oyg_put_back() { return 1; }
    if mod_apps_restore >/dev/null 2>&1; then fail "restore passed with the revert failing"; fi
    assert_eq "$(state_get apps.applied)" "1"
    load_lib
    mod_apps_restore >/dev/null 2>&1 || fail "the second restore failed"
    assert_eq "$(state_get apps.applied)" ""
}
