_capture_tv() {
    as_root
    CAPTURE_PATH=$T_TMP/capture.rgb
    load_module capture
}

test_a_dry_run_restore_keeps_the_immutable_flag() {
    _capture_tv
    printf 'rgb' >"$CAPTURE_PATH"
    stub chattr
    mod_capture_harden >/dev/null 2>&1
    assert_eq "$(state_get capture.strategy)" "chattr-immutable"
    : >"$T_CALLS"
    out=$(OYG_DRY_RUN=1 mod_capture_restore 2>&1)
    assert_not_contains "$(calls)" "chattr"
    assert_contains "$out" "DRY-RUN: chattr -i $CAPTURE_PATH"
}

test_restore_drops_the_keys_of_a_file_missing_at_harden() {
    _capture_tv
    mod_capture_harden >/dev/null 2>&1
    assert_eq "$(state_get capture.file.missing_at_harden)" "1"
    mod_capture_restore >/dev/null 2>&1
    assert_eq "$(grep '^capture\.' "$OYG_ROOT/state")" ""
}
