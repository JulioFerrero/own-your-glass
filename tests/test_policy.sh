# policy module: which consents Jobs B and C decline, and the dry run (#16).

# A TV's consent files under $T_TMP: the eula list (Job B) and one SDX
# store (Job C) in the shape webOS 10 and 11 write. Nothing else exists, so
# Jobs D to F find nothing to do.
_policy_tv() {
    stub id 'echo 0'
    P=$T_TMP/tv
    mkdir -p "$P"
    POLICY_FLAG=$P/webosbrew_block_updates
    POLICY_TELNET_FLAG=$P/webosbrew_telnet_disabled
    POLICY_EULA=$P/eula
    POLICY_SDX_STORE_CMN=$P/eula.json
    POLICY_SDX_STORE_CACHE=$P/none/cache.json
    POLICY_SDX_STORE_USER=$P/none/user.json
    POLICY_NAG_PATH=$P/marketingAllowedDate.json
    POLICY_AD_COOKIE=$P/ad_cookie
    export POLICY_FLAG POLICY_TELNET_FLAG POLICY_EULA POLICY_SDX_STORE_CMN \
        POLICY_SDX_STORE_CACHE POLICY_SDX_STORE_USER POLICY_NAG_PATH POLICY_AD_COOKIE
    printf '%s' '{"eulaList":[{"_id":"1","id":"S_SVC","accepted":true},{"_id":"2","id":"S_VNG","accepted":true}]}' \
        >"$POLICY_EULA"
    printf '%s\n' '{"deviceCountryCode":"XX","statusList":[' \
        '{"managementTypeCode":"S_TAG","status": "W","versionId":"1"},' \
        '{"managementTypeCode":"S_VNG","status": "A","versionId":"1"},' \
        '{"status": "A","managementTypeCode":"S_ADG","versionId":"1"},' \
        '{"managementTypeCode":"S_PRG","status": "A","versionId":"1"},' \
        '{"managementTypeCode":"S_SVC","status": "A","versionId":"1"}]}' \
        >"$POLICY_SDX_STORE_CMN"
    load_module policy
}

_sdx_status() {
    _policy_sdx_status_dump "$POLICY_SDX_STORE_CMN" | tr '\n' ' '
}

test_without_a_list_job_c_declines_every_consent() {
    _policy_tv
    mod_policy_harden >/dev/null 2>&1
    assert_eq "$(_sdx_status)" "S_TAG W S_VNG D S_ADG D S_PRG D S_SVC D "
}

test_the_list_limits_job_c_too() {
    _policy_tv
    OYG_TOS_IDS="S_VNG S_ADG S_TAG" mod_policy_harden >/dev/null 2>&1
    # S_ADG has "status" before its code: both key orders are matched.
    assert_eq "$(_sdx_status)" "S_TAG W S_VNG D S_ADG D S_PRG A S_SVC A "
    assert_contains "$(cat "$POLICY_EULA")" '"id":"S_SVC","accepted":true'
    assert_contains "$(cat "$POLICY_EULA")" '"id":"S_VNG","accepted":false'
}

test_the_boot_hook_keeps_the_list_without_the_variable() {
    _policy_tv
    OYG_TOS_IDS="S_VNG" mod_policy_harden >/dev/null 2>&1
    # The boot hook runs 'oyg harden --only policy' with no OYG_TOS_IDS.
    unset OYG_TOS_IDS
    mod_policy_harden >/dev/null 2>&1
    assert_eq "$(_sdx_status)" "S_TAG W S_VNG D S_ADG A S_PRG A S_SVC A "
    assert_contains "$(cat "$POLICY_EULA")" '"id":"S_SVC","accepted":true'
}

test_an_empty_list_declines_everything_again() {
    _policy_tv
    OYG_TOS_IDS="S_VNG" mod_policy_harden >/dev/null 2>&1
    OYG_TOS_IDS="" mod_policy_harden >/dev/null 2>&1
    assert_eq "$(_sdx_status)" "S_TAG W S_VNG D S_ADG D S_PRG D S_SVC D "
}

test_status_does_not_fail_on_consents_the_list_keeps() {
    _policy_tv
    OYG_TOS_IDS="S_VNG S_ADG" mod_policy_harden >/dev/null 2>&1
    out=$(mod_policy_status 2>&1)
    assert_not_contains "$out" "still Accepted"
    assert_contains "$out" "kept accepted, not in OYG_TOS_IDS: S_PRG S_SVC"
}

test_an_id_with_other_characters_is_ignored() {
    _policy_tv
    out=$(OYG_TOS_IDS='S_VNG S/X' mod_policy_harden 2>&1)
    assert_contains "$out" "ignoring consent id 'S/X'"
    assert_eq "$(_sdx_status)" "S_TAG W S_VNG D S_ADG A S_PRG A S_SVC A "
}

test_the_dry_run_shows_job_c_and_changes_nothing() {
    _policy_tv
    before=$(tree_state "$P")
    out=$(OYG_DRY_RUN=1 OYG_TOS_IDS="S_VNG S_ADG" mod_policy_harden 2>&1)
    assert_contains "$out" "would decline 1 accepted entr(y/ies) among S_VNG S_ADG"
    assert_contains "$out" "would flip 2 entr(y/ies) among S_VNG S_ADG"
    assert_contains "$out" "nag schedule absent"
    assert_eq "$(tree_state "$P")" "$before" "the dry run changed the TV's files"
    [ -e "$OYG_ROOT/state" ] && fail "the dry run wrote state"
    return 0
}
