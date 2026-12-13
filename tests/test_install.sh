# shellcheck source=tests/upstart.sh
. "$T_DIR/upstart.sh"
# shellcheck source=tests/tv.sh
. "$T_DIR/tv.sh"

_run_install() {
    as_root
    stub node
    OYG_DST=$T_TMP/dst INITD=$T_TMP/initd OYG_FORCE_UNSUPPORTED=1 \
        OYG_OTHER_APP=${OYG_OTHER_APP:-$T_TMP/no-app} \
        sh "$OYG_SRC/install.sh" >"$T_TMP/install.out" 2>&1
}

_install() {
    stub ip 'echo "default via 192.168.1.1 dev wlan0"'
    _run_install || fail "install failed: $(cat "$T_TMP/install.out")"
    printf 'contentminer.service\n' >"$T_TMP/dst/services.stopped"
    printf 'avahi-daemon.service\ndmost.service\n' >"$T_TMP/dst/debloat.units.stopped"
}

# The hook's late pass waits OYG_HOOK_LATE_SECS (120 on a TV); 0 here. It runs
# in the background with fd 3 open, so cat ends only once it has ended too.
_boot() {
    OYG_HOOK_LATE_SECS=${OYG_HOOK_LATE_SECS:-0} sh "$T_TMP/initd/oyg" 3>&1 >"$T_TMP/boot.out" 2>&1 | cat
}

_webos4_contentminer() {
    upstart_stub
    upstart_job contentminer "$1" "minimal-boot-done"
    upstart_job avahi-daemon running "minimal-boot-done"
    upstart_job required_dmost running "boot-done"
}

_watch_capture_once() {
    sh "$T_TMP/dst/watch-capture.sh" & w=$!
    sleep 1; kill "$w" 2>/dev/null; wait "$w" 2>/dev/null
}

test_boot_hook_stops_recorded_services_through_upstart() {
    _install
    _webos4_contentminer running
    _boot
    assert_contains "$(calls)" "initctl stop contentminer"
    assert_contains "$(calls)" "initctl stop avahi-daemon"
    assert_contains "$(calls)" "initctl stop required_dmost"
    assert_eq "$(initctl status required_dmost)" "required_dmost stop/waiting"
}

test_boot_hook_on_systemd_still_uses_systemctl() {
    _install
    # shellcheck disable=SC2016 # expanded by the stub
    stub systemctl 'case $1 in list-unit-files) printf "%s enabled\n" contentminer.service avahi-daemon.service dmost.service ;; esac'
    _boot
    assert_contains "$(calls)" "systemctl stop contentminer.service"
    assert_contains "$(calls)" "systemctl stop dmost.service"
}

test_variant_c_refuses_without_systemd_and_touches_nothing() {
    upstart_stub
    mkdir -p "$OYG_ROOT"
    printf 'previous run\n' >"$OYG_ROOT/go-c.log"
    : >"$OYG_ROOT/go-c.done"
    if sh "$OYG_SRC/scripts/go-c.sh" >"$T_TMP/out" 2>&1 </dev/null; then
        fail "go-c.sh should refuse: $(cat "$T_TMP/out")"
    fi
    assert_contains "$(cat "$T_TMP/out")" "Variant C needs systemd"
    assert_not_contains "$(calls)" "mount"
    assert_eq "$(cat "$OYG_ROOT/go-c.log")" "previous run"
    [ -e "$OYG_ROOT/go-c.done" ] || fail "go-c.done was removed"
}

test_boot_hook_without_its_library_still_runs() {
    _install
    rm "$T_TMP/dst/lib/common.sh"
    stub systemctl
    _boot
    assert_contains "$(calls)" "systemctl stop contentminer.service"
    assert_contains "$(cat "$T_TMP/dst/boot.log")" "boot-hook done"
}

test_boot_hook_tells_a_job_that_was_not_running_apart() {
    _install
    _webos4_contentminer waiting
    _boot
    assert_contains "$(cat "$T_TMP/dst/boot.log")" "services: contentminer.service was not running"
    assert_contains "$(cat "$T_TMP/dst/boot.log")" "debloat: stopped avahi-daemon.service"
}

