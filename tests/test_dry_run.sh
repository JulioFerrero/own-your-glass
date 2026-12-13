# shellcheck source=tests/tv.sh
. "$T_DIR/tv.sh"

test_harden_dry_run_changes_nothing() {
    use_tv
    assert_oyg_changes_nothing harden --dry-run
}

test_harden_dry_run_changes_nothing_without_chattr() {
    use_tv
    stub chattr 'exit 1'   # no +i on this filesystem: capture falls back to chmod
    assert_oyg_changes_nothing harden --dry-run
}

test_restore_dry_run_changes_nothing() {
    use_tv
    assert_oyg_changes_nothing restore --dry-run
}
