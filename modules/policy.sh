OYG_MOD_POLICY=1

# Re-applied every boot: LG re-accepts consents when a related component updates.
# Findings: docs/FINDINGS.md F38, F38a, F38b, F43, F43a, F49.

POLICY_FLAG=${POLICY_FLAG:-/var/luna/preferences/webosbrew_block_updates}
# Without this file webOSbrew's startup.sh runs `telnetd -l /bin/sh`: root, no password.
POLICY_TELNET_FLAG=${POLICY_TELNET_FLAG:-/var/luna/preferences/webosbrew_telnet_disabled}

# Entries read "id":"S_xxx","accepted":true. The per-id patterns need "id" right
# before "accepted", which depends on the firmware.
POLICY_EULA=${POLICY_EULA:-/var/luna/preferences/eula}
POLICY_EULA_BACKUP=${POLICY_EULA_BACKUP:-"$OYG_BACKUP/eula.orig"}

# The consents the SDX/ACR pipeline reads: statusList[] entries with
# "managementTypeCode":"S_xxx" and "status": "A|D|W". "D" is what the Settings UI
# writes, its meaning unverified (F43a); LG's resetEula would restart the TV into
# the agreements wall.
POLICY_SDX_STORE_CMN=${POLICY_SDX_STORE_CMN:-/mnt/lg/cmn_data/sdp/eula-service/eula.json}
POLICY_SDX_STORE_CACHE=${POLICY_SDX_STORE_CACHE:-/mnt/lg/cache/sdp/eula-service/eula.json}
POLICY_SDX_STORE_USER=${POLICY_SDX_STORE_USER:-/mnt/lg/user/sdp/eula-service/eula.json}

# The schedule of the "re-allow marketing" toast: moved aside, it never fires.
POLICY_NAG_PATH=${POLICY_NAG_PATH:-/mnt/lg/cmn_data/sdp/eula-service/marketingAllowedDate.json}
POLICY_NAG_BACKUP=${POLICY_NAG_BACKUP:-"$OYG_BACKUP/marketingAllowedDate.json.orig"}
POLICY_NAG_NEUTRALISED_SUFFIX=${POLICY_NAG_NEUTRALISED_SUFFIX:-.neutralised}
POLICY_NAG_ASIDE=$POLICY_NAG_PATH$POLICY_NAG_NEUTRALISED_SUFFIX

# HbbTV apps start on their own with live TV and carry most third-party trackers
# (F49). allowMobileDeviceAccess is SSAP on port 3001, full remote control after one
# pairing prompt; the switch alone changes nothing on the wire, so xinetd's entry is
# limited to localhost too, as LG already does for port 3000.
POLICY_SETTINGS='
option:hbbTV=off
option:hbbTvDnt=on
option:hbbTvDeviceId=off
network:allowMobileDeviceAccess=false
'
POLICY_SETTINGS_BACKUP="$OYG_BACKUP/policy-settings.orig"
POLICY_SSAP_XINETD=/etc/xinetd.d/ssg_https
POLICY_SSAP_LOCAL="$OYG_ROOT/ssg_https"

# LG's ad cookie (es.ad.lgsmartad.com), set to expire in 2094.
POLICY_AD_COOKIE=${POLICY_AD_COOKIE:-/mnt/lg/cmn_data/admanager/cookie/ad_cookie}

_policy_keep() {
    case " $(oyg_option OYG_POLICY_KEEP policy.keep) " in *" $1 "*) return 0 ;; esac
    return 1
}

# _policy_split <category>:<key>=<value> — sets _s_cat, _s_key and _s_val.
_policy_split() {
    _s_cat=${1%%:*}
    _s_val=${1#*:}
    _s_key=${_s_val%%=*}
    _s_val=${_s_val#*=}
}

# _policy_backup <file> <backup> <log prefix>
_policy_backup() {
    if [ -e "$2" ]; then
        ok "${3}backup already present at $2 (preserved)"
        return 0
    fi
    oyg_backup_once "$1" "$2" || return 1
    oyg_dry || ok "${3}backed up $1 to $2"
}

# _policy_rewrite <file> <backup> <check> <sed args>...
# <check> <rewritten> <file> must pass before the rewrite replaces <file>;
# returns 2 when it does not, and <file> is left as it was.
_policy_rewrite() {
    _r_f=$1
    _r_bak=$2
    _r_check=$3
    shift 3
    _r_tmp=$(mktemp 2>/dev/null) || return 1
    if ! sed "$@" "$_r_f" >"$_r_tmp" 2>/dev/null; then
        rm -f "$_r_tmp" 2>/dev/null
        return 1
    fi
    if ! "$_r_check" "$_r_tmp" "$_r_f"; then
        rm -f "$_r_tmp" 2>/dev/null
        return 2
    fi
    oyg_replace "$_r_f" "$_r_tmp" "$_r_bak" 2>/dev/null
}

# The consent ids to decline, empty for all. They go into sed patterns:
# letters, digits, . _ - only.
_policy_tos_ids() {
    _t_ids=$(oyg_option OYG_TOS_IDS policy.eula.allow)
    _t_out=
    _t_bad=
    set -f
    for _t_id in $_t_ids; do
        case $_t_id in
            *[!A-Za-z0-9_.-]*) warn "policy: ignoring consent id '$_t_id' (letters, digits, . _ - only)"; _t_bad=1 ;;
            *) _t_out="${_t_out:+$_t_out }$_t_id" ;;
        esac
    done
    set +f
    printf '%s' "$_t_out"
    # With every id rejected the list is empty, and empty declines them all.
    [ -n "$_t_out" ] || [ -z "$_t_bad" ]
}

