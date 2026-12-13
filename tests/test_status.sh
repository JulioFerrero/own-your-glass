# shellcheck source=tests/tv.sh
. "$T_DIR/tv.sh"

test_status_on_a_fresh_tv_changes_nothing() {
    use_tv fresh
    assert_oyg_changes_nothing status
}

test_status_on_a_hardened_tv_changes_nothing() {
    use_tv
    assert_oyg_changes_nothing status
}

test_status_without_an_app_list_dir_changes_nothing() {
    use_tv
    rm -rf /var/preferences/com.webos.applicationManager/blockedSystemAppList
    assert_oyg_changes_nothing status
}

test_verify_without_an_app_list_dir_changes_nothing() {
    use_tv
    rm -rf /var/preferences/com.webos.applicationManager/blockedSystemAppList
    assert_oyg_changes_nothing verify
}

test_status_dry_run_changes_nothing() {
    use_tv fresh
    assert_oyg_changes_nothing status --dry-run
}

test_verify_changes_nothing() {
    use_tv fresh
    assert_oyg_changes_nothing verify
}

test_status_dry_run_flag_reaches_the_modules() {
    use_tv fresh
    device_stubs
    # shellcheck disable=SC2016 # $OYG_DRY_RUN belongs to the stub
    stub luna-send 'echo "dry=$OYG_DRY_RUN" >>"$T_CALLS"; echo "{\"returnValue\":true}"'
    sh "$OYG_SRC/oyg" status --dry-run >/dev/null 2>&1
    assert_not_contains "$(calls)" "dry=0"
    assert_contains "$(calls)" "dry=1"
}

# status-fast.sh reads the toolkit installed at its fixed root: this runs a
# copy rooted in a test folder that links the source lib and modules.
_status_fast() {
    mkdir -p "$T_TMP/tk/scripts"
    ln -s "$OYG_SRC/lib" "$T_TMP/tk/lib"
    ln -s "$OYG_SRC/modules" "$T_TMP/tk/modules"
    sed "s|^OYG_ROOT=.*|OYG_ROOT=$T_TMP/tk|" "$OYG_SRC/scripts/status-fast.sh" >"$T_TMP/tk/scripts/status-fast.sh"
    sh "$T_TMP/tk/scripts/status-fast.sh" 2>/dev/null
}

test_fast_status_finds_debloat_services_by_their_process_names() {
    fake_proc 4242 /usr/sbin/com.webos.service.mycar
    fake_proc 4343 /usr/sbin/avahi-adaptor
    out=$(_status_fast | grep '^DEBLOAT|')
    assert_contains "$out" "DEBLOAT|WARN|still running:"
    assert_contains "$out" " com.webos.service.mycar"
    assert_contains "$out" " avahi-adaptor"
}

test_fast_status_still_checks_the_debloated_binaries() {
    fake_proc 4242 /usr/sbin/uploadd
    assert_contains "$(_status_fast | grep '^DEBLOAT|')" "DEBLOAT|WARN|still running: uploadd"
}

test_fast_status_warns_while_the_lg_store_is_open() {
    mkdir -p "$T_TMP/tk"
    echo "$(($(date +%s) + 600)) nextlgsdp.com" >"$T_TMP/tk/dns-open"
    assert_contains "$(_status_fast | grep '^DNS|')" "DNS|WARN|LG store open for 10 more min"
}

test_fast_status_says_nothing_of_a_shut_lg_store() {
    mkdir -p "$T_TMP/tk"
    echo "$(($(date +%s) - 5)) nextlgsdp.com" >"$T_TMP/tk/dns-open"
    assert_not_contains "$(_status_fast)" "LG store"
}
