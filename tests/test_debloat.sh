# shellcheck source=tests/upstart.sh
. "$T_DIR/upstart.sh"

_root_tv() {
    as_root
    luna_says '{"returnValue":true}'
}

# The 43UM7300's debloat targets: avahi and rdxd respawn, dmost runs as
# required_dmost. The rest of the list does not exist on webOS 4.
_webos4() {
    _root_tv
    upstart_stub
    upstart_job avahi-daemon running "minimal-boot-done"
    upstart_job avahi-adaptor running "started avahi-daemon"
    upstart_job rdxd running "minimal-boot-done"
    upstart_job required_dmost running "((boot-done and started connman) and started umediaserver)"
    load_module debloat
}

test_harden_stops_the_upstart_jobs() {
    _webos4
    mod_debloat_harden >"$T_TMP/out" 2>&1
    for job in avahi-daemon avahi-adaptor rdxd required_dmost; do
        assert_contains "$(calls)" "initctl stop $job"
        assert_eq "$(initctl status "$job")" "$job stop/waiting" "$job"
    done
}

test_harden_leaves_missing_jobs_alone() {
    _webos4
    mod_debloat_harden >/dev/null 2>&1
    assert_not_contains "$(calls)" "initctl stop com.webos.service.mycar"
    assert_not_contains "$(calls)" "initctl stop ninfod"
}

test_status_is_ok_after_harden() {
    _webos4
    mod_debloat_harden >/dev/null 2>&1
    out=$(mod_debloat_status 2>&1)
    assert_contains "$out" "OK       avahi-daemon"
    assert_contains "$out" "OK       dmost"
}

test_restore_starts_the_jobs_again() {
    _webos4
    mod_debloat_harden >/dev/null 2>&1
    mod_debloat_restore >/dev/null 2>&1
    for job in avahi-daemon rdxd required_dmost; do
        assert_eq "$(initctl status "$job")" "$job start/running, process 200" "$job"
    done
}

test_without_an_init_tool_the_other_passes_still_run() {
    _root_tv
    load_module debloat
    mod_debloat_harden >"$T_TMP/out" 2>&1
    assert_not_contains "$(cat "$T_TMP/out")" "systemctl not found"
    assert_contains "$(calls)" "luna-send"   # the background-apps pass ran
}

test_harden_on_systemd_still_uses_systemctl() {
    _root_tv
    # shellcheck disable=SC2016 # expanded by the stub
    stub systemctl 'case $1 in list-unit-files) echo "avahi-daemon.service enabled" ;; is-active) echo active ;; is-enabled) echo enabled ;; esac'
    load_module debloat
    mod_debloat_harden >/dev/null 2>&1
    assert_contains "$(calls)" "systemctl stop avahi-daemon.service"
}

test_dry_run_does_not_report_a_kill_that_never_happened() {
    _webos4
    stub pidof 'echo 3049'
    out=$(OYG_DRY_RUN=1 mod_debloat_harden 2>&1)
    assert_not_contains "$out" "still running after TERM+KILL"
}

test_status_keeps_every_pid_of_a_binary_on_one_line() {
    _root_tv
    load_module debloat
    mkdir -p "$T_TMP/usr/sbin"
    : >"$T_TMP/usr/sbin/uploadd"
    DEBLOAT_UNITS_SPEC=""
    DEBLOAT_BINARIES_SPEC="$T_TMP/usr/sbin/uploadd|uploadd"
    DEBLOAT_APPS_SPEC=""
    oyg_mounted() { return 0; }
    fake_proc 4321 /usr/sbin/uploadd
    fake_proc 4322 /usr/sbin/uploadd
    out=$(mod_debloat_status 2>&1)
    assert_eq "$out" "FAIL     uploadd ($T_TMP/usr/sbin/uploadd) bound but process still running (pids: 4321 4322)"
}

# familycare and cups-lpd have no process column.
_harden_units_without_a_process() {
    _root_tv
    # shellcheck disable=SC2016 # expanded by the stub
    stub systemctl 'case $1 in list-unit-files) printf "%s enabled\n" com.webos.service.familycare.service cups-lpd.socket ;; is-active) echo active ;; is-enabled) echo enabled ;; esac'
    load_module debloat
    mod_debloat_harden >"$T_TMP/out" 2>&1
}

test_a_unit_without_a_process_is_not_logged_as_on_the_kill_list() {
    _harden_units_without_a_process
    out=$(cat "$T_TMP/out")
    assert_contains "$out" "familycare added to boot-enforced stop list"
    assert_not_contains "$out" "familycare added to boot-enforced kill list"
    assert_not_contains "$out" "cups-lpd added to boot-enforced kill list"
}

test_a_stopped_unit_says_what_became_of_its_process() {
    _harden_units_without_a_process
    out=$(cat "$T_TMP/out")
    assert_contains "$out" "familycare — unit stopped"
    assert_not_contains "$out" "unit stopped ()"
}