# Ids go into sed and grep patterns, where a "." would match any character.
_policy_id_re() {
    printf '%s' "$1" | sed 's/\./\\./g'
}

# 0644, like the flags Homebrew Channel writes.
_policy_touch() {
    [ -e "$1" ] && { run touch "$1" 2>/dev/null; return; }
    run touch "$1" 2>/dev/null && chmod 0644 "$1" 2>/dev/null
}

_policy_flag_harden() {
    [ -d "${1%/*}" ] || run mkdir -p "${1%/*}" 2>/dev/null \
        || warn "policy: cannot create ${1%/*} — webOSbrew $3 flag skipped"
    if oyg_dry; then
        printf 'DRY-RUN: touch %s\n' "$1"
        ok "policy: webOSbrew $3 flag would be present at $1"
        state_put "policy.$2" "$1"
        return 0
    fi
    # Versions before 0.8.12 recorded nothing: a flag found after one is "unknown".
    if [ -z "$(state_get "policy.$2.prev")" ]; then
        if [ ! -e "$1" ]; then
            state_put "policy.$2.prev" absent
        elif [ -n "$(state_get "policy.$2")" ]; then
            state_put "policy.$2.prev" unknown
        else
            state_put "policy.$2.prev" present
        fi
    fi
    if _policy_touch "$1"; then
        ok "policy: webOSbrew $3 flag present at $1"
    else
        warn "policy: touch $1 failed"
    fi
    state_put "policy.$2" "$1"
}

# Removed only if it was not there before own-your-glass.
_policy_flag_restore() {
    _f_prev=$(state_get "policy.$2.prev")
    if [ ! -e "$1" ]; then
        ok "policy: webOSbrew $3 flag already absent"
    elif [ "$_f_prev" = absent ]; then
        if ! run rm -f "$1" 2>/dev/null; then
            warn "policy: could not remove $1 — manual cleanup required"
            return 1
        fi
        ok "policy: removed webOSbrew $3 flag at $1 (it was not there before own-your-glass)"
    elif [ "$_f_prev" = present ]; then
        ok "policy: kept webOSbrew $3 flag at $1 — it was there before own-your-glass"
    elif [ -n "$_f_prev$(state_get "policy.$2")" ]; then
        warn "policy: kept webOSbrew $3 flag at $1 — set by a version that did not record whether you had it before; Homebrew Channel's settings turn it off"
    fi
    state_drop "policy.$2.prev"
    return 0
}

_policy_flag_status() {
    if [ -e "$1" ]; then
        print_status OK "policy: webOSbrew $2 flag present at $1"
    else
        print_status FAIL "policy: webOSbrew $2 flag MISSING at $1${3:-}"
    fi
}

_policy_eula_count() {
    grep -o "$1" "$POLICY_EULA" 2>/dev/null | wc -l | tr -d ' '
}

# Comma-separated. An entry ends at the next "{": a minified file holds several
# entries per line.
_policy_eula_accepted_ids() {
    awk '{
        l = $0
        n = index(l, "\"id\":\"")
        while (n > 0) {
            l = substr(l, n + 6)
            q = index(l, "\"")
            if (q == 0) break
            e = index(l, "{")
            entry = (e > 0) ? substr(l, 1, e - 1) : l
            if (index(entry, "\"accepted\":true") > 0) {
                printf "%s%s", sep, substr(l, 1, q - 1)
                sep = ","
            }
            l = substr(l, q + 1)
            n = index(l, "\"id\":\"")
        }
    }' "$POLICY_EULA" 2>/dev/null
}

# No JSON parser on the TV: a file that still opens with { and closes with } is
# taken as intact.
_policy_braced() {
    awk 'NR == 1 { l = $0; sub(/^[[:space:]]+/, "", l); f = substr(l, 1, 1) }
        END {
            l = $0
            sub(/[[:space:]]+$/, "", l)
            if (f != "{" || substr(l, length(l), 1) != "}") exit 1
        }' "$1" 2>/dev/null
}

