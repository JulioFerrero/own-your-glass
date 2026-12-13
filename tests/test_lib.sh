MODE_KEY=mic.node.pcmC0D11c.mode.orig
BOUND_KEY=mic.node.pcmC0D11c.bound

_lists() {
    load_lib
    STOP_LIST=$OYG_ROOT/units.stopped
    KILL_LIST=$OYG_ROOT/procs.killed
}

_filled_lists() {
    _lists
    oyg_list_add "$STOP_LIST" acr.service
    oyg_list_add "$KILL_LIST" acrd
}

_device() {
    load_lib
    dev=$T_TMP/pcmC0D11c
    : >"$dev" && chmod 660 "$dev"
}

_bind() {
    oyg_bind_null mic "$dev" "$MODE_KEY" "$BOUND_KEY"
}

_sleeper_pid() {
    [ "$1" = sleeper ] && t_alive "$SLEEPER" && echo "$SLEEPER"
}

# <is-active answer> <the one unit list-unit-files shows>; stop succeeds.
_systemd() {
    echo "$1" >"$T_TMP/is-active"
    printf '%s enabled\n' "$2" >"$T_TMP/unit-files"
    # shellcheck disable=SC2016 # expanded by the stub
    stub systemctl 'case $1 in
    list-unit-files) cat "$T_TMP/unit-files" ;;
    is-active) cat "$T_TMP/is-active" ;;
    is-enabled) echo enabled ;;
esac'
}

_acr_down() {
    oyg_unit_down services acr acr.service acrd services.acr.prev "$STOP_LIST" "$KILL_LIST" oyg_pids_named
}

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

test_tests_find_no_real_process_by_executable() {
    load_lib
    assert_eq "$(oyg_pids_named sh)" ""
}

# The kernel keeps 15 characters of a process name: "voiceinput_hidr".
# The executable's path keeps all of it (#14).
test_a_long_process_name_is_found_by_its_executable() {
    load_lib
    fake_proc 4321 /usr/sbin/voiceinput_hidraw
    fake_proc 4322 /usr/sbin/voiceinput
    fake_proc 4323 /usr/sbin/com.webos.service.iotproxy
    assert_eq "$(oyg_pids_named voiceinput_hidraw)" "4321"
    assert_eq "$(oyg_pids_named voiceinput)" "4322"
    assert_eq "$(oyg_pids_named com.webos.service.iotproxy)" "4323"
    assert_eq "$(oyg_pids_named voiceinput_hidr)" ""
}

test_process_lookup_keeps_what_pidof_finds() {
    load_lib
    stub pidof 'echo 77 5'
    fake_proc 4321 /usr/sbin/voiceinput_hidraw
    assert_eq "$(oyg_pids_named voiceinput_hidraw | tr '\n' ' ')" "5 77 4321 "
}

test_list_add_twice_keeps_one_entry() {
    _lists
    oyg_list_add "$STOP_LIST" acr.service
    oyg_list_add "$STOP_LIST" acr.service
    assert_eq "$(cat "$STOP_LIST")" "acr.service"
}

test_list_drop_of_the_last_entry_leaves_an_empty_list() {
    _lists
    oyg_list_add "$STOP_LIST" acr.service
    oyg_list_drop "$STOP_LIST" acr.service
    [ -f "$STOP_LIST" ] || fail "the list file is gone"
    assert_eq "$(wc -c <"$STOP_LIST" | tr -d ' ')" "0"
}

test_list_dry_run_changes_neither_list() {
    _filled_lists
    before=$(tree_state "$OYG_ROOT")
    out=$(OYG_DRY_RUN=1; oyg_list_add "$STOP_LIST" tvsd.service; oyg_list_drop "$KILL_LIST" acrd)
    assert_eq "$(tree_state "$OYG_ROOT")" "$before" "the dry run changed a list"
    assert_contains "$out" "DRY-RUN: echo tvsd.service >> $STOP_LIST"
    assert_contains "$out" "DRY-RUN: drop acrd from $KILL_LIST"
}

