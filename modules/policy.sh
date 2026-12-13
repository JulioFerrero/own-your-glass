OYG_MOD_POLICY=1

# policy.sh — LG consent + webOSbrew update-blocker + telnet-disable policy.
# Re-applied every boot because the system silently re-accepts
# consents on component updates (F38). Jobs A/A2 touch webOSbrew flags:
# block_updates + telnet_disabled (absent flag ⇒ no unauth root-shell
# telnetd; sshd flag never touched). Job B rewrites accepted:true→false
# in /var/luna/preferences/eula via sed; backups ONCE, never overwritten.
# Job C declines the SDX stores A→D ("D" UNVERIFIED; resetEula
# NOT called); Job D moves the nag aside. Job E switches HbbTV and the SSAP
# phone-remote API off through settingsservice; Job F empties the LG ad
# cookie. Details: docs/FINDINGS.md (F38, F38a, F38b, F43, F43a, F49)


POLICY_FLAG=${POLICY_FLAG:-/var/luna/preferences/webosbrew_block_updates}
POLICY_TELNET_FLAG=${POLICY_TELNET_FLAG:-/var/luna/preferences/webosbrew_telnet_disabled}
POLICY_EULA=${POLICY_EULA:-/var/luna/preferences/eula}
POLICY_EULA_BACKUP=${POLICY_EULA_BACKUP:-"$OYG_BACKUP/eula.orig"}

# Job C: the three SDX/ACR consent stores. Each is a separate on-disk
# copy of the same logical consent state; eula-service keeps them in
# sync, but it is OUR job to keep them all declined. The basename is
# used as the state-key suffix (cmn|cache|user) and the backup file
# suffix (so the operator can `ls $OYG_BACKUP/eula-*.orig` and see
# exactly what we captured from each store at harden time).
POLICY_SDX_STORE_CMN=${POLICY_SDX_STORE_CMN:-/mnt/lg/cmn_data/sdp/eula-service/eula.json}
POLICY_SDX_STORE_CACHE=${POLICY_SDX_STORE_CACHE:-/mnt/lg/cache/sdp/eula-service/eula.json}
POLICY_SDX_STORE_USER=${POLICY_SDX_STORE_USER:-/mnt/lg/user/sdp/eula-service/eula.json}

# Job D: the marketing-nag activity schedule. Moved aside (renamed to
# "<path>.neutralised") so activitymanager cannot find it. Backed up
# once so restore is trivial.
POLICY_NAG_PATH=${POLICY_NAG_PATH:-/mnt/lg/cmn_data/sdp/eula-service/marketingAllowedDate.json}
POLICY_NAG_BACKUP=${POLICY_NAG_BACKUP:-"$OYG_BACKUP/marketingAllowedDate.json.orig"}
POLICY_NAG_NEUTRALISED_SUFFIX=${POLICY_NAG_NEUTRALISED_SUFFIX:-.neutralised}

# Job E: privacy switches, set through LG's settingsservice
# (category:key=wanted). The values from before the first run are saved
# once and put back by restore. OYG_POLICY_KEEP="<key> ..." leaves keys alone.
#   hbbTV                    HbbTV red-button apps: they load on their own
#                            with live TV and carry most of the third-party
#                            trackers seen on the wire (F49)
#   hbbTvDnt, hbbTvDeviceId  Do-Not-Track on, device ID off, for when
#                            HbbTV is switched back on
#   allowMobileDeviceAccess  the SSAP second-screen API on port 3001: after
#                            one pairing prompt a LAN device gets full remote
#                            control (LG ThinQ app, Home Assistant). The
#                            switch alone changes nothing visible on the
#                            wire, so port 3001 is also limited to localhost
#                            in xinetd, as LG already does for plain 3000.
POLICY_SETTINGS='
option:hbbTV=off
option:hbbTvDnt=on
option:hbbTvDeviceId=off
network:allowMobileDeviceAccess=false
'
POLICY_SETTINGS_BACKUP="$OYG_BACKUP/policy-settings.orig"

POLICY_SSAP_XINETD=/etc/xinetd.d/ssg_https
POLICY_SSAP_LOCAL="$OYG_ROOT/ssg_https"

# Job F: LG's ad cookie (es.ad.lgsmartad.com, set to expire in 2094).
# /dev/null is bind-mounted over it, so admanager reads and keeps nothing.
POLICY_AD_COOKIE=${POLICY_AD_COOKIE:-/mnt/lg/cmn_data/admanager/cookie/ad_cookie}

