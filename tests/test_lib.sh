# tests/lib.sh itself: every test starts unable to touch the machine running it.

test_tests_see_no_real_processes() {
    assert_eq "$(pidof sh 2>/dev/null)" ""
    assert_eq "$(pgrep -x sh 2>/dev/null)" ""
}

test_tests_cannot_mount() {
    mount --bind /dev/null "$T_TMP/x" 2>/dev/null
    umount "$T_TMP/x" 2>/dev/null
    assert_contains "$(calls)" "mount --bind /dev/null $T_TMP/x"
    assert_contains "$(calls)" "umount $T_TMP/x"
}

test_a_test_can_still_fake_a_process() {
    stub pidof 'echo 4242'
    assert_eq "$(pidof avahi-daemon)" "4242"
}

test_device_commands_do_not_exist_unless_a_test_fakes_them() {
    for c in systemctl initctl ip route iptables luna-send node nslookup chattr ps reboot kill_helper; do
        if type "$c" >/dev/null 2>&1; then
            case $(type "$c") in *builtin*) ;; *) fail "$c is reachable: $(type "$c")" ;; esac
        fi
    done
}

# fake_proc <pid> <executable> — a process for oyg_pids_named to find, under
# the test's own $OYG_PROC.
fake_proc() {
    mkdir -p "$OYG_PROC/$1"
    ln -s "$2" "$OYG_PROC/$1/exe"
}

test_tests_find_no_real_process_by_executable() {
    . "$OYG_SRC/lib/common.sh"
    assert_eq "$(oyg_pids_named sh)" ""
}

# The kernel keeps 15 characters of a process name: "voiceinput_hidr".
# The executable's path keeps all of it (#14).
test_a_long_process_name_is_found_by_its_executable() {
    . "$OYG_SRC/lib/common.sh"
    fake_proc 4321 /usr/sbin/voiceinput_hidraw
    fake_proc 4322 /usr/sbin/voiceinput
    fake_proc 4323 /usr/sbin/com.webos.service.iotproxy
    assert_eq "$(oyg_pids_named voiceinput_hidraw)" "4321"
    assert_eq "$(oyg_pids_named voiceinput)" "4322"
    assert_eq "$(oyg_pids_named com.webos.service.iotproxy)" "4323"
    assert_eq "$(oyg_pids_named voiceinput_hidr)" ""
}

test_process_lookup_keeps_what_pidof_finds() {
    . "$OYG_SRC/lib/common.sh"
    stub pidof 'echo 77 5'
    fake_proc 4321 /usr/sbin/voiceinput_hidraw
    assert_eq "$(oyg_pids_named voiceinput_hidraw | tr '\n' ' ')" "5 77 4321 "
}
