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
