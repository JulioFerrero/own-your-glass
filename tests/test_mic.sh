_pcm() {
    printf '%s\n' "$@" >"$T_TMP/pcm"
    OYG_PROC_ASOUND_PCM=$T_TMP/pcm
    export OYG_PROC_ASOUND_PCM
}

_no_sound_devices() {
    [ ! -d /dev/snd ] || skip "this machine has real sound devices"
}

test_capture_nodes_come_from_proc_asound() {
    _pcm '00-00: PCM : PCM : playback 1' '00-11: MIC : MIC : capture 1'
    load_module mic
    nodes=$(OYG_TMPDIR="$T_TMP" mod_mic_list_capture_nodes)
    assert_eq "$nodes" "/dev/snd/pcmC0D11c"
}

test_listing_capture_nodes_leaves_no_files() {
    _pcm '00-11: MIC : MIC : capture 1'
    mkdir "$T_TMP/scratch"
    load_module mic
    OYG_TMPDIR="$T_TMP/scratch" mod_mic_list_capture_nodes >/dev/null
    assert_eq "$(ls -A "$T_TMP/scratch")" ""
}

# The 43UM7300 (webOS 4): eight playback devices, no capture device. Its only
# microphone is in the Magic Remote, which the voice module covers.
_playback_only() {
    _no_sound_devices
    _pcm "$(printf '00-%02d: Mars PCM : Mars PCM : playback 8\n' 0 1 2 3 4 5 6 7)"
    as_root
    load_module mic
}

test_a_tv_without_capture_devices_has_no_mic_to_mute() {
    _playback_only
    assert_eq "$(mod_mic_list_capture_nodes)" ""
}

test_harden_without_capture_devices_mutes_nothing() {
    _playback_only
    out=$(mod_mic_harden 2>&1)
    assert_contains "$out" "no built-in microphone"
    assert_not_contains "$(calls)" "mount"
}

test_status_without_capture_devices_says_so() {
    _playback_only
    assert_contains "$(mod_mic_status 2>&1)" "N/A      mic: no built-in microphone"
}

test_with_nothing_to_scan_the_known_list_is_used() {
    _no_sound_devices
    OYG_PROC_ASOUND_PCM=$T_TMP/none
    export OYG_PROC_ASOUND_PCM
    load_module mic
    [ -r /proc/asound/pcm ] && skip "this machine has /proc/asound/pcm"
    assert_contains "$(mod_mic_list_capture_nodes)" "/dev/snd/pcmC0D11c"
}

# webOS 11 (#17): card 1 names its capture devices, and only one of them is
# a microphone. Card 0's are unnamed and keep the numeric exclusions.
_webos11_pcm() {
    _pcm \
        '00-00: lg115x.0 :  : playback 1' \
        '00-10: lg115x.10 :  : capture 1' \
        '00-11: lg115x.11 :  : capture 1' \
        '00-12: lg115x.12 :  : capture 1' \
        '00-13: lg115x.13 :  : capture 1' \
        '00-14: lg115x.14 :  : capture 1' \
        '00-15: lg115x.15 :  : capture 1' \
        '01-00: WoV PDM Mic : WoV PDM Mic : capture 1' \
        '01-01: SpeakerFeedback : SpeakerFeedback : capture 1' \
        '01-02: MixerCapture : MixerCapture : capture 1' \
        '01-03: SoundEngineCapture : SoundEngineCapture : capture 1' \
        '01-04: BluetoothCapture : BluetoothCapture : capture 1'
}

test_loopbacks_named_by_the_driver_are_left_alone() {
    _no_sound_devices
    _webos11_pcm
    load_module mic
    nodes=$(mod_mic_list_capture_nodes | tr '\n' ' ')
    assert_eq "$nodes" "/dev/snd/pcmC0D11c /dev/snd/pcmC0D12c /dev/snd/pcmC0D13c /dev/snd/pcmC0D15c /dev/snd/pcmC1D0c "
}

test_webos10_names_keep_the_same_microphones() {
    _no_sound_devices
    _pcm \
        '00-07: MARS PCM : MARS PCM : playback 1' \
        '00-10: MARS PCM : MARS PCM : capture 1' \
        '00-11: MARS ES : MARS ES : capture 1' \
        '00-12: MARS DSNOOP : MARS DSNOOP : capture 1' \
        '00-13: MARS CAPTURE_TEST : MARS CAPTURE_TEST : capture 1' \
        '00-14: MARS WOWCAST : MARS WOWCAST : capture 1' \
        '01-00: MARS2 FARFIELD : MARS PCM : capture 1'
    load_module mic
    nodes=$(mod_mic_list_capture_nodes | tr '\n' ' ')
    assert_eq "$nodes" "/dev/snd/pcmC0D11c /dev/snd/pcmC0D12c /dev/snd/pcmC0D13c /dev/snd/pcmC1D0c "
}

test_a_tv_with_only_loopbacks_has_no_mic() {
    _no_sound_devices
    _pcm '01-04: BluetoothCapture : BluetoothCapture : capture 1'
    load_module mic
    assert_eq "$(mod_mic_list_capture_nodes)" ""
}

test_harden_gives_back_a_loopback_an_older_version_bound() {
    _no_sound_devices
    _webos11_pcm
    as_root
    load_module mic
    mkdir -p "$OYG_ROOT"
    printf '%s\n' 'mic.node.pcmC1D4c.mode.orig=660' 'mic.node.pcmC1D4c.bound=1' \
        'mic.node.pcmC1D0c.bound=1' >"$OYG_ROOT/state"
    out=$(mod_mic_harden 2>&1)
    assert_contains "$out" "released /dev/snd/pcmC1D4c"
    assert_eq "$(grep -c '^mic.node.pcmC1D4c' "$OYG_ROOT/state")" "0"
    assert_contains "$(cat "$OYG_ROOT/state")" "mic.node.pcmC1D0c.bound=1"
}

_bound_node_records() {
    load_module mic
    oyg_mounted() { return 0; }
    stub arecord "$1"
    _mod_mic_check /dev/snd/pcmC1D0c
}

# A silent room records as all-zero bytes, and $(...) drops NULs.
test_status_fails_when_a_bound_mic_still_records_silence() {
    out=$(_bound_node_records 'head -c 32000 /dev/zero')
    assert_eq "$out" "FAIL     mic: hw:1,0 (/dev/snd/pcmC1D0c) bound BUT arecord produced 32000 bytes — re-apply required"
}

test_status_is_ok_when_arecord_cannot_open_a_bound_mic() {
    out=$(_bound_node_records 'echo "audio open error" >&2; exit 1')
    assert_eq "$out" "OK       mic: hw:1,0 (/dev/snd/pcmC1D0c) bound, arecord produced 0 bytes / rc=1"
}