_policy_settings_harden() {
    have luna-send || { warn "policy: luna-send missing — privacy settings skipped"; return 0; }
    for spec in $POLICY_SETTINGS; do
        cat=${spec%%:*}; rest=${spec#*:}; key=${rest%%=*}; want=${rest#*=}
        case " ${OYG_POLICY_KEEP:-} " in *" $key "*) ok "policy: $cat.$key kept (OYG_POLICY_KEEP)"; continue ;; esac
        cur=$(oyg_setting_get "$cat" "$key")
        [ -n "$cur" ] || { ok "policy: setting $cat.$key not on this firmware — skipped"; continue; }
        if [ "$OYG_DRY_RUN" != "1" ] && ! grep -q "^$cat:$key=" "$POLICY_SETTINGS_BACKUP" 2>/dev/null; then
            printf '%s:%s=%s\n' "$cat" "$key" "$cur" >>"$POLICY_SETTINGS_BACKUP" 2>/dev/null || {
                warn "policy: cannot record $cat.$key in $POLICY_SETTINGS_BACKUP — left as $cur"
                continue
            }
        fi
        if [ "$cur" = "$want" ]; then
            ok "policy: $cat.$key already $want"
        elif [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: setSystemSettings %s.%s %s -> %s\n' "$cat" "$key" "$cur" "$want"
        elif oyg_setting_set "$cat" "$key" "$want"; then
            ok "policy: $cat.$key $cur -> $want"
        else
            warn "policy: could not set $cat.$key (still $cur)"
        fi
    done
}

# Lines that could not be set back stay in the backup for the next restore;
# deleting them would make the next harden record the hardened value as the
# original.
_policy_settings_restore() {
    [ -r "$POLICY_SETTINGS_BACKUP" ] || return 0
    left=$(mktemp 2>/dev/null) || { warn "policy: no temp file — privacy settings not restored"; return 1; }
    while IFS= read -r spec; do
        [ -n "$spec" ] || continue
        cat=${spec%%:*}; rest=${spec#*:}; key=${rest%%=*}; val=${rest#*=}
        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: setSystemSettings %s.%s -> %s\n' "$cat" "$key" "$val"
        elif oyg_setting_set "$cat" "$key" "$val"; then
            ok "policy: $cat.$key restored to $val"
        else
            warn "policy: could not restore $cat.$key (kept in $POLICY_SETTINGS_BACKUP)"
            printf '%s\n' "$spec" >>"$left"
        fi
    done <"$POLICY_SETTINGS_BACKUP"
    if [ "$OYG_DRY_RUN" = "1" ]; then
        rm -f "$left"
    elif [ -s "$left" ]; then
        mv -f "$left" "$POLICY_SETTINGS_BACKUP"
        return 1
    else
        rm -f "$left" "$POLICY_SETTINGS_BACKUP"
    fi
    return 0
}

# _policy_flag_set <file> <key> — touch a webOSbrew flag, recording first
# whether it was there before own-your-glass (policy.<key>.prev). Before
# 0.8.12 nothing was recorded; a flag found on such a TV is "unknown".
_policy_flag_set() {
    if [ -z "$(state_get "policy.$2.prev")" ] && [ "$OYG_DRY_RUN" != "1" ]; then
        if [ ! -e "$1" ]; then
            state_put "policy.$2.prev" absent
        elif [ -n "$(state_get "policy.$2")" ]; then
            state_put "policy.$2.prev" unknown
        else
            state_put "policy.$2.prev" present
        fi
    fi
    [ -e "$1" ] && { run touch "$1" 2>/dev/null; return; }
    # 0644, like the flags Homebrew Channel itself writes.
    run touch "$1" 2>/dev/null && chmod 0644 "$1" 2>/dev/null
}

# _policy_flag_restore <file> <key> <what> — remove the flag only if it was
# absent before own-your-glass. Returns 1 if that removal failed.
_policy_flag_restore() {
    prev=$(state_get "policy.$2.prev")
    if [ ! -e "$1" ]; then
        ok "policy: $3 flag already absent"
    elif [ "$prev" = "absent" ]; then
        if run rm -f "$1" 2>/dev/null; then
            ok "policy: removed $3 flag at $1 (it was not there before own-your-glass)"
        else
            warn "policy: could not remove $1 — manual cleanup required"
            return 1
        fi
    elif [ "$prev" = "present" ]; then
        ok "policy: kept $3 flag at $1 — it was there before own-your-glass"
    elif [ -n "$prev$(state_get "policy.$2")" ]; then
        warn "policy: kept $3 flag at $1 — set by a version that did not record whether you had it before; Homebrew Channel's settings turn it off"
    fi
    [ "$OYG_DRY_RUN" = "1" ] || state_drop "policy.$2.prev"
    return 0
}

_policy_mounted() {
    awk -v t="$1" '$5 == t { f = 1 } END { exit !f }' /proc/self/mountinfo 2>/dev/null
}

_policy_xinetd_reload() {
    xp=$(cat /var/run/xinetd.pid 2>/dev/null)
    [ -n "$xp" ] && kill -HUP "$xp" 2>/dev/null
}

# SSAP on 3001 limited to localhost: a copy of the xinetd entry with
# only_from added, bind-mounted over it, and xinetd told to re-read.
_policy_ssap_harden() {
    case " ${OYG_POLICY_KEEP:-} " in *" allowMobileDeviceAccess "*) return 0 ;; esac
    [ -f "$POLICY_SSAP_XINETD" ] || { ok "policy: no $POLICY_SSAP_XINETD — SSAP port left alone"; return 0; }
    _policy_mounted "$POLICY_SSAP_XINETD" && { ok "policy: SSAP port 3001 already localhost-only"; return 0; }
    if [ "$OYG_DRY_RUN" = "1" ]; then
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
    _policy_mounted "$POLICY_SSAP_XINETD" || return 0
    run umount "$POLICY_SSAP_XINETD" || { warn "policy: could not umount $POLICY_SSAP_XINETD"; return 1; }
    _policy_xinetd_reload
    ok "policy: SSAP port 3001 open to the LAN again"
}

_policy_cookie_mounted() {
    awk -v t="$POLICY_AD_COOKIE" '$5 == t { f = 1 } END { exit !f }' /proc/self/mountinfo 2>/dev/null
}

_policy_cookie_harden() {
    [ -e "$POLICY_AD_COOKIE" ] || { ok "policy: no LG ad cookie at $POLICY_AD_COOKIE"; return 0; }
    _policy_cookie_mounted && { ok "policy: LG ad cookie already emptied"; return 0; }
    run mount --bind /dev/null "$POLICY_AD_COOKIE" \
        && ok "policy: LG ad cookie emptied (/dev/null bind-mounted over $POLICY_AD_COOKIE)" \
        || warn "policy: could not bind-mount over $POLICY_AD_COOKIE"
}

_policy_cookie_restore() {
    _policy_cookie_mounted || return 0
    run umount "$POLICY_AD_COOKIE" || { warn "policy: could not umount $POLICY_AD_COOKIE"; return 1; }
    ok "policy: LG ad cookie back"
}

# _policy_eula_count_accepted <file>
#   Print the number of "accepted":true occurrences in <file>.
#   grep -c counts matching LINES, but the pattern may match more
#   than once per line on a minified file (it doesn't here — the
#   entries are on a single line each, so one match per entry).
#   We use grep -o + wc -l to count OCCURRENCES regardless of layout,
#   which is correct for either the pretty-printed or minified shape.
_policy_eula_count_accepted() {
    f=$1
    [ -r "$f" ] || { printf '0\n'; return 0; }
    if have grep; then
        grep -o '"accepted":true' "$f" 2>/dev/null | wc -l | tr -d ' '
    else
        # grep is mandatory on the device but degrade gracefully
        sed 's/"accepted":true/X/g' "$f" 2>/dev/null \
            | tr -cd 'X' | wc -c | tr -d ' '
    fi
}

# _policy_eula_collect_ids <file>
#   Print the list of "id":"..." values currently showing
#   "accepted":true, one per line. Used to name the offenders in
#   status output when the file isn't fully declined.
#   Implementation: awk walks the file, finding each "id":"..." and
#   then scoping the "accepted" check to the SAME entry (everything
#   up to the next opening brace `{` of the next object, or to the
#   end of the line / record). We do NOT scan forward to end-of-line
#   because the file may be minified and have multiple entries per
#   line — that earlier variant reported every id on the same line
#   as the first accepted:true match.
_policy_eula_collect_ids() {
    f=$1
    [ -r "$f" ] || return 0
    awk '
        {
            n = index($0, "\"id\":\"");
            while (n > 0) {
                rest = substr($0, n + length("\"id\":\""));
                endq = index(rest, "\"");
                if (endq == 0) break;
                id = substr(rest, 1, endq - 1);
                # Scope to the current entry: from the id to the next
                # "{" (start of next object) or end of record.
                tail = substr($0, n);
                end_entry = index(tail, "{");
                if (end_entry > 0) {
                    entry = substr(tail, 1, end_entry - 1);
                } else {
                    entry = tail;
                }
                if (index(entry, "\"accepted\":true") > 0) {
                    print id;
                }
                # Advance past this id; keep going.
                $0 = substr(rest, endq + 1);
                n = index($0, "\"id\":\"");
            }
        }
    ' "$f" 2>/dev/null
}

# _policy_sdx_status_dump <file>
#   Echo every statusList entry as `<code> <status>` on its own line.
#   Empty if the file is missing or not JSON (oyg_jflat, BusyBox awk).
_policy_sdx_status_dump() {
    [ -r "$1" ] || return 0
    oyg_jlist statusList managementTypeCode status <"$1"
}

# _policy_sdx_count_a <file>
#   Print the number of "A" (Accepted) entries in <file>'s statusList.
_policy_sdx_count_a() {
    [ -r "$1" ] || { printf '0\n'; return 0; }
    oyg_jflat <"$1" | awk -F'\t' '$1 ~ /^statusList\[[0-9]+\]\.status$/ && $2 == "A" { n++ } END { print n + 0 }'
}

# _policy_tos_ids — the consent ids to decline, space-separated; empty
#   means all of them. OYG_TOS_IDS when it is set (set but empty = all
#   again), else the list the last harden recorded: the boot hook runs
#   without OYG_TOS_IDS, and used to decline at the next boot exactly what
#   the list was meant to keep (#16). Ids are letters, digits, . _ - only:
#   they go into sed patterns.
_policy_tos_ids() {
    if [ "${OYG_TOS_IDS+set}" = set ]; then
        _t_ids=$OYG_TOS_IDS
    else
        _t_ids=$(state_get "policy.eula.allow" 2>/dev/null)
    fi
    _t_out=
    set -f
    for _t_id in $_t_ids; do
        case $_t_id in
            *[!A-Za-z0-9_.-]*) warn "policy: ignoring consent id '$_t_id' (letters, digits, . _ - only)" ;;
            *) _t_out="${_t_out:+$_t_out }$_t_id" ;;
        esac
    done
    set +f
    printf '%s' "$_t_out"
}