test_boot_hook_late_pass_stops_a_job_upstart_started_later() {
    _install
    upstart_stub
    upstart_job contentminer waiting "rest-boot-done"
    upstart_job avahi-daemon waiting "minimal-boot-done"
    upstart_job required_dmost waiting "boot-done"
    OYG_HOOK_LATE_SECS=3 _boot &
    boot=$!
    n=0
    until grep -q 'boot-hook done' "$T_TMP/dst/boot.log" 2>/dev/null; do
        n=$((n + 1))
        [ "$n" -lt 20 ] || fail "the hook never finished: $(cat "$T_TMP/boot.out")"
        sleep 1
    done
    upstart_job contentminer running "rest-boot-done"   # its start event comes after the hook
    wait "$boot"
    assert_eq "$(initctl status contentminer)" "contentminer stop/waiting"
    assert_contains "$(cat "$T_TMP/dst/boot.log")" "services, late: stopped contentminer.service"
}

# A test that ended before the late pass would leave it running, to write into
# a folder already removed.
test_a_boot_hook_test_waits_for_the_late_pass() {
    _install
    # shellcheck disable=SC2016 # expanded by the stub
    stub systemctl 'case $1 in list-unit-files) printf "%s enabled\n" contentminer.service ;; esac'
    OYG_HOOK_LATE_SECS=2 _boot
    assert_contains "$(cat "$T_TMP/dst/boot.log")" "services, late: stopped contentminer.service"
}

# On a TV the late pass starts while the main block may still be writing (a
# hook that runs past 120 s): the main block must not write over its lines.
test_boot_hook_keeps_the_late_pass_lines_of_a_slow_hook() {
    _install
    # shellcheck disable=SC2016 # expanded by the stub
    stub systemctl 'case $1 in list-unit-files) printf "%s enabled\n" contentminer.service avahi-daemon.service dmost.service ;; esac'
    # shellcheck disable=SC2016 # expanded by the stub
    stub date 'case $* in *done*) sleep 2 ;; esac; exec "$T_TMP/bin/date" "$@"'
    _boot
    log=$(cat "$T_TMP/dst/boot.log")
    assert_contains "$log" "services, late: stopped contentminer.service"
    assert_contains "$log" "debloat, late: stopped dmost.service"
    assert_contains "$log" "boot-hook done"
}

test_network_module_skips_variant_c_without_systemd() {
    upstart_stub
    as_root
    load_module network
    out=$(OYG_DNS_VARIANT_C=1 _mod_network_variant_c_harden "$OYG_SRC/scripts/dns.sh" 2>&1)
    assert_contains "$out" "Variant C skipped"
    assert_not_contains "$out" "restarting ConnMan"
}

test_boot_hook_skips_services_this_tv_does_not_have() {
    _install
    printf 'contentminer.service\nobjectdetection.service\n' >"$T_TMP/dst/services.stopped"
    _webos4_contentminer running
    _boot
    assert_not_contains "$(cat "$T_TMP/dst/boot.log")" "could not stop objectdetection"
    assert_contains "$(cat "$T_TMP/dst/boot.log")" "services: stopped contentminer.service"
}

# The other project named Own Your Glass (fivefold3/own-your-glass) installs
# to the same folder: installing over it, or uninstalling with rm -rf, would
# wreck its state and backups.
test_install_refuses_next_to_the_other_toolkits_boot_hook() {
    mkdir -p "$T_TMP/initd"
    : >"$T_TMP/initd/own-your-glass"
    _run_install && fail "install went ahead: $(cat "$T_TMP/install.out")"
    assert_contains "$(cat "$T_TMP/install.out")" "fivefold3/own-your-glass"
    [ -e "$T_TMP/dst/oyg" ] && fail "install copied files anyway"
    [ -e "$T_TMP/initd/oyg" ] && fail "install wrote its boot hook anyway"
    return 0
}

test_install_refuses_over_the_other_toolkits_state_folder() {
    mkdir -p "$T_TMP/dst/state/policy"
    _run_install && fail "install went ahead"
    [ -e "$T_TMP/dst/oyg" ] && fail "install copied files anyway"
    return 0
}

test_install_refuses_when_only_the_other_app_is_installed() {
    mkdir -p "$T_TMP/app"
    OYG_OTHER_APP=$T_TMP/app
    _run_install && fail "install went ahead"
    return 0
}