# _policy_eula_harden <ids>
_policy_eula_harden() {
    state_put "policy.eula.path" "$POLICY_EULA"
    if [ ! -e "$POLICY_EULA" ]; then
        warn "policy: $POLICY_EULA does not exist — Job B skipped (Job C/D still run)"
        return 0
    fi
    if ! _policy_backup "$POLICY_EULA" "$POLICY_EULA_BACKUP" "policy: "; then
        err "policy: could not back up $POLICY_EULA — refusing to rewrite"
        return 1
    fi
    state_put "policy.eula.backup" "$POLICY_EULA_BACKUP"
    _e_before=$(_policy_eula_count '"accepted":true')
    state_put "policy.eula.last.before" "$_e_before"

    if [ -n "$1" ]; then
        ok "policy: allow-list active — declining only: $1"
        _e_sed=
        for _e_id in $1; do
            _e_re=$(_policy_id_re "$_e_id")
            _e_sed="$_e_sed -e s/\"id\":\"$_e_re\",\"accepted\":true/\"id\":\"$_e_id\",\"accepted\":false/g"
        done
    else
        _e_sed=' -e s/"accepted":true/"accepted":false/g'
    fi

    if oyg_dry; then
        printf 'DRY-RUN: sed%s %s\n' "$_e_sed" "$POLICY_EULA"
        if [ -n "$1" ]; then
            _e_n=0
            for _e_id in $1; do
                _e_c=$(_policy_eula_count "\"id\":\"$(_policy_id_re "$_e_id")\",\"accepted\":true")
                _e_n=$((_e_n + _e_c))
            done
            ok "policy: would decline $_e_n accepted entr(y/ies) among $1 (accepted in all: $_e_before)"
        else
            ok "policy: would decline $_e_before accepted entr(y/ies) (all)"
        fi
        state_put "policy.eula.flipped" "$_e_before"
        return 0
    fi

    # shellcheck disable=SC2086 # one word per sed argument
    _policy_rewrite "$POLICY_EULA" "$POLICY_EULA_BACKUP" _policy_braced $_e_sed
    case $? in
        0) ;;
        2)
            warn "policy: the rewrite of $POLICY_EULA lost its outer { } — file left unchanged"
            return 1 ;;
        *)
            err "policy: sed rewrite failed"
            return 1 ;;
    esac
    _e_after=$(_policy_eula_count '"accepted":true')
    _e_flipped=$((_e_before - _e_after))
    [ "$_e_flipped" -ge 0 ] || _e_flipped=0
    state_put "policy.eula.flipped" "$_e_flipped"
    ok "policy: rewrote $POLICY_EULA — flipped $_e_flipped entr(y/ies) (before=$_e_before after=$_e_after)"
}

_policy_eula_restore() {
    if [ ! -e "$POLICY_EULA_BACKUP" ]; then
        warn "policy: no backup at $POLICY_EULA_BACKUP — cannot restore EULA"
        return 1
    fi
    if [ ! -e "$POLICY_EULA" ]; then
        warn "policy: $POLICY_EULA missing; nothing to restore"
        return 0
    fi
    oyg_put_back "$POLICY_EULA" "$POLICY_EULA_BACKUP" "policy: "
}

_policy_eula_status() {
    if [ ! -e "$POLICY_EULA" ]; then
        print_status N/A "policy: $POLICY_EULA does not exist on this device (Job B skipped)"
        return
    fi
    _e_cur=$(_policy_eula_count '"accepted":true')
    if [ "$(state_get "policy.applied")" != "1" ]; then
        if [ "$_e_cur" = "0" ]; then
            print_status N/A "policy: $POLICY_EULA has zero accepted entries (not yet hardened)"
        else
            print_status FAIL "policy: $POLICY_EULA has $_e_cur accepted entr(y/ies): $(_policy_eula_accepted_ids) — not yet hardened"
        fi
        return
    fi
    _e_ids=$(state_get "policy.eula.allow")
    _e_last="last flipped=$(state_get "policy.eula.flipped") before=$(state_get "policy.eula.last.before")"
    if [ -z "$_e_ids" ]; then
        if [ "$_e_cur" = "0" ]; then
            print_status OK "policy/eula: zero accepted entries ($_e_last)"
        else
            print_status FAIL "policy/eula: $_e_cur accepted entr(y/ies): $(_policy_eula_accepted_ids)"
        fi
        return
    fi
    _e_bad=
    for _e_id in $_e_ids; do
        grep -q "\"id\":\"$(_policy_id_re "$_e_id")\",\"accepted\":true" "$POLICY_EULA" 2>/dev/null \
            && _e_bad="${_e_bad:+$_e_bad }$_e_id"
    done
    if [ -z "$_e_bad" ]; then
        print_status OK "policy/eula: allow-list $_e_ids all declined ($_e_last current=$_e_cur)"
    else
        print_status FAIL "policy/eula: allow-list entries still accepted: $_e_bad (current=$_e_cur)"
    fi
}

