# The home.xml and hero pictures live under $T_TMP; luna answers every call
# with a bare success, so no setting, app or push list is touched.
_launcher_tv() {
    as_root
    luna_says '{"returnValue":true}'
    load_module launcher
    LAUNCHER_HOME_XML=$T_TMP/home.xml
    LAUNCHER_HERO_IMAGES="$T_TMP/hero/*.png"
    LAUNCHER_HOME_LOG=$T_TMP/home.log
    LAUNCHER_PUSHLIST_DIR=$T_TMP/launchpoints
    LAUNCHER_WALLPAPER_DEFAULT=$T_TMP/no-wallpaper.png
    printf '%s\n' '<layout>' '<item id="qcardList" itemHeight="300"/>' '</layout>' >"$LAUNCHER_HOME_XML"
}

test_harden_fails_when_the_layout_fails() {
    _launcher_tv
    rc=0
    OYG_LAUNCHER=1 OYG_LAUNCHER_TRIM=1 mod_launcher_harden >"$T_TMP/out" 2>&1 || rc=$?
    assert_contains "$(cat "$T_TMP/out")" "wallpaper not in place"
    [ "$rc" -ne 0 ] || fail "harden returned 0 after the layout failed"
}

test_a_home_that_does_not_restart_is_not_blamed_on_the_layout() {
    _launcher_tv
    desc="the wallpaper layout"
    out=$(_mod_launcher_restart_now 1 2>&1) && fail "a failed restart returned 0"
    assert_contains "$out" "the home did not restart"
    assert_not_contains "$out" "did not take the trimmed layout"
}

test_a_home_pid_that_just_exited_is_quiet() {
    _launcher_tv
    stub pidof 'echo 99999'
    out=$(_mod_launcher_home_pid 2>&1) && fail "found a home in a process that is gone"
    assert_eq "$out" ""
}

test_harden_fails_when_home_xml_cannot_be_mounted_over() {
    _launcher_tv
    stub mount 'exit 1'
    rc=0
    OYG_LAUNCHER=1 OYG_LAUNCHER_TRIM=qcardList mod_launcher_harden >"$T_TMP/out" 2>&1 || rc=$?
    assert_contains "$(cat "$T_TMP/out")" "bind-mount over home.xml failed"
    [ "$rc" -ne 0 ] || fail "harden returned 0 after the layout failed"
}

# A call without the optional third argument once died on oyg's set -u, so
# every hide and unhide "failed" on the TV.
test_hide_and_unhide_a_launch_point() {
    _launcher_tv
    _mod_launcher_lp hideLaunchPoint com.example.app || fail "hide failed"
    _mod_launcher_lp unhideLaunchPoint com.example.app || fail "unhide failed"
    assert_contains "$(calls)" 'hideLaunchPoint {"launchPointId":"com.example.app"}'
    assert_contains "$(calls)" 'unhideLaunchPoint {"launchPointId":"com.example.app"}'
}

# LG answers "Invalid launchpoint ID" once the app behind a launch point is
# gone: restore must not fail on it forever.
test_restore_drops_a_launch_point_whose_app_is_gone() {
    _launcher_tv
    luna_says '{"returnValue":false,"errorCode":1,"errorText":"Invalid launchpoint ID"}'
    state_put launcher.hidden "webos.day_default"
    out=$(_mod_launcher_apps_restore 2>&1) || fail "restore failed: $out"
    assert_contains "$out" "no longer exists"
    assert_eq "$(state_get launcher.hidden)" ""
}

test_restore_keeps_a_launch_point_it_could_not_unhide() {
    _launcher_tv
    luna_says '{"returnValue":false,"errorCode":-1,"errorText":"busy"}'
    state_put launcher.hidden "com.example.app_default"
    _mod_launcher_apps_restore >/dev/null 2>&1 && fail "restore passed"
    assert_eq "$(state_get launcher.hidden)" "com.example.app_default"
}

# The boot hook runs harden with no options set (#16).
test_a_kept_app_stays_on_the_app_bar_at_the_next_harden_without_the_option() {
    _launcher_tv
    OYG_LAUNCHER=1
    OYG_LAUNCHER_KEEP=ui30
    mod_launcher_harden >/dev/null 2>&1
    unset OYG_LAUNCHER_KEEP
    if _mod_launcher_targets | grep -qx ui30; then fail "ui30 is hidden again"; fi
    mod_launcher_restore >/dev/null 2>&1
    _mod_launcher_targets | grep -qx ui30 || fail "restore did not forget the kept app"
}