test_bind_null_skips_a_path_this_tv_does_not_have() {
    load_lib
    rc=0
    oyg_bind_null mic "$T_TMP/pcmC9D9c" "$MODE_KEY" "$BOUND_KEY" >/dev/null 2>&1 || rc=$?
    assert_eq "$rc" "2"
    [ ! -e "$OYG_STATE" ] || fail "state written: $(cat "$OYG_STATE")"
    assert_not_contains "$(calls)" "mount"
}

test_bind_null_records_the_mode_and_binds() {
    _device
    _bind >"$T_TMP/out" 2>&1 || fail "bind failed: $(cat "$T_TMP/out")"
    assert_eq "$(state_get "$MODE_KEY")" "660"
    assert_eq "$(file_mode "$dev")" "0"
    assert_contains "$(calls)" "mount --bind /dev/null $dev"
    assert_eq "$(state_get "$BOUND_KEY")" "1"
}

test_bind_null_twice_keeps_the_first_mode() {
    _device
    _bind >/dev/null 2>&1
    _bind >/dev/null 2>&1
    assert_eq "$(state_get "$MODE_KEY")" "660" "the second bind recorded the 000 it set"
}

# mount is a stub and oyg_mounted reads the real mountinfo, so the bind
# reads as already undone.
test_unbind_null_puts_the_mode_back_and_drops_both_keys() {
    _device
    _bind >/dev/null 2>&1
    oyg_unbind_null mic "$dev" "$MODE_KEY" "$BOUND_KEY" >"$T_TMP/out" 2>&1 \
        || fail "unbind failed: $(cat "$T_TMP/out")"
    assert_eq "$(file_mode "$dev")" "660"
    assert_eq "$(state_get "$MODE_KEY")" ""
    assert_eq "$(state_get "$BOUND_KEY")" ""
    assert_contains "$(cat "$T_TMP/out")" "already unbound"
    assert_not_contains "$(calls)" "umount"
}

test_kill_named_stops_what_the_lookup_finds() {
    load_lib
    SLEEPER=$(t_sleeper)
    out=$(oyg_kill_named sleeper _sleeper_pid) || fail "oyg_kill_named saw a survivor: $out"
    assert_contains "$out" "pid $SLEEPER TERM"
    ! t_alive "$SLEEPER" || fail "pid $SLEEPER is still running"
}

test_kill_named_in_a_dry_run_kills_nothing() {
    load_lib
    SLEEPER=$(t_sleeper)
    out=$(OYG_DRY_RUN=1 oyg_kill_named sleeper _sleeper_pid)
    assert_eq "$out" "pid 99999 TERM
pid 99999 KILL"
    t_alive "$SLEEPER" || fail "the dry run killed pid $SLEEPER"
}

test_unit_down_records_the_state_and_both_lists() {
    _lists
    _systemd active acr.service
    _acr_down >"$T_TMP/out" 2>&1 || fail "unit_down failed: $(cat "$T_TMP/out")"
    assert_eq "$(state_get services.acr.prev)" "active/enabled|proc=stopped"
    assert_contains "$(calls)" "systemctl stop acr.service"
    assert_eq "$(cat "$STOP_LIST")" "acr.service"
    assert_eq "$(cat "$KILL_LIST")" "acrd"
}

# After a reboot the boot hook has already stopped the unit: recording that
# would make restore leave it stopped.
test_unit_down_keeps_the_first_recorded_state() {
    _lists
    _systemd active acr.service
    _acr_down >/dev/null 2>&1
    _systemd inactive acr.service
    _acr_down >/dev/null 2>&1
    assert_eq "$(state_get services.acr.prev)" "active/enabled|proc=stopped"
}

test_unit_down_of_a_unit_this_tv_lacks_says_unit_absent() {
    _lists
    _systemd active avahi-daemon.service
    out=$(_acr_down 2>&1)
    assert_contains "$out" "unit absent"
    assert_not_contains "$(calls)" "systemctl stop"
}

