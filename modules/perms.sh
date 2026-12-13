OYG_MOD_PERMS=1

# World-writable code that root runs: webOSbrew's hbchannel service (F16)
# and Google Home's runtime (F17). Opt-in with OYG_AGGRESSIVE=1: it can
# break webOSbrew updates and Google Home on the TV.

PERMS_TARGETS='
/media/developer/apps/usr/palm/services/org.webosbrew.hbchannel.service:0755
/media/developer/apps/usr/palm/services/org.webosbrew.hbchannel.service/service.js:0644
/media/developer/apps/usr/palm/services/org.webosbrew.hbchannel.service/startup.sh:0755
'

PERMS_DIRS='
/media/system/apps/usr/palm/services/com.webos.ghp.runtime/lib:0755
/media/system/apps/usr/palm/services/com.webos.ghp.runtime/conf:0755
'

PERMS_LIB=/media/system/apps/usr/palm/services/com.webos.ghp.runtime/lib

# _mod_perms_set <path> <mode> — chmod; the mode it had before is left in
# _p_was.
_mod_perms_set() {
    _p_was=$(oyg_mode "$1" unknown)
    # The boot hook re-runs harden: only the first run sees LG's mode.
    [ -n "$(state_get "perms.${1}.prev")" ] || state_put "perms.${1}.prev" "$_p_was"
    run chmod "$2" "$1"
}

# Prints 1 when <path> has no group or other write bit, 0 when it has one,
# N/A when it is absent or its mode cannot be read.
_mod_perms_not_writable() {
    _p_mode=$(oyg_mode "$1")
    case $_p_mode in
        '' | *[!0-7]*) printf 'N/A\n'; return 0 ;;
    esac
    # The leading 0 makes $(( )) read the mode as octal: 8# is not POSIX,
    # and older BusyBox rejects it.
    if [ $((0$_p_mode & 022)) -eq 0 ]; then
        printf '1\n'
    else
        printf '0\n'
    fi
}

# _mod_perms_report <label> <path>
_mod_perms_report() {
    case $(_mod_perms_not_writable "$2") in
        1) print_status OK "perms: $1$2 not group/other-writable" ;;
        0) print_status FAIL "perms: $1$2 mode $(oyg_mode "$2") is group/other-writable" ;;
        *) print_status N/A "perms: $1$2 not present" ;;
    esac
}

mod_perms_harden() {
    require_root
    if [ "${OYG_AGGRESSIVE:-0}" != "1" ]; then
        warn "perms: requires OYG_AGGRESSIVE=1 (changing vendor + webOSbrew code paths)"
        warn "perms: refusing to chmod without explicit opt-in"
        return 0
    fi
    ensure_dirs
    state_put perms.applied 1

    for entry in $PERMS_TARGETS; do
        path=${entry%:*}
        mode=${entry##*:}
        if [ ! -e "$path" ]; then
            warn "perms: $path does not exist — skipping"
        elif _mod_perms_set "$path" "$mode"; then
            ok "perms: $path -> $mode (was $_p_was)"
        else
            err "perms: chmod $mode $path failed (read-only fs?)"
        fi
    done

    for entry in $PERMS_DIRS; do
        path=${entry%:*}
        mode=${entry##*:}
        if [ ! -d "$path" ]; then
            warn "perms: $path not a dir — skipping"
        elif _mod_perms_set "$path" "$mode"; then
            ok "perms: dir $path -> $mode (was $_p_was)"
        else
            err "perms: chmod $mode $path failed"
        fi
    done

    [ -d "$PERMS_LIB" ] || return 0
    for f in "$PERMS_LIB"/*; do
        [ -e "$f" ] || continue
        if _mod_perms_set "$f" 0644; then
            ok "perms: $f -> 0644 (was $_p_was)"
        else
            warn "perms: chmod 0644 $f failed"
        fi
    done
}

# No OYG_AGGRESSIVE check: restore only puts back the modes harden recorded.
mod_perms_restore() {
    require_root
    [ -r "$OYG_STATE" ] || return 0
    prc=0
    for key in $(awk -F= '$1 ~ /^perms\./ && $1 ~ /\.prev$/ { print $1 }' "$OYG_STATE"); do
        path=${key#perms.}
        path=${path%.prev}
        prev=$(state_get "$key")
        case $prev in
            '' | unknown) state_drop "$key"; continue ;;
        esac
        if [ -e "$path" ]; then
            if ! oyg_chmod_back "$path" "$prev"; then
                warn "perms: could not chmod $prev $path (kept in state)"
                prc=1
                continue
            fi
            ok "perms: $path restored to $prev"
        fi
        state_drop "$key"
    done
    state_drop perms.applied
    return $prc
}

# The modes on disk decide, not perms.applied.
mod_perms_status() {
    for entry in $PERMS_TARGETS; do
        _mod_perms_report "" "${entry%:*}"
    done
    for entry in $PERMS_DIRS; do
        _mod_perms_report "dir " "${entry%:*}"
    done
    [ -d "$PERMS_LIB" ] || return 0
    for f in "$PERMS_LIB"/*; do
        [ -e "$f" ] || continue
        _mod_perms_report "" "$f"
    done
}