# _policy_sdx_count_a_for <file> <ids>
#   Like _policy_sdx_count_a, counting only the entries whose
#   managementTypeCode is one of <ids> (all entries when <ids> is empty).
_policy_sdx_count_a_for() {
    [ -n "$2" ] || { _policy_sdx_count_a "$1"; return 0; }
    [ -r "$1" ] || { printf '0\n'; return 0; }
    _policy_sdx_status_dump "$1" | awk -v ids="$2" '
        BEGIN { n = split(ids, a, " "); for (i = 1; i <= n; i++) w[a[i]] = 1 }
        $2 == "A" && ($1 in w) { c++ }
        END { print c + 0 }'
}

# _policy_sdx_count_entries <file>
#   Print the number of statusList entries in <file> (0 if it does not
#   parse). The harden sanity check compares the live store with its backup.
_policy_sdx_count_entries() {
    oyg_jflat <"$1" 2>/dev/null | awk -F'\t' '
        match($1, /^statusList\[[0-9]+\]/) { s[substr($1, 1, RLENGTH)] = 1 }
        END { n = 0; for (k in s) n++; print n }'
}

# _policy_sdx_decline_all <file> [<backup>] [<ids>]
#   Rewrite every statusList[].status "A" to "D" and change nothing else:
#   LG uses the "status" key only inside statusList, and a file where it
#   appears anywhere else is refused. With <ids>, only the entries whose
#   managementTypeCode is one of them (in either key order, within one
#   entry: an entry has no nested braces). Temp file + mv, the original
#   mode kept.
_policy_sdx_decline_all() {
    f=$1
    [ -r "$f" ] || return 1
    orig=${2:-}
    oyg_jflat <"$f" | awk -F'\t' '
        ($1 == "status" || $1 ~ /\.status$/) && $1 !~ /^statusList\[[0-9]+\]\.status$/ { bad = 1 }
        END { exit bad }' || {
        warn "policy: $f has a \"status\" key outside statusList — not rewritten"
        return 1
    }
    tmp=$(mktemp 2>/dev/null) || return 1
    script=$(mktemp 2>/dev/null) || { rm -f "$tmp"; return 1; }
    if [ -z "${3:-}" ]; then
        printf '%s\n' 's/"status"[[:space:]]*:[[:space:]]*"A"/"status": "D"/g' >"$script"
    else
        set -f
        for id in $3; do
            id=$(printf '%s' "$id" | sed 's/\./\\./g')
            code="\"managementTypeCode\"[[:space:]]*:[[:space:]]*\"$id\""
            st='"status"[[:space:]]*:[[:space:]]*'
            printf 's/\\(%s[^}]*%s\\)"A"/\\1"D"/g\n' "$code" "$st"
            printf 's/\\(%s\\)"A"\\([^}]*%s\\)/\\1"D"\\2/g\n' "$st" "$code"
        done >"$script"
        set +f
    fi
    if sed -f "$script" "$f" >"$tmp" 2>/dev/null \
        && oyg_mode_like "$f" "$tmp" "$orig" \
        && mv "$tmp" "$f" 2>/dev/null; then
        rm -f "$script" 2>/dev/null
        return 0
    fi
    rm -f "$tmp" "$script" 2>/dev/null
    return 1
}