test_lists_clear_removes_both_lists_and_names_what_was_left() {
    _filled_lists
    out=$(oyg_lists_clear services "$STOP_LIST" "$KILL_LIST" 2>&1)
    assert_contains "$(printf '%s\n' "$out" | grep 'stop list')" "acr.service"
    assert_contains "$(printf '%s\n' "$out" | grep 'kill list')" "acrd"
    [ ! -e "$STOP_LIST" ] && [ ! -e "$KILL_LIST" ] || fail "a list is still there"
}

test_lists_clear_in_a_dry_run_does_nothing() {
    _filled_lists
    before=$(tree_state "$OYG_ROOT")
    out=$(OYG_DRY_RUN=1 oyg_lists_clear services "$STOP_LIST" "$KILL_LIST" 2>&1)
    assert_eq "$(tree_state "$OYG_ROOT")" "$before" "the dry run changed a list"
    assert_eq "$out" ""
}

# A watcher can exit between the pid check and the read of its cmdline.
test_watcher_check_is_quiet_when_the_cmdline_is_gone() {
    load_lib
    mkdir -p "$OYG_WATCHERS"
    t_sleeper >"$OYG_WATCHERS/watch-x.pid"
    out=$(oyg_watcher_alive "$OYG_ROOT/watch-x.sh" 2>&1)
    assert_eq "$out" ""
}

# The same for every cmdline read: with the input redirect first, the shell
# reports the missing file before 2> is in place.
test_no_cmdline_read_puts_its_error_redirect_last() {
    got=$(cd "$OYG_SRC" && grep -nE '<"[^"]*cmdline" 2>' oyg install.sh uninstall.sh lib/*.sh modules/*.sh scripts/*.sh)
    assert_eq "$got" ""
}

test_mode_like_copies_the_mode_of_the_file_it_replaces() {
    load_lib
    : >"$T_TMP/orig" && chmod 600 "$T_TMP/orig"
    : >"$T_TMP/new" && chmod 600 "$T_TMP/new"
    oyg_mode_like "$T_TMP/orig" "$T_TMP/new"
    assert_eq "$(file_mode "$T_TMP/new")" "600"
}

test_mode_like_prefers_the_backups_mode() {
    load_lib
    : >"$T_TMP/orig" && chmod 600 "$T_TMP/orig"
    : >"$T_TMP/backup" && chmod 640 "$T_TMP/backup"
    : >"$T_TMP/new"
    oyg_mode_like "$T_TMP/orig" "$T_TMP/new" "$T_TMP/backup"
    assert_eq "$(file_mode "$T_TMP/new")" "640"
}

# The boot hook runs modules with none of the options a harden was given (#16).
test_an_option_given_once_is_read_back_when_unset() {
    as_root
    load_lib
    OYG_T_OPT="a b"
    oyg_option_save OYG_T_OPT t.opt
    unset OYG_T_OPT
    assert_eq "$(oyg_option OYG_T_OPT t.opt)" "a b"
}

test_an_option_set_empty_clears_what_was_saved() {
    as_root
    load_lib
    state_put t.opt "a b"
    OYG_T_OPT=
    oyg_option_save OYG_T_OPT t.opt
    unset OYG_T_OPT
    assert_eq "$(oyg_option OYG_T_OPT t.opt)" ""
}

test_a_set_option_wins_over_what_was_saved() {
    as_root
    load_lib
    state_put t.opt "a b"
    OYG_T_OPT=c
    assert_eq "$(oyg_option OYG_T_OPT t.opt)" "c"
}

# ls -l output was split on spaces, so a path with a space lost its name.
test_an_executable_path_with_a_space_is_still_found() {
    load_lib
    fake_proc 4331 "/opt/my apps/voiceinput_hidraw"
    fake_proc 4332 "/usr/sbin/voiceinput_hidraw (deleted)"
    assert_eq "$(oyg_pids_named voiceinput_hidraw | tr '\n' ' ')" "4331 4332 "
}

test_an_option_name_that_is_not_a_name_is_refused() {
    as_root
    load_lib
    if oyg_option "x} ; touch $T_TMP/ran ; : \${x" t.opt 2>/dev/null; then fail "a bad name was accepted"; fi
    [ ! -e "$T_TMP/ran" ] || fail "the name ran as shell code"
}
