# Status says "process gone" only when this finds nothing: a lookup by the
# 15-character process name missed voiceinput_hidraw on webOS 11 (#14).
test_voice_finds_voiceinput_hidraw_by_its_executable() {
    load_module voice
    fake_proc 4321 /usr/sbin/voiceinput_hidraw
    assert_eq "$(_mod_voice_pids_for voiceinput_hidraw)" "4321"
}

test_debloat_finds_its_long_names_by_executable() {
    load_module debloat
    fake_proc 5150 /usr/sbin/amazon-alexa-adapter
    assert_eq "$(_mod_debloat_pids_for amazon-alexa-adapter)" "5150"
}

# The app reads one status row per line: a second pid on its own line shows
# as a broken row.
test_voice_status_keeps_every_pid_on_one_line() {
    load_module voice
    mkdir -p "$T_TMP/usr/sbin"
    : >"$T_TMP/usr/sbin/voiceinput"
    VOICE_TARGETS=$T_TMP/usr/sbin/voiceinput
    oyg_mounted() { return 0; }
    fake_proc 4321 /usr/sbin/voiceinput
    fake_proc 4322 /usr/sbin/voiceinput
    out=$(mod_voice_status 2>&1)
    assert_eq "$out" "FAIL     voice: voiceinput ($T_TMP/usr/sbin/voiceinput) bound but process still running (pids: 4321 4322)"
}

# A process that exits mid-scan leaves a /proc entry without its cmdline.
test_debloat_argv_scan_is_quiet_about_a_process_that_just_exited() {
    load_module debloat
    mkdir -p "$OYG_PROC/4321"
    out=$(_mod_debloat_pids_for cmd:iotjs:com.webos.service.familycare 2>&1)
    assert_eq "$out" ""
}