test_uninstall_keeps_a_folder_the_other_toolkit_uses() {
    _install
    mkdir -p "$T_TMP/dst/toolkit"
    : >"$T_TMP/dst/toolkit/oyg"
    printf '#!/bin/sh\nexit 0\n' >"$T_TMP/dst/oyg"
    OYG_DST=$T_TMP/dst INIT_HOOK=$T_TMP/initd/oyg OYG_OTHER_APP=$T_TMP/no-app \
        sh "$OYG_SRC/uninstall.sh" >"$T_TMP/uninstall.out" 2>&1
    [ -e "$T_TMP/dst/toolkit/oyg" ] || fail "uninstall removed the other toolkit: $(cat "$T_TMP/uninstall.out")"
    [ -e "$T_TMP/initd/oyg" ] && fail "uninstall left its boot hook"
    assert_contains "$(cat "$T_TMP/uninstall.out")" "the folder is kept"
}

# Without pkill every process is scanned, and some exit mid-scan.
test_uninstall_is_quiet_about_a_process_that_exits_mid_scan() {
    _install
    printf '#!/bin/sh\nexit 0\n' >"$T_TMP/dst/oyg"
    OYG_DST=$T_TMP/dst INIT_HOOK=$T_TMP/initd/oyg OYG_OTHER_APP=$T_TMP/no-app \
        sh "$OYG_SRC/uninstall.sh" >"$T_TMP/uninstall.out" 2>&1
    assert_not_contains "$(cat "$T_TMP/uninstall.out")" "cmdline"
}

# At boot OYG_ROOT is not in the environment: set but not exported, every
# oyg the hook ran used the default folder.
test_boot_hook_hands_its_folder_to_oyg() {
    _install
    printf 'capture.wanted=1\n' >"$T_TMP/dst/state"
    # shellcheck disable=SC2016 # expanded by the fake oyg
    printf '#!/bin/sh\necho "${OYG_ROOT:-unset}" >>"%s"\n' "$T_TMP/seen" >"$T_TMP/dst/oyg"
    (unset OYG_ROOT; _boot)
    assert_eq "$(cat "$T_TMP/seen")" "$T_TMP/dst"
}

test_uninstall_of_another_folder_leaves_the_default_install_alone() {
    container_only
    rm -rf /var/lib/own-your-glass
    mkdir -p /var/lib/own-your-glass
    printf 'contentminer.service\n' >/var/lib/own-your-glass/services.stopped
    printf 'iot-client\n' >/var/lib/own-your-glass/services.kill
    _install
    printf '#!/bin/sh\nexit 0\n' >"$T_TMP/dst/oyg"
    OYG_DST=$T_TMP/dst INIT_HOOK=$T_TMP/initd/oyg OYG_OTHER_APP=$T_TMP/no-app \
        sh "$OYG_SRC/uninstall.sh" >"$T_TMP/uninstall.out" 2>&1
    left=$(ls /var/lib/own-your-glass | tr '\n' ' ')
    rm -rf /var/lib/own-your-glass
    assert_eq "$left" "services.kill services.stopped " "default install"
    [ -e "$T_TMP/dst" ] && fail "uninstall left its own folder: $(cat "$T_TMP/uninstall.out")"
    return 0
}

test_capture_watcher_leaves_a_symlink_alone() {
    container_only
    _install
    tv_capture_symlink
    _watch_capture_once
    rm -f /tmp/capture.rgb
    assert_eq "$(file_mode "$T_TMP/target")" "644"
    tv_capture_file
    _watch_capture_once
    assert_eq "$(file_mode /tmp/capture.rgb)" "0"
    rm -f /tmp/capture.rgb
}

# A module an earlier version installed would still run: oyg loads every file
# in modules/.
test_install_removes_files_this_version_no_longer_ships() {
    mkdir -p "$T_TMP/dst/modules" "$T_TMP/dst/scripts" "$T_TMP/dst/lib" "$T_TMP/dst/etc" "$T_TMP/dst/backup"
    for f in modules/old.sh scripts/notify.sh scripts/build-app.sh lib/old.sh etc/domains.txt install.sh backup/eula.orig; do
        printf 'old\n' >"$T_TMP/dst/$f"
    done
    _install
    for f in modules/old.sh scripts/notify.sh scripts/build-app.sh lib/old.sh etc/domains.txt install.sh; do
        [ ! -e "$T_TMP/dst/$f" ] || fail "$f is still there"
    done
    [ -f "$T_TMP/dst/backup/eula.orig" ] || fail "a backup was removed"
    [ -f "$T_TMP/dst/modules/policy.sh" ] || fail "a shipped module was removed"
    [ -f "$T_TMP/dst/scripts/dns.sh" ] || fail "a shipped script was removed"
}
