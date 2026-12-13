# The eula list (Job B) and one SDX store (Job C) in the shape webOS 10 and 11
# write. No other policy file exists, so Jobs D to F find nothing to do.
_policy_tv() {
    as_root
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
    # The boot hook runs 'oyg harden --only policy' with no OYG_TOS_IDS (#16).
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

# The entry-count check is there to catch a broken rewrite, not a consent LG
# added after the first harden.
test_a_consent_lg_adds_later_is_declined_not_rolled_back() {
    _policy_tv
    mod_policy_harden >/dev/null 2>&1
    printf '%s\n' '{"statusList":[{"managementTypeCode":"S_TAG","status": "W"},' \
        '{"managementTypeCode":"S_VNG","status": "D"},{"managementTypeCode":"S_NEW","status": "A"}]}' \
        >"$POLICY_SDX_STORE_CMN"
    mod_policy_harden >/dev/null 2>&1
    assert_eq "$(_sdx_status)" "S_TAG W S_VNG D S_NEW D "
}

test_a_dot_in_an_id_matches_only_a_dot() {
    _policy_tv
    printf '%s' '{"eulaList":[{"id":"S.V","accepted":true},{"id":"SxV","accepted":true}]}' >"$POLICY_EULA"
    printf '%s\n' '{"statusList":[{"managementTypeCode":"S.V","status": "A"},{"managementTypeCode":"SxV","status": "A"}]}' \
        >"$POLICY_SDX_STORE_CMN"
    out=$(OYG_DRY_RUN=1 OYG_TOS_IDS="S.V" mod_policy_harden 2>&1)
    assert_contains "$out" "would decline 1 accepted entr(y/ies) among S.V"
    OYG_TOS_IDS="S.V" mod_policy_harden >/dev/null 2>&1
    assert_contains "$(cat "$POLICY_EULA")" '"id":"S.V","accepted":false'
    assert_contains "$(cat "$POLICY_EULA")" '"id":"SxV","accepted":true'
    assert_eq "$(_sdx_status)" "S.V D SxV A "
    assert_contains "$(mod_policy_status 2>&1)" "allow-list S.V all declined"
}

test_status_puts_a_space_after_the_colon() {
    _policy_tv
    OYG_TOS_IDS="S_VNG" mod_policy_harden >/dev/null 2>&1
    assert_contains "$(mod_policy_status 2>&1)" "policy/sdx.unknown: S_TAG=W S_VNG=D"
    sed 's/"id":"S_VNG","accepted":false/"id":"S_VNG","accepted":true/' "$POLICY_EULA" >"$P/e" && mv "$P/e" "$POLICY_EULA"
    sed 's/"S_VNG","status": "D"/"S_VNG","status": "A"/' "$POLICY_SDX_STORE_CMN" >"$P/s" && mv "$P/s" "$POLICY_SDX_STORE_CMN"
    out=$(mod_policy_status 2>&1)
    assert_contains "$out" "allow-list entries still accepted: S_VNG"
    assert_contains "$out" "still Accepted: S_VNG"
}

test_a_job_b_failure_still_runs_the_other_jobs() {
    _policy_tv
    printf '%s\n' '{"eulaList":[{"id":"S_SVC","accepted":true}]} x' >"$POLICY_EULA"
    rc=0
    mod_policy_harden >"$T_TMP/out" 2>&1 || rc=$?
    assert_contains "$(cat "$T_TMP/out")" "lost its outer { }"
    assert_contains "$(cat "$T_TMP/out")" "nag schedule absent"
    assert_eq "$(_sdx_status)" "S_TAG W S_VNG D S_ADG D S_PRG D S_SVC D "
    [ "$rc" -ne 0 ] || fail "harden returned 0 after Job B failed"
}

# A failed check must leave LG's file as it was: rolling back to the first
# backup would bring back consents LG has since changed.
test_a_rewrite_that_fails_its_check_leaves_the_file_alone() {
    _policy_tv
    cp "$POLICY_EULA" "$T_TMP/before"
    rc=0
    _policy_rewrite "$POLICY_EULA" "$T_TMP/bak" false -e 's/true/false/g' || rc=$?
    assert_eq "$rc" "2"
    cmp -s "$POLICY_EULA" "$T_TMP/before" || fail "the file changed: $(cat "$POLICY_EULA")"
}

test_a_store_whose_rewrite_loses_an_entry_is_left_alone() {
    _policy_tv
    cp "$POLICY_SDX_STORE_CMN" "$T_TMP/before"
    _policy_sdx_count_entries() { case $1 in "$POLICY_SDX_STORE_CMN") echo 5 ;; *) echo 4 ;; esac; }
    out=$(_policy_sdx_harden "$POLICY_SDX_STORE_CMN" "" 2>&1) && fail "harden passed: $out"
    assert_contains "$out" "store left unchanged"
    cmp -s "$POLICY_SDX_STORE_CMN" "$T_TMP/before" || fail "the store changed"
}

# The boot hook runs harden with no options set (#16).
test_a_kept_setting_stays_kept_at_the_next_harden_without_the_option() {
    _policy_tv
    OYG_POLICY_KEEP=allowMobileDeviceAccess
    mod_policy_harden >/dev/null 2>&1
    unset OYG_POLICY_KEEP
    mod_policy_harden >/dev/null 2>&1
    _policy_keep allowMobileDeviceAccess || fail "the next harden forgot the kept setting"
}

test_restore_forgets_the_kept_settings() {
    _policy_tv
    OYG_POLICY_KEEP=hbbTV
    mod_policy_harden >/dev/null 2>&1
    unset OYG_POLICY_KEEP
    mod_policy_restore >/dev/null 2>&1
    if _policy_keep hbbTV; then fail "restore kept the list"; fi
}

test_status_does_not_fail_a_kept_ssap_port() {
    _policy_tv
    POLICY_SSAP_XINETD=$P/ssg_https
    printf 'service ssg_https\n{\n    port = 3001\n}\n' >"$POLICY_SSAP_XINETD"
    OYG_POLICY_KEEP=allowMobileDeviceAccess
    assert_eq "$(_policy_ssap_status)" ""
}

# Every id rejected left an empty list, and an empty list declines every consent.
test_a_list_of_only_rejected_ids_changes_nothing() {
    _policy_tv
    before=$(cat "$POLICY_EULA")
    OYG_TOS_IDS="foo/bar ref=1"
    if mod_policy_harden >"$T_TMP/out" 2>&1; then fail "harden passed"; fi
    assert_eq "$(cat "$POLICY_EULA")" "$before"
    assert_eq "$(_sdx_status)" "S_TAG W S_VNG A S_ADG A S_PRG A S_SVC A "
}

# oyg marks the module wanted before it runs: the boot hook would then run it
# with no list, which declines every consent.
test_rejected_ids_on_a_first_harden_leave_nothing_for_the_boot_hook() {
    _policy_tv
    state_put policy.wanted 1
    OYG_TOS_IDS="foo/bar"
    mod_policy_harden >/dev/null 2>&1
    assert_eq "$(state_get policy.wanted)" ""
}

test_rejected_ids_after_a_harden_keep_the_saved_list() {
    _policy_tv
    OYG_TOS_IDS="S_VNG"
    mod_policy_harden >/dev/null 2>&1
    state_put policy.wanted 1
    OYG_TOS_IDS="foo/bar"
    mod_policy_harden >/dev/null 2>&1
    assert_eq "$(state_get policy.wanted)" "1"
    assert_eq "$(state_get policy.eula.allow)" "S_VNG"
}