# _policy_sdx_store_basename <path>
#   Reduce a /mnt/lg/<store>/sdp/... path to its <store> basename
#   (cmn | cache | user). Used as the state-key suffix and as the
#   backup-file suffix.
_policy_sdx_store_basename() {
    p=$1
    case "$p" in
        /mnt/lg/cmn_data/*)   printf 'cmn\n' ;;
        /mnt/lg/cache/*)      printf 'cache\n' ;;
        /mnt/lg/user/*)       printf 'user\n' ;;
        *)                    printf 'unknown\n' ;;
    esac
}

# _policy_sdx_backup_path <path> <basename>
#   Compute $OYG_BACKUP/eula-<basename>.orig from a store path.
_policy_sdx_backup_path() {
    bn=$2
    printf '%s/eula-%s.orig\n' "$OYG_BACKUP" "$bn"
}

mod_policy_harden() {
    require_root
    ensure_dirs

    # The consent ids to decline (empty = all), kept in state for the
    # boot hook, which runs without OYG_TOS_IDS. Jobs B and C both use it.
    tos_ids=$(_policy_tos_ids)
    state_put "policy.eula.allow" "$tos_ids"

    # -----------------------------------------------------------------
    # Job A — touch the webOSbrew update-blocker flag (idempotent).
    # -----------------------------------------------------------------
    flagdir=${POLICY_FLAG%/*}
    if [ ! -d "$flagdir" ]; then
        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: mkdir -p %s\n' "$flagdir"
        elif ! mkdir -p "$flagdir" 2>/dev/null; then
            warn "policy: cannot create $flagdir — flag step skipped (Job B still runs)"
        fi
    fi

    if [ "$OYG_DRY_RUN" = "1" ]; then
        printf 'DRY-RUN: touch %s\n' "$POLICY_FLAG"
        ok "policy: webOSbrew update-blocker flag would be present at $POLICY_FLAG"
    else
        if _policy_flag_set "$POLICY_FLAG" flagfile; then
            ok "policy: webOSbrew update-blocker flag present at $POLICY_FLAG"
        else
            warn "policy: touch $POLICY_FLAG failed (Job A2 + Job B still run)"
        fi
    fi
    state_put "policy.flagfile" "$POLICY_FLAG"

    # -----------------------------------------------------------------
    # Job A2 — touch the webOSbrew telnet-disable flag (idempotent).
    # -----------------------------------------------------------------
    # webOSbrew's startup.sh launches `telnetd -l /bin/sh` only when
    # this file is ABSENT. Keeping it present suppresses the launch
    # entirely. `telnetd -l /bin/sh` is an unauthenticated root shell
    # on the LAN — the operator's management path is SSH, so we want
    # telnetd off and never want it to come back on a reboot.
    tflagdir=${POLICY_TELNET_FLAG%/*}
    if [ ! -d "$tflagdir" ]; then
        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: mkdir -p %s\n' "$tflagdir"
        elif ! mkdir -p "$tflagdir" 2>/dev/null; then
            warn "policy: cannot create $tflagdir — telnet-disable step skipped (Job B still runs)"
        fi
    fi

    if [ "$OYG_DRY_RUN" = "1" ]; then
        printf 'DRY-RUN: touch %s\n' "$POLICY_TELNET_FLAG"
        ok "policy: webOSbrew telnet-disable flag would be present at $POLICY_TELNET_FLAG"
    else
        if _policy_flag_set "$POLICY_TELNET_FLAG" telnetflag; then
            ok "policy: webOSbrew telnet-disable flag present at $POLICY_TELNET_FLAG"
        else
            warn "policy: touch $POLICY_TELNET_FLAG failed (Job B still runs)"
        fi
    fi
    state_put "policy.telnetflag" "$POLICY_TELNET_FLAG"

    # -----------------------------------------------------------------
    # Job B — force-decline LG consents.
    # -----------------------------------------------------------------
    if [ ! -e "$POLICY_EULA" ]; then
        warn "policy: $POLICY_EULA does not exist — Job B skipped (Job C/D still run)"
        state_put "policy.eula.path" "$POLICY_EULA"
    else
        state_put "policy.eula.path" "$POLICY_EULA"

    # 1. Back up once. Never overwrite the original.
    if [ ! -e "$POLICY_EULA_BACKUP" ]; then
        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: cp -p %s %s\n' "$POLICY_EULA" "$POLICY_EULA_BACKUP"
        else
            if run cp -p "$POLICY_EULA" "$POLICY_EULA_BACKUP" 2>/dev/null; then
                ok "policy: backed up $POLICY_EULA to $POLICY_EULA_BACKUP"
            else
                err "policy: could not back up $POLICY_EULA — refusing to rewrite"
                return 1
            fi
        fi
    else
        ok "policy: backup already present at $POLICY_EULA_BACKUP (preserved)"
    fi
    state_put "policy.eula.backup" "$POLICY_EULA_BACKUP"

    # 2. Record BEFORE state.
    before=$(_policy_eula_count_accepted "$POLICY_EULA")
    state_put "policy.eula.last.before" "$before"

    # 3. Rewrite. We use sed; we write to a temp file and mv.
    #    The pattern "accepted":true → "accepted":false is unambiguous
    #    in this file because every entry's "accepted" is a literal
    #    JSON boolean, not a nested object. Verify before/after on
    #    the dry-run path so the operator sees the planned effect.
    tmp=$(mktemp 2>/dev/null) || {
        err "policy: mktemp failed — cannot write $POLICY_EULA"
        return 1
    }

    if [ -n "$tos_ids" ]; then
        # Allow-list: decline ONLY the named ids.
        allow=$tos_ids
        ok "policy: allow-list active — declining only: $allow"
        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: would rewrite per-id sed for: %s\n' "$allow"
        fi
        sed_cmd=""
        for id in $allow; do
            [ -z "$id" ] && continue
            # Per-id pattern is safe because "id" immediately precedes
            # "accepted" in every entry on this device.
            sed_cmd="$sed_cmd -e s/\"id\":\"$id\",\"accepted\":true/\"id\":\"$id\",\"accepted\":false/g"
        done
        # shellcheck disable=SC2086
        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: sed%s %s > %s ; mv %s %s\n' \
                "$sed_cmd" "$POLICY_EULA" "$tmp" "$tmp" "$POLICY_EULA"
        else
            # shellcheck disable=SC2086
            if sed $sed_cmd "$POLICY_EULA" >"$tmp" 2>/dev/null \
                && oyg_mode_like "$POLICY_EULA" "$tmp" "$POLICY_EULA_BACKUP" \
                && mv "$tmp" "$POLICY_EULA" 2>/dev/null; then
                : # ok handled below
            else
                rm -f "$tmp" 2>/dev/null
                err "policy: sed rewrite failed for allow-list"
                return 1
            fi
        fi
    else
        # Default: decline ALL.
        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: sed -e s/"accepted":true/"accepted":false/g %s > %s ; mv %s %s\n' \
                "$POLICY_EULA" "$tmp" "$tmp" "$POLICY_EULA"
        else
            if sed -e 's/"accepted":true/"accepted":false/g' "$POLICY_EULA" >"$tmp" 2>/dev/null \
                && oyg_mode_like "$POLICY_EULA" "$tmp" "$POLICY_EULA_BACKUP" \
                && mv "$tmp" "$POLICY_EULA" 2>/dev/null; then
                : # ok handled below
            else
                rm -f "$tmp" 2>/dev/null
                err "policy: sed rewrite failed"
                return 1
            fi
        fi
    fi

    # 4. Verify AFTER state and JSON sanity.
    if [ "$OYG_DRY_RUN" = "1" ]; then
        # In dry-run we DO NOT mutate the file, so the AFTER count
        # would equal the BEFORE count. Report the planned effect
        # instead and skip the on-disk sanity check. No return here:
        # the dry run goes on to show Jobs C to F (#16).
        rm -f "$tmp"
        if [ -n "$tos_ids" ]; then
            n=0
            for id in $tos_ids; do
                c=$(grep -o "\"id\":\"$id\",\"accepted\":true" "$POLICY_EULA" 2>/dev/null | wc -l | tr -d ' ')
                n=$((n + c))
            done
            ok "policy: would decline $n accepted entr(y/ies) among $tos_ids (accepted in all: $before)"
        else
            ok "policy: would decline $before accepted entr(y/ies) (all)"
        fi
        state_put "policy.eula.flipped" "$before"
    else

    after=$(_policy_eula_count_accepted "$POLICY_EULA")
    flipped=$((before - after))
    if [ "$flipped" -lt 0 ]; then
        flipped=0
    fi
    state_put "policy.eula.flipped" "$flipped"

    # JSON sanity: the file must still parse as JSON object start/end
    # and the "accepted" key must still appear the expected number of
    # times (we did not lose entries). We do a quick structural check
    # because there is no python here. We use awk to extract the first
    # and last non-whitespace bytes (head -c 1 is portable enough on
    # BusyBox; BSD tail -c 1 has line-buffering quirks we want to
    # avoid).
    first=$(awk 'NR==1 { sub(/^[[:space:]]+/, ""); printf "%s", substr($0, 1, 1); exit }' "$POLICY_EULA" 2>/dev/null)
    last=$(awk 'END { line = $0; sub(/[[:space:]]+$/, "", line); printf "%s", substr(line, length(line), 1) }' "$POLICY_EULA" 2>/dev/null)
    if [ "$first" != "{" ] || [ "$last" != "}" ]; then
        warn "policy: $POLICY_EULA lost its outer { } after rewrite — JSON may be malformed"
        warn "policy: restoring from backup $POLICY_EULA_BACKUP"
        if cp -p "$POLICY_EULA_BACKUP" "$POLICY_EULA" 2>/dev/null; then
            err 'policy: rollback succeeded; rerun `oyg harden --only policy` to retry'
            return 1
        fi
        err "policy: rollback FAILED — restore $POLICY_EULA manually from $POLICY_EULA_BACKUP"
        return 1
    fi

    ok "policy: rewrote $POLICY_EULA — flipped $flipped entr(y/ies) (before=$before after=$after)"
    fi  # close the dry-run `if ... else`
    fi  # close `if [ ! -e "$POLICY_EULA" ] ... else ...`

    # -----------------------------------------------------------------
    # Job C — force-decline the SDX/ACR consent stores (the ones the
    # SDX/ACR/QCARD delivery pipeline actually consults).
    # -----------------------------------------------------------------
    # Idempotency contract: backups written ONCE and preserved; all-D
    # files are left untouched (reported OK); missing store is N/A, does
    # not fail the module.
    sdx_store_fail=0
    sdx_store_list=""
    for sdx_store_path in \
        "$POLICY_SDX_STORE_CMN" \
        "$POLICY_SDX_STORE_CACHE" \
        "$POLICY_SDX_STORE_USER" \
    ; do
        sdx_bn=$(_policy_sdx_store_basename "$sdx_store_path")
        sdx_bak=$(_policy_sdx_backup_path "$sdx_store_path" "$sdx_bn")
        sdx_key_prefix="policy.sdx.$sdx_bn"
        state_put "$sdx_key_prefix.path"   "$sdx_store_path"
        state_put "$sdx_key_prefix.backup" "$sdx_bak"
        sdx_store_list="$sdx_store_list $sdx_bn"

        if [ ! -e "$sdx_store_path" ]; then
            ok "policy: sdx store $sdx_bn absent ($sdx_store_path) — N/A"
            state_put "$sdx_key_prefix.last.before" "0"
            state_put "$sdx_key_prefix.last.after"  "0"
            state_put "$sdx_key_prefix.applied"     "n/a"
            continue
        fi

        # 1. Back up once.
        if [ ! -e "$sdx_bak" ]; then
            if [ "$OYG_DRY_RUN" = "1" ]; then
                printf 'DRY-RUN: cp -p %s %s\n' "$sdx_store_path" "$sdx_bak"
            else
                if ! run cp -p "$sdx_store_path" "$sdx_bak" 2>/dev/null; then
                    warn "policy: sdx store $sdx_bn — could not back up to $sdx_bak — refusing to rewrite"
                    sdx_store_fail=$((sdx_store_fail + 1))
                    continue
                fi
                ok "policy: sdx store $sdx_bn — backed up to $sdx_bak"
            fi
        else
            ok "policy: sdx store $sdx_bn — backup already present at $sdx_bak (preserved)"
        fi

        # 2. BEFORE state: the accepted entries we are to decline (only
        #    the OYG_TOS_IDS ones when it is set; the rest stay as they are).
        sdx_before=$(_policy_sdx_count_a_for "$sdx_store_path" "$tos_ids")
        state_put "$sdx_key_prefix.last.before" "$sdx_before"
        sdx_only=""
        [ -n "$tos_ids" ] && sdx_only=" among $tos_ids"

        # 3. Rewrite. Skip if nothing to flip.
        if [ "$sdx_before" = "0" ]; then
            ok "policy: sdx store $sdx_bn — already fully declined$sdx_only (before=0)"
            state_put "$sdx_key_prefix.last.after" "0"
            state_put "$sdx_key_prefix.applied"    "1"
            continue
        fi

        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: rewrite %s (A→D for %s entries)\n' \
                "$sdx_store_path" "$sdx_before"
            ok "policy: sdx store $sdx_bn — would flip $sdx_before entr(y/ies)$sdx_only (A→D)"
            state_put "$sdx_key_prefix.last.after" "0"
            state_put "$sdx_key_prefix.applied"    "1"
            continue
        fi

        if ! _policy_sdx_decline_all "$sdx_store_path" "$sdx_bak" "$tos_ids"; then
            warn "policy: sdx store $sdx_bn — rewrite failed (unexpected shape, or not writable)"
            sdx_store_fail=$((sdx_store_fail + 1))
            state_put "$sdx_key_prefix.last.after" "$sdx_before"
            continue
        fi

        # 4. AFTER state + JSON sanity.
        sdx_after=$(_policy_sdx_count_a_for "$sdx_store_path" "$tos_ids")
        state_put "$sdx_key_prefix.last.after" "$sdx_after"

        # JSON sanity: the file must still parse and contain the same
        # number of statusList entries we started with, counted in the
        # live file and in the backup (the backup is all-A, so
        # _policy_sdx_count_a is the wrong counter).
        sdx_sanity_entries=$(_policy_sdx_count_entries "$sdx_store_path")
        sdx_orig_entries=$(_policy_sdx_count_entries "$sdx_bak")
        if [ "$sdx_sanity_entries" != "$sdx_orig_entries" ] || [ "$sdx_sanity_entries" = "0" ]; then
            warn "policy: sdx store $sdx_bn — entry-count sanity failed ($sdx_sanity_entries vs backup $sdx_orig_entries) — restoring from backup"
            if cp -p "$sdx_bak" "$sdx_store_path" 2>/dev/null; then
                err "policy: sdx store $sdx_bn — rollback OK; rerun \`oyg harden --only policy\` to retry"
            else
                err "policy: sdx store $sdx_bn — rollback FAILED — restore $sdx_store_path manually from $sdx_bak"
            fi
            sdx_store_fail=$((sdx_store_fail + 1))
            continue
        fi
        if [ "$sdx_after" != "0" ]; then
            warn "policy: sdx store $sdx_bn — still has $sdx_after Accepted entries after rewrite (eula-service may have raced us)"
            sdx_store_fail=$((sdx_store_fail + 1))
        else
            ok "policy: sdx store $sdx_bn — flipped $sdx_before entr(y/ies)$sdx_only (A→D, after=$sdx_after)"
        fi
        state_put "$sdx_key_prefix.applied" "1"
    done
    state_put "policy.sdx.stores" "$(trim "$sdx_store_list")"

    # -----------------------------------------------------------------
    # Job D — neutralize the marketing-nag activity.
    # -----------------------------------------------------------------
    # Path: $POLICY_NAG_PATH
    # Strategy: back it up once to $POLICY_NAG_BACKUP, then rename the
    # live file aside to <path><.neutralised>. Activity-manager cannot
    # find a missing schedule file, so the toast never fires.
    state_put "policy.nag.path"   "$POLICY_NAG_PATH"
    state_put "policy.nag.backup" "$POLICY_NAG_BACKUP"

    nag_neutral_path="${POLICY_NAG_PATH}${POLICY_NAG_NEUTRALISED_SUFFIX}"

    if [ ! -e "$POLICY_NAG_PATH" ] && [ ! -e "$nag_neutral_path" ]; then
        # Never existed (or eula-service has stopped creating it).
        ok "policy: nag schedule absent at $POLICY_NAG_PATH — N/A"
        state_put "policy.nag.neutralised" "n/a"
    elif [ -e "$nag_neutral_path" ] && [ ! -e "$POLICY_NAG_PATH" ]; then
        # Already moved aside by a previous run — idempotent.
        ok "policy: nag schedule already neutralised (live absent, $nag_neutral_path present)"
        state_put "policy.nag.neutralised" "1"
        if [ ! -e "$POLICY_NAG_BACKUP" ]; then
            # We neutralised it but somehow don't have the backup
            # (shouldn't happen — back up happens before move). Be
            # defensive: capture whatever is in the neutralised slot
            # so restore still has something to put back.
            if [ "$OYG_DRY_RUN" = "1" ]; then
                printf 'DRY-RUN: cp -p %s %s\n' "$nag_neutral_path" "$POLICY_NAG_BACKUP"
            else
                run cp -p "$nag_neutral_path" "$POLICY_NAG_BACKUP" 2>/dev/null \
                    && warn "policy: nag schedule backup was missing — captured from $nag_neutral_path" \
                    || warn "policy: nag schedule — could not capture $nag_neutral_path to backup"
            fi
        fi
    else
        # Live file present. Back up once, then rename.
        if [ ! -e "$POLICY_NAG_BACKUP" ]; then
            if [ "$OYG_DRY_RUN" = "1" ]; then
                printf 'DRY-RUN: cp -p %s %s\n' "$POLICY_NAG_PATH" "$POLICY_NAG_BACKUP"
            else
                if run cp -p "$POLICY_NAG_PATH" "$POLICY_NAG_BACKUP" 2>/dev/null; then
                    ok "policy: nag schedule — backed up $POLICY_NAG_PATH to $POLICY_NAG_BACKUP"
                else
                    warn "policy: nag schedule — could not back up $POLICY_NAG_PATH — refusing to move"
                fi
            fi
        else
            ok "policy: nag schedule — backup already present at $POLICY_NAG_BACKUP (preserved)"
        fi

        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: mv %s %s\n' "$POLICY_NAG_PATH" "$nag_neutral_path"
            ok "policy: nag schedule — would move $POLICY_NAG_PATH → $nag_neutral_path"
            state_put "policy.nag.neutralised" "1"
        elif [ ! -e "$POLICY_NAG_BACKUP" ]; then
            warn "policy: nag schedule — no backup, so $POLICY_NAG_PATH is not moved"
        else
            if run mv "$POLICY_NAG_PATH" "$nag_neutral_path" 2>/dev/null; then
                ok "policy: nag schedule — neutralised (moved aside to $nag_neutral_path)"
                state_put "policy.nag.neutralised" "1"
            else
                warn "policy: nag schedule — could not move $POLICY_NAG_PATH — manual cleanup required"
            fi
        fi
    fi

    # Job E + F — privacy switches and the ad cookie.
    _policy_settings_harden
    _policy_ssap_harden
    _policy_cookie_harden

    if [ "$sdx_store_fail" -gt 0 ]; then
        err "policy: $sdx_store_fail SDX store(s) failed to fully decline — see warnings above"
        # We still mark applied=1 if the flag files + EULA succeeded;
        # status reports the per-store failures separately so verify
        # surfaces them. The boot hook re-applies anyway.
        state_put "policy.applied" "1"
        return 0
    fi

    state_put "policy.applied" "1"
    return 0
}

mod_policy_restore() {
    require_root

    rc=0

    # Job E + F — privacy switches and the ad cookie.
    _policy_settings_restore || rc=1
    _policy_ssap_restore || rc=1
    _policy_cookie_restore || rc=1

    # Job A / A2 — the webOSbrew flags go only if they were not there
    # before. Removing the telnet one brings back webOSbrew's default:
    # `telnetd -l /bin/sh` (a root shell on the LAN) from the next boot.
    _policy_flag_restore "$POLICY_FLAG" flagfile "webOSbrew update-blocker" || rc=1
    _policy_flag_restore "$POLICY_TELNET_FLAG" telnetflag "webOSbrew telnet-disable" || rc=1
    [ -e "$POLICY_TELNET_FLAG" ] \
        || warn "policy: no webOSbrew telnet-disable flag — telnetd (root shell, no password) may listen on the LAN from the next boot"

    # Job B — restore the EULA file from backup.
    if [ ! -e "$POLICY_EULA_BACKUP" ]; then
        warn "policy: no backup at $POLICY_EULA_BACKUP — cannot restore EULA"
        rc=1
    elif [ ! -e "$POLICY_EULA" ]; then
        warn "policy: $POLICY_EULA missing; nothing to restore"
    else
        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: cp -p %s %s\n' "$POLICY_EULA_BACKUP" "$POLICY_EULA"
        elif run cp -p "$POLICY_EULA_BACKUP" "$POLICY_EULA" 2>/dev/null; then
            ok "policy: restored $POLICY_EULA from $POLICY_EULA_BACKUP"
            oyg_retire_backup "$POLICY_EULA_BACKUP"
        else
            warn "policy: cp $POLICY_EULA_BACKUP $POLICY_EULA failed"
            rc=1
        fi
    fi

    # Job C — restore each SDX/ACR consent store from its backup.
    # If the store is missing AND the backup is missing, we have
    # nothing to do (the original state was "absent" — leave it alone).
    # If the store is missing but the backup exists, we copy the
    # backup back so the system sees the pre-hardened state.
    for sdx_store_path in \
        "$POLICY_SDX_STORE_CMN" \
        "$POLICY_SDX_STORE_CACHE" \
        "$POLICY_SDX_STORE_USER" \
    ; do
        sdx_bn=$(_policy_sdx_store_basename "$sdx_store_path")
        sdx_bak=$(_policy_sdx_backup_path "$sdx_store_path" "$sdx_bn")
        if [ ! -e "$sdx_bak" ]; then
            # No backup means we never wrote it. Skip silently — no
            # audit trail to lose, no state to undo.
            continue
        fi
        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: cp -p %s %s\n' "$sdx_bak" "$sdx_store_path"
        elif run cp -p "$sdx_bak" "$sdx_store_path" 2>/dev/null; then
            ok "policy: sdx store $sdx_bn — restored $sdx_store_path from $sdx_bak"
            oyg_retire_backup "$sdx_bak"
        else
            warn "policy: sdx store $sdx_bn — cp $sdx_bak $sdx_store_path failed"
            rc=1
        fi
    done

    # Job D — put the marketing-nag schedule back.
    nag_neutral_path="${POLICY_NAG_PATH}${POLICY_NAG_NEUTRALISED_SUFFIX}"
    if [ -e "$nag_neutral_path" ] && [ ! -e "$POLICY_NAG_PATH" ]; then
        if [ "$OYG_DRY_RUN" = "1" ]; then
            printf 'DRY-RUN: mv %s %s\n' "$nag_neutral_path" "$POLICY_NAG_PATH"
        elif run mv "$nag_neutral_path" "$POLICY_NAG_PATH" 2>/dev/null; then
            ok "policy: nag schedule — restored $POLICY_NAG_PATH from $nag_neutral_path"
            oyg_retire_backup "$POLICY_NAG_BACKUP"
        else
            warn "policy: nag schedule — mv $nag_neutral_path $POLICY_NAG_PATH failed"
            rc=1
        fi
    elif [ -e "$POLICY_NAG_PATH" ]; then
        # LG wrote a new schedule since; the one we moved aside is stale.
        [ -e "$nag_neutral_path" ] && run rm -f "$nag_neutral_path" 2>/dev/null
        ok "policy: nag schedule — already present at $POLICY_NAG_PATH"
    else
        # Neither file exists. Nothing to restore.
        ok "policy: nag schedule — nothing to restore (neither live nor neutralised present)"
    fi

    state_drop "policy.applied"
    state_drop "policy.flagfile"
    state_drop "policy.telnetflag"
    state_drop "policy.eula.path"
    state_drop "policy.eula.backup"
    state_drop "policy.eula.flipped"
    state_drop "policy.eula.allow"
    state_drop "policy.eula.last.before"
    state_drop "policy.sdx.stores"
    state_drop "policy.nag.path"
    state_drop "policy.nag.backup"
    state_drop "policy.nag.neutralised"
    for sdx_store_path in \
        "$POLICY_SDX_STORE_CMN" \
        "$POLICY_SDX_STORE_CACHE" \
        "$POLICY_SDX_STORE_USER" \
    ; do
        sdx_bn=$(_policy_sdx_store_basename "$sdx_store_path")
        state_drop "policy.sdx.$sdx_bn.path"
        state_drop "policy.sdx.$sdx_bn.backup"
        state_drop "policy.sdx.$sdx_bn.last.before"
        state_drop "policy.sdx.$sdx_bn.last.after"
        state_drop "policy.sdx.$sdx_bn.applied"
    done

    return $rc
}

mod_policy_status() {
    # Job A: update-blocker flag check.
    if [ -e "$POLICY_FLAG" ]; then
        print_status OK "policy: webOSbrew update-blocker flag present at $POLICY_FLAG"
    else
        print_status FAIL "policy: webOSbrew update-blocker flag MISSING at $POLICY_FLAG"
    fi

    # Job A2: telnet-disable flag check. We report OK / FAIL on the
    # flag's own presence — its absence means webOSbrew's startup.sh
    # will launch `telnetd -l /bin/sh` on the next boot.
    if [ -e "$POLICY_TELNET_FLAG" ]; then
        print_status OK "policy: webOSbrew telnet-disable flag present at $POLICY_TELNET_FLAG"
    else
        print_status FAIL "policy: webOSbrew telnet-disable flag MISSING at $POLICY_TELNET_FLAG — telnetd may launch on next boot"
    fi

    # Job B: EULA check. Skip if absent but continue to Job C/D so the
    # operator still gets the SDX/nag status. We used to `return` here
    # when the EULA file was missing, but Job C and Job D are
    # independent and must report independently.
    if [ ! -e "$POLICY_EULA" ]; then
        print_status N/A "policy: $POLICY_EULA does not exist on this device (Job B skipped)"
    else
        applied=$(state_get "policy.applied")
        if [ "$applied" != "1" ]; then
            # First-time / pre-harden: just report what's there.
            cur=$(_policy_eula_count_accepted "$POLICY_EULA")
            if [ "$cur" = "0" ]; then
                print_status N/A "policy: $POLICY_EULA has zero accepted entries (not yet hardened)"
            else
                # Show offenders so the operator knows what would be declined.
                offenders=$(_policy_eula_collect_ids "$POLICY_EULA" | tr '\n' ',' | sed 's/,$//')
                print_status FAIL "policy: $POLICY_EULA has $cur accepted entr(y/ies): $offenders — not yet hardened"
            fi
        else
            cur=$(_policy_eula_count_accepted "$POLICY_EULA")
            allow=$(state_get "policy.eula.allow")
            flipped=$(state_get "policy.eula.flipped")
            before=$(state_get "policy.eula.last.before")

            if [ -n "$allow" ]; then
                # Allow-list mode: check that each allow-list id is false.
                bad=""
                for id in $allow; do
                    [ -z "$id" ] && continue
                    if grep -q "\"id\":\"$id\",\"accepted\":true" "$POLICY_EULA" 2>/dev/null; then
                        bad="$bad $id"
                    fi
                done
                bad=$(trim "$bad")
                if [ -z "$bad" ]; then
                    print_status OK "policy/eula: allow-list $allow all declined (last flipped=$flipped before=$before current=$cur)"
                else
                    print_status FAIL "policy/eula: allow-list entries still accepted:$bad (current=$cur)"
                fi
            else
                # Default: every entry must be false.
                if [ "$cur" = "0" ]; then
                    print_status OK "policy/eula: zero accepted entries (last flipped=$flipped before=$before)"
                else
                    offenders=$(_policy_eula_collect_ids "$POLICY_EULA" | tr '\n' ',' | sed 's/,$//')
                    print_status FAIL "policy/eula: $cur accepted entr(y/ies): $offenders"
                fi
            fi
        fi
    fi

    # Job C: SDX/ACR consent stores. For each store, show every code's
    # current status so the operator sees what is on disk, and FAIL
    # the line if any entry is still "A".
    for sdx_store_path in \
        "$POLICY_SDX_STORE_CMN" \
        "$POLICY_SDX_STORE_CACHE" \
        "$POLICY_SDX_STORE_USER" \
    ; do
        sdx_bn=$(_policy_sdx_store_basename "$sdx_store_path")
        if [ ! -e "$sdx_store_path" ]; then
            print_status N/A "policy/sdx.$sdx_bn: $sdx_store_path does not exist on this device"
            continue
        fi
        dump=$(_policy_sdx_status_dump "$sdx_store_path" 2>/dev/null)
        if [ -z "$dump" ]; then
            print_status FAIL "policy/sdx.$sdx_bn: $sdx_store_path exists but is not parseable as JSON"
            continue
        fi
        # Build a compact "<code>=<status> ..." summary and flag any A,
        # except the ones an OYG_TOS_IDS list chose to keep.
        sdx_allow=$(state_get "policy.eula.allow")
        bad_entries=""
        kept=""
        summary=""
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            code=$(printf '%s' "$line" | awk '{print $1}')
            status=$(printf '%s' "$line" | awk '{print $2}')
            summary="$summary $code=$status"
            if [ "$status" = "A" ]; then
                case " $sdx_allow " in
                    "  " | *" $code "*) bad_entries="$bad_entries $code" ;;
                    *) kept="$kept $code" ;;
                esac
            fi
        done <<EOF
$dump
EOF
        summary=$(trim "$summary")
        bad_entries=$(trim "$bad_entries")
        kept=$(trim "$kept")
        if [ -n "$bad_entries" ]; then
            print_status FAIL "policy/sdx.$sdx_bn: still Accepted:$bad_entries ($summary)"
        elif [ -n "$kept" ]; then
            print_status OK "policy/sdx.$sdx_bn:$summary (kept accepted, not in OYG_TOS_IDS: $kept)"
        else
            print_status OK "policy/sdx.$sdx_bn:$summary"
        fi
    done

    # Job D: marketing-nag activity schedule. OK if the live file is
    # absent AND the backup exists (we neutralised it). N/A if neither
    # file exists. FAIL if the live file is back (eula-service may
    # have recreated it since last boot).
    nag_neutral_path="${POLICY_NAG_PATH}${POLICY_NAG_NEUTRALISED_SUFFIX}"
    if [ -e "$POLICY_NAG_PATH" ]; then
        # Live file is present. We expect it to be gone (or at
        # <nag_neutral_path>). Report FAIL — the boot hook will move
        # it aside again on the next cycle.
        print_status FAIL "policy/nag: live $POLICY_NAG_PATH is present (schedule can fire — will be moved aside on next boot)"
    elif [ -e "$nag_neutral_path" ]; then
        print_status OK "policy/nag: neutralised ($POLICY_NAG_PATH → $nag_neutral_path)"
    elif [ -e "$POLICY_NAG_BACKUP" ]; then
        print_status N/A "policy/nag: backup exists but neither live nor neutralised path does (eula-service may have rewritten — will be re-neutralised on next boot)"
    else
        print_status N/A "policy/nag: $POLICY_NAG_PATH does not exist on this device"
    fi

    # Job E: privacy switches (live values).
    for spec in $POLICY_SETTINGS; do
        cat=${spec%%:*}; rest=${spec#*:}; key=${rest%%=*}; want=${rest#*=}
        case " ${OYG_POLICY_KEEP:-} " in *" $key "*) continue ;; esac
        cur=$(oyg_setting_get "$cat" "$key")
        if [ -z "$cur" ]; then
            print_status N/A "policy/settings: $cat.$key not on this firmware"
        elif [ "$cur" = "$want" ]; then
            print_status OK "policy/settings: $cat.$key=$cur"
        else
            print_status FAIL "policy/settings: $cat.$key=$cur (want $want)"
        fi
    done

    if [ -f "$POLICY_SSAP_XINETD" ]; then
        if _policy_mounted "$POLICY_SSAP_XINETD"; then
            print_status OK "policy/ssap: port 3001 localhost-only"
        else
            print_status FAIL "policy/ssap: port 3001 open to the LAN"
        fi
    fi

    # Job F: ad cookie.
    if [ ! -e "$POLICY_AD_COOKIE" ]; then
        print_status N/A "policy/cookie: no LG ad cookie on this device"
    elif _policy_cookie_mounted; then
        print_status OK "policy/cookie: LG ad cookie emptied"
    else
        print_status FAIL "policy/cookie: LG ad cookie in place ($POLICY_AD_COOKIE)"
    fi
}