_policy_sdx_name() {
    case $1 in
        /mnt/lg/cmn_data/*) printf 'cmn\n' ;;
        /mnt/lg/cache/*) printf 'cache\n' ;;
        /mnt/lg/user/*) printf 'user\n' ;;
        *) printf 'unknown\n' ;;
    esac
}

_policy_sdx_status_dump() {
    [ -r "$1" ] || return 0
    oyg_jlist statusList managementTypeCode status <"$1"
}

_policy_sdx_count_a() {
    [ -r "$1" ] || { printf '0\n'; return 0; }
    oyg_jflat <"$1" | awk -F'\t' '$1 ~ /^statusList\[[0-9]+\]\.status$/ && $2 == "A" { n++ } END { print n + 0 }'
}

# _policy_sdx_count_a_for <file> <ids> — all "A" entries when <ids> is empty.
_policy_sdx_count_a_for() {
    [ -n "$2" ] || { _policy_sdx_count_a "$1"; return 0; }
    [ -r "$1" ] || { printf '0\n'; return 0; }
    _policy_sdx_status_dump "$1" | awk -v ids="$2" '
        BEGIN { n = split(ids, a, " "); for (i = 1; i <= n; i++) w[a[i]] = 1 }
        $2 == "A" && ($1 in w) { c++ }
        END { print c + 0 }'
}

# A rewrite must keep every entry: one lost or gained means sed matched
# something it should not have.
_policy_sdx_same_entries() {
    _s_n=$(_policy_sdx_count_entries "$1")
    [ "$_s_n" != 0 ] && [ "$_s_n" = "$(_policy_sdx_count_entries "$2")" ]
}

_policy_sdx_count_entries() {
    oyg_jflat <"$1" 2>/dev/null | awk -F'\t' '
        match($1, /^statusList\[[0-9]+\]/) { s[substr($1, 1, RLENGTH)] = 1 }
        END { n = 0; for (k in s) n++; print n }'
}

# _policy_sdx_decline_all <file> [<backup>] [<ids>] — "A" to "D", only for <ids>
# when given. LG uses "status" only inside statusList: a file with it anywhere
# else is refused. An entry has no nested braces, so [^}]* stays inside one entry
# whichever key comes first.
_policy_sdx_decline_all() {
    [ -r "$1" ] || return 1
    if ! oyg_jflat <"$1" | awk -F'\t' '
        ($1 == "status" || $1 ~ /\.status$/) && $1 !~ /^statusList\[[0-9]+\]\.status$/ { bad = 1 }
        END { exit bad }'; then
        warn "policy: $1 has a \"status\" key outside statusList — not rewritten"
        return 1
    fi
    _d_f=$1
    _d_bak=${2:-}
    _d_ids=${3:-}
    if [ -z "$_d_ids" ]; then
        set -- -e 's/"status"[[:space:]]*:[[:space:]]*"A"/"status": "D"/g'
    else
        _d_st='"status"[[:space:]]*:[[:space:]]*'
        set --
        set -f
        for _d_id in $_d_ids; do
            _d_id=$(_policy_id_re "$_d_id")
            _d_code="\"managementTypeCode\"[[:space:]]*:[[:space:]]*\"$_d_id\""
            set -- "$@" -e "s/\\($_d_code[^}]*$_d_st\\)\"A\"/\\1\"D\"/g" \
                -e "s/\\($_d_st\\)\"A\"\\([^}]*$_d_code\\)/\\1\"D\"\\2/g"
        done
        set +f
    fi
    _policy_rewrite "$_d_f" "$_d_bak" _policy_sdx_same_entries "$@"
}

# _policy_sdx_harden <store> <ids> — 1 when the store is not fully declined.
_policy_sdx_harden() {
    _c_bn=$(_policy_sdx_name "$1")
    _c_bak="$OYG_BACKUP/eula-$_c_bn.orig"
    _c_key="policy.sdx.$_c_bn"
    _c_log="policy: sdx store $_c_bn — "
    _c_only=${2:+ among $2}
    state_put "$_c_key.path" "$1"
    state_put "$_c_key.backup" "$_c_bak"
    if [ ! -e "$1" ]; then
        ok "policy: sdx store $_c_bn absent ($1) — N/A"
        state_put "$_c_key.last.before" "0"
        state_put "$_c_key.last.after" "0"
        state_put "$_c_key.applied" "n/a"
        return 0
    fi
    if ! _policy_backup "$1" "$_c_bak" "$_c_log"; then
        warn "${_c_log}could not back up to $_c_bak — refusing to rewrite"
        return 1
    fi
    _c_before=$(_policy_sdx_count_a_for "$1" "$2")
    state_put "$_c_key.last.before" "$_c_before"
    if [ "$_c_before" = "0" ]; then
        ok "${_c_log}already fully declined$_c_only (before=0)"
        state_put "$_c_key.last.after" "0"
        state_put "$_c_key.applied" "1"
        return 0
    fi
    if oyg_dry; then
        printf 'DRY-RUN: rewrite %s (A→D for %s entries)\n' "$1" "$_c_before"
        ok "${_c_log}would flip $_c_before entr(y/ies)$_c_only (A→D)"
        state_put "$_c_key.last.after" "0"
        state_put "$_c_key.applied" "1"
        return 0
    fi
    _policy_sdx_decline_all "$1" "$_c_bak" "$2"
    case $? in
        0) ;;
        2)
            warn "${_c_log}the rewrite changed the number of entries — store left unchanged"
            state_put "$_c_key.last.after" "$_c_before"
            return 1 ;;
        *)
            warn "${_c_log}rewrite failed (unexpected shape, or not writable)"
            state_put "$_c_key.last.after" "$_c_before"
            return 1 ;;
    esac
    _c_after=$(_policy_sdx_count_a_for "$1" "$2")
    state_put "$_c_key.last.after" "$_c_after"
    state_put "$_c_key.applied" "1"
    if [ "$_c_after" != "0" ]; then
        warn "${_c_log}still has $_c_after Accepted entries after rewrite (eula-service may have raced us)"
        return 1
    fi
    ok "${_c_log}flipped $_c_before entr(y/ies)$_c_only (A→D, after=$_c_after)"
}

_policy_sdx_restore() {
    _c_bn=$(_policy_sdx_name "$1")
    _c_bak="$OYG_BACKUP/eula-$_c_bn.orig"
    _c_rc=0
    if [ -e "$_c_bak" ]; then
        oyg_put_back "$1" "$_c_bak" "policy: sdx store $_c_bn — " || _c_rc=1
    fi
    for _c_k in path backup last.before last.after applied; do
        state_drop "policy.sdx.$_c_bn.$_c_k"
    done
    return $_c_rc
}

# An accepted consent fails unless an OYG_TOS_IDS list chose to keep it (#16).
_policy_sdx_status() {
    _c_bn=$(_policy_sdx_name "$1")
    if [ ! -e "$1" ]; then
        print_status N/A "policy/sdx.$_c_bn: $1 does not exist on this device"
        return
    fi
    _c_dump=$(_policy_sdx_status_dump "$1" 2>/dev/null)
    if [ -z "$_c_dump" ]; then
        print_status FAIL "policy/sdx.$_c_bn: $1 exists but is not parseable as JSON"
        return
    fi
    _c_ids=$(state_get "policy.eula.allow")
    _c_sum=
    _c_bad=
    _c_kept=
    while read -r _c_code _c_st; do
        _c_sum="$_c_sum $_c_code=$_c_st"
        [ "$_c_st" = "A" ] || continue
        case " $_c_ids " in
            "  " | *" $_c_code "*) _c_bad="$_c_bad $_c_code" ;;
            *) _c_kept="$_c_kept $_c_code" ;;
        esac
    done <<EOF
$_c_dump
EOF
    _c_sum=$(trim "$_c_sum")
    if [ -n "$_c_bad" ]; then
        print_status FAIL "policy/sdx.$_c_bn: still Accepted: $(trim "$_c_bad") ($_c_sum)"
    elif [ -n "$_c_kept" ]; then
        print_status OK "policy/sdx.$_c_bn: $_c_sum (kept accepted, not in OYG_TOS_IDS: $(trim "$_c_kept"))"
    else
        print_status OK "policy/sdx.$_c_bn: $_c_sum"
    fi
}

_policy_nag_harden() {
    state_put "policy.nag.path" "$POLICY_NAG_PATH"
    state_put "policy.nag.backup" "$POLICY_NAG_BACKUP"
    if [ ! -e "$POLICY_NAG_PATH" ] && [ ! -e "$POLICY_NAG_ASIDE" ]; then
        ok "policy: nag schedule absent at $POLICY_NAG_PATH — N/A"
        state_put "policy.nag.neutralised" "n/a"
        return 0
    fi
    if [ ! -e "$POLICY_NAG_PATH" ]; then
        ok "policy: nag schedule already neutralised (live absent, $POLICY_NAG_ASIDE present)"
        state_put "policy.nag.neutralised" "1"
        [ ! -e "$POLICY_NAG_BACKUP" ] || return 0
        if ! oyg_backup_once "$POLICY_NAG_ASIDE" "$POLICY_NAG_BACKUP"; then
            warn "policy: nag schedule — could not capture $POLICY_NAG_ASIDE to backup"
        elif ! oyg_dry; then
            warn "policy: nag schedule backup was missing — captured from $POLICY_NAG_ASIDE"
        fi
        return 0
    fi
    _policy_backup "$POLICY_NAG_PATH" "$POLICY_NAG_BACKUP" "policy: nag schedule — " \
        || warn "policy: nag schedule — could not back up $POLICY_NAG_PATH — refusing to move"
    if oyg_dry; then
        printf 'DRY-RUN: mv %s %s\n' "$POLICY_NAG_PATH" "$POLICY_NAG_ASIDE"
        ok "policy: nag schedule — would move $POLICY_NAG_PATH → $POLICY_NAG_ASIDE"
        state_put "policy.nag.neutralised" "1"
    elif [ ! -e "$POLICY_NAG_BACKUP" ]; then
        warn "policy: nag schedule — no backup, so $POLICY_NAG_PATH is not moved"
    elif run mv "$POLICY_NAG_PATH" "$POLICY_NAG_ASIDE" 2>/dev/null; then
        ok "policy: nag schedule — neutralised (moved aside to $POLICY_NAG_ASIDE)"
        state_put "policy.nag.neutralised" "1"
    else
        warn "policy: nag schedule — could not move $POLICY_NAG_PATH — manual cleanup required"
    fi
}

_policy_nag_restore() {
    if [ -e "$POLICY_NAG_PATH" ]; then
        # LG wrote a new schedule since: the one moved aside is stale.
        [ ! -e "$POLICY_NAG_ASIDE" ] || run rm -f "$POLICY_NAG_ASIDE" 2>/dev/null
        ok "policy: nag schedule — already present at $POLICY_NAG_PATH"
        return 0
    fi
    if [ ! -e "$POLICY_NAG_ASIDE" ]; then
        ok "policy: nag schedule — nothing to restore (neither live nor neutralised present)"
        return 0
    fi
    if oyg_dry; then
        printf 'DRY-RUN: mv %s %s\n' "$POLICY_NAG_ASIDE" "$POLICY_NAG_PATH"
        return 0
    fi
    if ! run mv "$POLICY_NAG_ASIDE" "$POLICY_NAG_PATH" 2>/dev/null; then
        warn "policy: nag schedule — mv $POLICY_NAG_ASIDE $POLICY_NAG_PATH failed"
        return 1
    fi
    ok "policy: nag schedule — restored $POLICY_NAG_PATH from $POLICY_NAG_ASIDE"
    oyg_retire_backup "$POLICY_NAG_BACKUP"
    return 0
}

_policy_nag_status() {
    if [ -e "$POLICY_NAG_PATH" ]; then
        print_status FAIL "policy/nag: live $POLICY_NAG_PATH is present (schedule can fire — will be moved aside on next boot)"
    elif [ -e "$POLICY_NAG_ASIDE" ]; then
        print_status OK "policy/nag: neutralised ($POLICY_NAG_PATH → $POLICY_NAG_ASIDE)"
    elif [ -e "$POLICY_NAG_BACKUP" ]; then
        print_status N/A "policy/nag: backup exists but neither live nor neutralised path does (eula-service may have rewritten — will be re-neutralised on next boot)"
    else
        print_status N/A "policy/nag: $POLICY_NAG_PATH does not exist on this device"
    fi
}

_policy_settings_harden() {
    have luna-send || { warn "policy: luna-send missing — privacy settings skipped"; return 0; }
    for _s_spec in $POLICY_SETTINGS; do
        _policy_split "$_s_spec"
        if _policy_keep "$_s_key"; then
            ok "policy: $_s_cat.$_s_key kept (OYG_POLICY_KEEP)"
            continue
        fi
        _s_cur=$(oyg_setting_get "$_s_cat" "$_s_key")
        if [ -z "$_s_cur" ]; then
            ok "policy: setting $_s_cat.$_s_key not on this firmware — skipped"
            continue
        fi
        if ! oyg_dry && ! grep -q "^$_s_cat:$_s_key=" "$POLICY_SETTINGS_BACKUP" 2>/dev/null; then
            printf '%s:%s=%s\n' "$_s_cat" "$_s_key" "$_s_cur" >>"$POLICY_SETTINGS_BACKUP" 2>/dev/null || {
                warn "policy: cannot record $_s_cat.$_s_key in $POLICY_SETTINGS_BACKUP — left as $_s_cur"
                continue
            }
        fi
        if [ "$_s_cur" = "$_s_val" ]; then
            ok "policy: $_s_cat.$_s_key already $_s_val"
        elif oyg_dry; then
            printf 'DRY-RUN: setSystemSettings %s.%s %s -> %s\n' "$_s_cat" "$_s_key" "$_s_cur" "$_s_val"
        elif oyg_setting_set "$_s_cat" "$_s_key" "$_s_val"; then
            ok "policy: $_s_cat.$_s_key $_s_cur -> $_s_val"
        else
            warn "policy: could not set $_s_cat.$_s_key (still $_s_cur)"
        fi
    done
}

# A line not set back stays in the backup: dropped, the next harden would save
# the hardened value as LG's.
_policy_settings_restore() {
    [ -r "$POLICY_SETTINGS_BACKUP" ] || return 0
    _s_left=$(mktemp 2>/dev/null) || { warn "policy: no temp file — privacy settings not restored"; return 1; }
    while IFS= read -r _s_spec; do
        [ -n "$_s_spec" ] || continue
        _policy_split "$_s_spec"
        if oyg_dry; then
            printf 'DRY-RUN: setSystemSettings %s.%s -> %s\n' "$_s_cat" "$_s_key" "$_s_val"
        elif oyg_setting_set "$_s_cat" "$_s_key" "$_s_val"; then
            ok "policy: $_s_cat.$_s_key restored to $_s_val"
        else
            warn "policy: could not restore $_s_cat.$_s_key (kept in $POLICY_SETTINGS_BACKUP)"
            printf '%s\n' "$_s_spec" >>"$_s_left"
        fi
    done <"$POLICY_SETTINGS_BACKUP"
    if oyg_dry; then
        rm -f "$_s_left"
    elif [ -s "$_s_left" ]; then
        mv -f "$_s_left" "$POLICY_SETTINGS_BACKUP"
        return 1
    else
        rm -f "$_s_left" "$POLICY_SETTINGS_BACKUP"
    fi
    return 0
}

_policy_settings_status() {
    for _s_spec in $POLICY_SETTINGS; do
        _policy_split "$_s_spec"
        _policy_keep "$_s_key" && continue
        _s_cur=$(oyg_setting_get "$_s_cat" "$_s_key")
        if [ -z "$_s_cur" ]; then
            print_status N/A "policy/settings: $_s_cat.$_s_key not on this firmware"
        elif [ "$_s_cur" = "$_s_val" ]; then
            print_status OK "policy/settings: $_s_cat.$_s_key=$_s_cur"
        else
            print_status FAIL "policy/settings: $_s_cat.$_s_key=$_s_cur (want $_s_val)"
        fi
    done
}

_policy_xinetd_reload() {
    _x_pid=$(cat /var/run/xinetd.pid 2>/dev/null)
    [ -n "$_x_pid" ] && kill -HUP "$_x_pid" 2>/dev/null
}

_policy_ssap_harden() {
    _policy_keep allowMobileDeviceAccess && return 0
    [ -f "$POLICY_SSAP_XINETD" ] || { ok "policy: no $POLICY_SSAP_XINETD — SSAP port left alone"; return 0; }
    oyg_mounted "$POLICY_SSAP_XINETD" && { ok "policy: SSAP port 3001 already localhost-only"; return 0; }
    if oyg_dry; then
        printf 'DRY-RUN: only_from 127.0.0.1 in %s, reload xinetd\n' "$POLICY_SSAP_XINETD"
        return 0
    fi
    awk '{ print } /^[[:space:]]*port[[:space:]]*=/ { print "    only_from       = 127.0.0.1" }' \
        "$POLICY_SSAP_XINETD" >"$POLICY_SSAP_LOCAL" && chmod 0644 "$POLICY_SSAP_LOCAL" \
        || { warn "policy: cannot write $POLICY_SSAP_LOCAL"; return 0; }
    if run mount --bind "$POLICY_SSAP_LOCAL" "$POLICY_SSAP_XINETD" && _policy_xinetd_reload; then
        ok "policy: SSAP port 3001 limited to localhost (phones on the LAN are refused)"
    else
        warn "policy: could not limit SSAP port 3001"
    fi
}

_policy_ssap_restore() {
    oyg_mounted "$POLICY_SSAP_XINETD" || return 0
    run umount "$POLICY_SSAP_XINETD" || { warn "policy: could not umount $POLICY_SSAP_XINETD"; return 1; }
    _policy_xinetd_reload
    ok "policy: SSAP port 3001 open to the LAN again"
}

_policy_ssap_status() {
    [ -f "$POLICY_SSAP_XINETD" ] || return 0
    _policy_keep allowMobileDeviceAccess && return 0
    if oyg_mounted "$POLICY_SSAP_XINETD"; then
        print_status OK "policy/ssap: port 3001 localhost-only"
    else
        print_status FAIL "policy/ssap: port 3001 open to the LAN"
    fi
}

_policy_cookie_harden() {
    [ -e "$POLICY_AD_COOKIE" ] || { ok "policy: no LG ad cookie at $POLICY_AD_COOKIE"; return 0; }
    oyg_mounted "$POLICY_AD_COOKIE" && { ok "policy: LG ad cookie already emptied"; return 0; }
    if run mount --bind /dev/null "$POLICY_AD_COOKIE"; then
        ok "policy: LG ad cookie emptied (/dev/null bind-mounted over $POLICY_AD_COOKIE)"
    else
        warn "policy: could not bind-mount over $POLICY_AD_COOKIE"
    fi
}

_policy_cookie_restore() {
    oyg_mounted "$POLICY_AD_COOKIE" || return 0
    run umount "$POLICY_AD_COOKIE" || { warn "policy: could not umount $POLICY_AD_COOKIE"; return 1; }
    ok "policy: LG ad cookie back"
}

_policy_cookie_status() {
    if [ ! -e "$POLICY_AD_COOKIE" ]; then
        print_status N/A "policy/cookie: no LG ad cookie on this device"
    elif oyg_mounted "$POLICY_AD_COOKIE"; then
        print_status OK "policy/cookie: LG ad cookie emptied"
    else
        print_status FAIL "policy/cookie: LG ad cookie in place ($POLICY_AD_COOKIE)"
    fi
}

mod_policy_harden() {
    require_root
    ensure_dirs

    if ! tos_ids=$(_policy_tos_ids); then
        err "policy: no valid consent id in OYG_TOS_IDS — nothing changed"
        # oyg marked policy wanted: with no list saved, the boot hook would
        # decline every consent.
        [ "$(state_get policy.applied)" = "1" ] || state_drop policy.wanted
        return 1
    fi
    state_put "policy.eula.allow" "$tos_ids"
    oyg_option_save OYG_POLICY_KEEP policy.keep

    _policy_flag_harden "$POLICY_FLAG" flagfile update-blocker
    _policy_flag_harden "$POLICY_TELNET_FLAG" telnetflag telnet-disable
    eula_fail=0
    _policy_eula_harden "$tos_ids" || eula_fail=1

    sdx_fail=0
    sdx_names=
    for sdx_store in "$POLICY_SDX_STORE_CMN" "$POLICY_SDX_STORE_CACHE" "$POLICY_SDX_STORE_USER"; do
        _policy_sdx_harden "$sdx_store" "$tos_ids" || sdx_fail=$((sdx_fail + 1))
        sdx_names="${sdx_names:+$sdx_names }$(_policy_sdx_name "$sdx_store")"
    done
    state_put "policy.sdx.stores" "$sdx_names"

    _policy_nag_harden
    _policy_settings_harden
    _policy_ssap_harden
    _policy_cookie_harden

    # Still applied: status names what is left, and the boot hook tries again.
    [ "$eula_fail" -eq 0 ] || err "policy: Job B failed on $POLICY_EULA — see errors above"
    [ "$sdx_fail" -eq 0 ] \
        || err "policy: $sdx_fail SDX store(s) failed to fully decline — see warnings above"
    state_put "policy.applied" "1"
    return $eula_fail
}

mod_policy_restore() {
    require_root
    rc=0
    _policy_settings_restore || rc=1
    _policy_ssap_restore || rc=1
    _policy_cookie_restore || rc=1
    _policy_flag_restore "$POLICY_FLAG" flagfile update-blocker || rc=1
    _policy_flag_restore "$POLICY_TELNET_FLAG" telnetflag telnet-disable || rc=1
    [ -e "$POLICY_TELNET_FLAG" ] \
        || warn "policy: no webOSbrew telnet-disable flag — telnetd (root shell, no password) may listen on the LAN from the next boot"
    _policy_eula_restore || rc=1
    for sdx_store in "$POLICY_SDX_STORE_CMN" "$POLICY_SDX_STORE_CACHE" "$POLICY_SDX_STORE_USER"; do
        _policy_sdx_restore "$sdx_store" || rc=1
    done
    _policy_nag_restore || rc=1
    for _p_key in applied keep flagfile telnetflag eula.path eula.backup eula.flipped eula.allow \
        eula.last.before sdx.stores nag.path nag.backup nag.neutralised; do
        state_drop "policy.$_p_key"
    done
    return $rc
}

mod_policy_status() {
    _policy_flag_status "$POLICY_FLAG" update-blocker
    _policy_flag_status "$POLICY_TELNET_FLAG" telnet-disable " — telnetd may launch on next boot"
    _policy_eula_status
    for sdx_store in "$POLICY_SDX_STORE_CMN" "$POLICY_SDX_STORE_CACHE" "$POLICY_SDX_STORE_USER"; do
        _policy_sdx_status "$sdx_store"
    done
    _policy_nag_status
    _policy_settings_status
    _policy_ssap_status
    _policy_cookie_status
}
