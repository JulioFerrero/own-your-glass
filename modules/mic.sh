OYG_MOD_MIC=1

# mic.sh — neutralise the microphone capture path at the device-node level.
# amixer was a dead end on this hardware: the writable capture control is
# driver-owned and returns "Operation not permitted" when closed (F8). We
# bind-mount /dev/null over each capture PCM node (/dev/snd/pcmC<card>D<dev>c)
# so open() gets ENXIO and arecord yields 0 bytes; nodes are enumerated
# dynamically (walk /dev/snd + cross-check /proc/asound/pcm).
# Playback & loopback nodes (NEVER touched): pcmC0D0p … pcmC0D7p,
# pcmC0D10c (BT audio source / A2DP), pcmC0D14c (WOWCAST soundbar loopback),
# and any capture device whose name says it carries the TV's own sound, not
# the room: webOS 11 names them on card 1 (SpeakerFeedback, MixerCapture,
# SoundEngineCapture, BluetoothCapture; #17). See MIC_LOOPBACK_NAMES.
# Details, verification history and findings: docs/FINDINGS.md (F8, F38a)

# State keys (per node):
#   mic.node.<basename>.mode.orig  — original mode (e.g. "660")
#   mic.node.<basename>.bound      — "1" if we bind-mounted /dev/null over it
#   mic.applied                    — "1" if harden completed (any node bound)

# mod_mic_list_capture_nodes
#   Print all capture PCM device-node paths under /dev/snd, one per line.
#   Dynamic enumeration takes precedence over any hardcoded fallback:
#     1) walk /dev/snd/pcmC* and select names ending in 'c' (capture)
#     2) cross-check with /proc/asound/pcm lines whose INFO column
#        contains "capture" — only nodes that appear in BOTH sources
#        are kept (so we never accidentally target a playback node if
#        the kernel naming is unusual)
#     3) only when there is nothing to scan (no /dev/snd and no
#        /proc/asound/pcm, e.g. a dev machine), fall back to the known
#        webOS 10 capture list. A TV whose sound card has no capture
#        device (webOS 4 43UM7300: the mic is in the remote) prints
#        nothing.
MIC_NONE="mic: no built-in microphone (no capture device; the remote's mic is the voice module's)"

# Capture devices whose /proc/asound/pcm name matches this (any case) carry
# the TV's own audio: binding one silences Bluetooth headphones or the
# soundbar (#1, #17). Device names come from the driver: webOS 11 card 1
# has SpeakerFeedback, MixerCapture, SoundEngineCapture, BluetoothCapture
# next to the "WoV PDM Mic"; webOS 10 calls the soundbar one MARS WOWCAST.
MIC_LOOPBACK_NAMES='feedback|mixer|soundengine|bluetooth|wowcast|loopback'

# _mod_mic_pcm_scan <mic|loop> — from /proc/asound/pcm, the capture nodes
# that are microphones (mic) or that carry the TV's own audio (loop).
_mod_mic_pcm_scan() {
    [ -n "$_pcm_src" ] || return 0
    awk -F': ' -v want="$1" -v loop="$MIC_LOOPBACK_NAMES" '
        /^ *[0-9]+-[0-9]+:/ {
            split($1, hd, "-");
            card = hd[1] + 0; dev  = hd[2] + 0;
            rest = $0; sub(/^[^:]*:[^:]*: /, "", rest);
            if (rest !~ /capture/) next;
            # Internal SoC audio loopback capture endpoints, by number:
            # - card 0 dev 10 (hw:0,10): Bluetooth audio source (btaudiosrc)
            # - card 0 dev 14 (hw:0,14): WOWCAST wireless soundbar loopback
            # and by name, where the driver gives one ($2 id, $3 name).
            is_loop = (card == 0 && (dev == 10 || dev == 14)) \
                || tolower($2 " " $3) ~ loop;
            if ((want == "loop") == is_loop) printf "/dev/snd/pcmC%dD%dc\n", card, dev;
        }
    ' "$_pcm_src" 2>/dev/null
}

# _mod_mic_pcm_src — set _pcm_src to the /proc/asound/pcm to read, or "".
_mod_mic_pcm_src() {
    if [ -n "${OYG_PROC_ASOUND_PCM:-}" ] && [ -r "$OYG_PROC_ASOUND_PCM" ]; then
        _pcm_src=$OYG_PROC_ASOUND_PCM
    elif [ -r /proc/asound/pcm ]; then
        _pcm_src=/proc/asound/pcm
    else
        _pcm_src=
    fi
}

mod_mic_list_capture_nodes() {
    # Both sources are kept in variables, not files: status calls this too
    # and must not write.
    found_dynamic=0
    # Source 1: device nodes in /dev/snd ending in 'c'
    _mic_devs=
    if [ -d /dev/snd ]; then
        _mic_devs=$(for n in /dev/snd/pcmC*c; do [ -e "$n" ] && printf '%s\n' "$n"; done)
    fi

    # Source 2: /proc/asound/pcm — lines look like:
    #   00-00: ... : playback 1 : capture 1
    # A node is a capture node iff its line has "capture" in the INFO
    # column after the second ':' and the PCM info contains the device
    # card+device numbers we can map to a node path. The numeric field
    # is zero-padded ("00-10") but /dev/snd uses the unpadded form
    # ("pcmC0D10c"), so we strip leading zeros before composing the path.
    _mod_mic_pcm_src
    _mic_proc=$(_mod_mic_pcm_scan mic)
    # Loopbacks are never listed, also when /dev/snd is the only source left.
    _mic_loop=$(_mod_mic_pcm_scan loop)

    # Cross-check: keep a node only if it appears in BOTH sources.
    # If one source is empty (e.g. dev box with no /dev/snd), use the
    # other source alone. If both are empty but there was something to
    # scan, the TV has no built-in mic: print nothing.
    if [ -n "$_mic_loop" ] && [ -n "$_mic_devs" ]; then
        _mic_keep=
        for n in $_mic_devs; do
            case " $(printf '%s' "$_mic_loop" | tr '\n' ' ') " in
                *" $n "*) ;;
                *) _mic_keep="$_mic_keep $n" ;;
            esac
        done
        _mic_devs=$(printf '%s\n' $_mic_keep)
        [ -n "$_mic_keep" ] || _mic_devs=
    fi
    if [ -n "$_mic_devs" ] && [ -n "$_mic_proc" ]; then
        # Both: intersection, dynamic wins. Node paths have no spaces.
        for n in $_mic_devs; do
            if printf '%s\n' "$_mic_proc" | grep -Fxq -- "$n"; then
                printf '%s\n' "$n"
                found_dynamic=1
            fi
        done
    elif [ -n "$_mic_devs" ]; then
        printf '%s\n' "$_mic_devs"
        found_dynamic=1
    elif [ -n "$_mic_proc" ]; then
        printf '%s\n' "$_mic_proc"
        found_dynamic=1
    elif [ -d /dev/snd ] || [ -n "$_pcm_src" ]; then
        found_dynamic=1
    else
        # Fallback list, only used when nothing is enumerable on the box.
        # This is the device's known capture-node list (excluding loopbacks).
        cat <<'EOF'
/dev/snd/pcmC0D11c
/dev/snd/pcmC0D12c
/dev/snd/pcmC0D13c
/dev/snd/pcmC1D0c
EOF
    fi

    [ "$found_dynamic" = "1" ]
}

# mod_mic_node_to_alsa <node-path>
#   Map /dev/snd/pcmC<card>D<dev>c  ->  hw:<card>,<dev>
#   Echoes the ALSA device string. Echoes nothing if the input doesn't
#   match the expected PCM node pattern.
mod_mic_node_to_alsa() {
    n=$1
    case "$n" in
        /dev/snd/pcmC[0-9]*D[0-9]*c)
            base=$(basename "$n")
            # pcmC0D10c -> card=0 dev=10
            card=$(printf '%s' "$base" | sed -nE 's/^pcmC([0-9]+)D([0-9]+)c$/\1/p')
            dev=$(printf  '%s' "$base" | sed -nE 's/^pcmC([0-9]+)D([0-9]+)c$/\2/p')
            if [ -n "$card" ] && [ -n "$dev" ]; then
                printf 'hw:%s,%s\n' "$card" "$dev"
                return 0
            fi
            ;;
    esac
    return 1
}

# mod_mic_is_bound <node-path>
#   Echo "1" if /proc/self/mounts shows <node> currently bind-mounted
#   to /dev/null. Echo "0" otherwise. Never empty.
mod_mic_is_bound() {
    n=$1
    # NOTE: do NOT grep for the literal "/dev/null" — a bind mount of /dev/null
    # is recorded as root="/null", mountpoint=<node>, fstype=devtmpfs,
    # source=devtmpfs, so that grep never matched and every re-apply stacked
    # another bind mount. Detect a bind by asking whether <node> is a MOUNT
    # POINT at all: field 2 in /proc/mounts, field 5 in /proc/self/mountinfo.
    if [ -r /proc/self/mountinfo ] && \
        awk -v t="$n" '$5 == t { f = 1 } END { exit !f }' /proc/self/mountinfo 2>/dev/null; then
        printf '1\n'
        return 0
    fi
    if [ -r /proc/mounts ] && \
        awk -v t="$n" '$2 == t { f = 1 } END { exit !f }' /proc/mounts 2>/dev/null; then
        printf '1\n'
        return 0
    fi
    printf '0\n'
    return 0
}

# mod_mic_node_mode <node-path>
#   Echo the current mode of <node> as an octal string ("660" etc.),
#   or "" if stat fails.
mod_mic_node_mode() {
    n=$1
    [ -e "$n" ] || return 0
    stat -c '%a' "$n" 2>/dev/null || stat -f '%Lp' "$n" 2>/dev/null || true
}

mod_mic_harden() {
    require_root
    ensure_dirs

    nodes=$(mod_mic_list_capture_nodes)
    if [ -z "$nodes" ]; then
        print_status N/A "$MIC_NONE"
        return 0
    fi

    bound_count=0
    rc=0
    for n in $nodes; do
        # Reject anything that is NOT a capture node (ends in 'c'). The
        # dynamic enumeration already enforces this, but defense-in-depth:
        # playback nodes and internal audio loopbacks must never be touched.
        case "$n" in
            */pcmC0D10c|*/pcmC0D14c)
                warn "mic: skipping internal audio loopback $n"
                continue
                ;;
            /dev/snd/pcmC[0-9]*D[0-9]*c) ;;
            *)
                err "mic: refusing to touch non-capture node $n"
                rc=1
                continue
                ;;
        esac

        base=$(basename "$n")

        if [ ! -e "$n" ]; then
            # In dry-run on a dev box without /dev/snd, the fallback list
            # is still enumerated. Print the planned actions so the
            # operator can see exactly what would happen on the device.
            # In a real run, treat a missing node as a soft skip — the
            # device may legitimately not have every node enumerated by
            # /proc/asound/pcm at this instant.
            if [ "$OYG_DRY_RUN" = "1" ]; then
                printf 'DRY-RUN: chmod 000 %s\n' "$n"
                printf 'DRY-RUN: mount --bind /dev/null %s\n' "$n"
                printf '[dry-run] mic: %s not present here; planned: chmod 000 + mount --bind /dev/null\n' "$n"
            else
                warn "mic: $n missing — skipping (node absent on this system)"
            fi
            continue
        fi

        already=$(mod_mic_is_bound "$n")
        if [ "$already" = "1" ]; then
            ok "mic: $n already bind-mounted to /dev/null (idempotent)"
            state_put "mic.node.${base}.bound" "1"
            bound_count=$((bound_count + 1))
            continue
        fi

        # Record the original mode once, and only while the node is not
        # bound: through a bind, stat reads /dev/null's 666.
        orig=$(state_get "mic.node.${base}.mode.orig")
        if [ -z "$orig" ]; then
            orig=$(mod_mic_node_mode "$n")
            [ -z "$orig" ] && orig="660"
            state_put "mic.node.${base}.mode.orig" "$orig"
        fi

        # chmod 000 first — a process holding an open fd cannot bypass
        # the bind-mount, but stripping world+group perms is a cheap,
        # independent belt-and-braces on top of the bind.
        if run chmod 000 "$n" 2>/dev/null; then
            ok "mic: chmod 000 $n (was $orig)"
        else
            warn "mic: chmod 000 on $n denied (will still bind-mount)"
        fi

        if run mount --bind /dev/null "$n" 2>/dev/null; then
            ok "mic: mount --bind /dev/null $n (capture neutralised)"
            state_put "mic.node.${base}.bound" "1"
            bound_count=$((bound_count + 1))
        else
            err "mic: mount --bind /dev/null $n failed"
            state_drop "mic.node.${base}.bound"
            rc=1
        fi
    done

    if [ "$bound_count" -gt 0 ]; then
        state_put "mic.applied" "1"
    fi

    # Loopbacks an older version bound (it took every capture device but
    # two): give them back now, not at the next restart (#17).
    _mod_mic_pcm_src
    for n in $(_mod_mic_pcm_scan loop); do
        base=$(basename "$n")
        [ -n "$(state_get "mic.node.${base}.bound")$(state_get "mic.node.${base}.mode.orig")" ] || continue
        _mod_mic_release "$n" || rc=1
        if [ "$OYG_DRY_RUN" = "1" ]; then
            ok "mic: would release $n — it carries the TV's own sound, not the room"
        elif [ "$(mod_mic_is_bound "$n")" != "1" ]; then
            ok "mic: released $n — it carries the TV's own sound, not the room"
        fi
    done

    return $rc
}

# _mod_mic_release <node> — undo our bind and chmod on <node> and drop its
# state. Returns 1 when umount or chmod failed. A node still bound keeps
# its state for the next try.
_mod_mic_release() {
    n=$1
    base=$(basename "$n")
    _rel_rc=0
    bound=$(state_get "mic.node.${base}.bound")
    orig=$(state_get "mic.node.${base}.mode.orig")

    if [ "$bound" = "1" ]; then
        # Verify it is OURS — i.e. we recorded binding it. The
        # /proc/self/mounts check is belt-and-braces; we never
        # umount something we didn't mount.
        if mod_mic_is_bound "$n" | grep -q '^1$'; then
            if run umount "$n" 2>/dev/null; then
                ok "mic: umounted $n"
            else
                warn "mic: could not umount $n — manual cleanup required"
                _rel_rc=1
            fi
        else
            ok "mic: $n already unbound"
        fi
    fi
    # Still bound: a chmod now would land on /dev/null. Keep the state
    # for the next restore.
    if [ "$OYG_DRY_RUN" != "1" ] && [ "$(mod_mic_is_bound "$n")" = "1" ]; then
        return $_rel_rc
    fi
    state_drop "mic.node.${base}.bound"

    if [ -n "$orig" ] && [ "$orig" != "0" ] && [ -e "$n" ]; then
        if oyg_chmod_back "$n" "$orig"; then
            ok "mic: $n mode is $orig"
        else
            warn "mic: could not restore mode on $n to $orig"
            _rel_rc=1
        fi
    fi
    state_drop "mic.node.${base}.mode.orig"
    return $_rel_rc
}

mod_mic_restore() {
    require_root

    # The nodes present now plus every node harden recorded, so a node that
    # is missing from /proc/asound right now is still restored.
    nodes=$( { mod_mic_list_capture_nodes
               awk -F= '$1 ~ /^mic\.node\..*\.(bound|mode\.orig)$/ {
                   k = $1; sub(/^mic\.node\./, "", k); sub(/\.(bound|mode\.orig)$/, "", k)
                   print "/dev/snd/" k }' "$OYG_STATE" 2>/dev/null; } | sort -u)
    rc=0

    for n in $nodes; do
        _mod_mic_release "$n" || rc=1
    done

    # Also tolerate old amixer state keys from previous installs. The old
    # mic.sh stored keys like mic.Capture.prev / mic.numid628.prev. We
    # do not re-run amixer (it's pointless on this device), but we drop
    # the stale keys so the state file stays clean and status doesn't
    # echo PARTIAL off them.
    for k in mic.applied \
             mic.Capture.prev mic.Capture.noperm \
             mic.Mic.prev mic.Mic.noperm \
             mic.numid628.prev mic.numid628.noperm; do
        state_drop "$k"
    done

    state_drop "mic.applied"
    return $rc
}

# Status helper: for one node, decide OK / FAIL / N/A.
# Prints nothing; sets the variables `mic_node_state` and `mic_node_detail`.
mod_mic_check_one() {
    n=$1
    alsa=$(mod_mic_node_to_alsa "$n")
    base=$(basename "$n")

    if [ "$OYG_DRY_RUN" = "1" ]; then
        bound=$(state_get "mic.node.${base}.bound")
        if [ "$bound" = "1" ]; then
            mic_node_state=OK
            mic_node_detail="mic: $n bind-mounted to /dev/null (dry-run)"
        else
            mic_node_state=N/A
            mic_node_detail="mic: $n not bound (dry-run)"
        fi
        return
    fi

    # Real check: bound-to-/dev/null right now?
    if mod_mic_is_bound "$n" | grep -q '^1$'; then
        # Active verification: try arecord. If arecord is missing, skip
        # the active test but still mark OK (the bind itself is the
        # guarantee).
        if have arecord && [ -n "$alsa" ]; then
            out=$(arecord -D "$alsa" -f S16_LE -r 16000 -c 1 -d 1 -t raw 2>/dev/null)
            rc_a=$?
            bytes=$(printf '%s' "$out" | wc -c | tr -d ' ')
            if [ "$bytes" = "0" ] || [ "$rc_a" != "0" ]; then
                mic_node_state=OK
                mic_node_detail="mic: $alsa ($n) bound, arecord produced 0 bytes / rc=$rc_a"
            else
                mic_node_state=FAIL
                mic_node_detail="mic: $alsa ($n) bound BUT arecord produced $bytes bytes — re-apply required"
            fi
        else
            if have arecord; then
                mic_node_state=OK
                mic_node_detail="mic: $n bind-mounted to /dev/null (no ALSA device string derivable)"
            else
                mic_node_state=OK
                mic_node_detail="mic: $n bind-mounted to /dev/null (arecord missing — active check skipped)"
            fi
        fi
        return
    fi

    mic_node_state=FAIL
    mic_node_detail="mic: $n NOT bound to /dev/null — capture still live"
}

mod_mic_status() {
    nodes=$(mod_mic_list_capture_nodes)
    if [ -z "$nodes" ]; then
        print_status N/A "$MIC_NONE"
        return
    fi
    applied=$(state_get "mic.applied")
    [ "$applied" = "1" ] || {
        print_status N/A "mic: not hardened"
        return
    }

    any_fail=0
    any_ok=0
    arecord_warn=0
    for n in $nodes; do
        mod_mic_check_one "$n"
        print_status "$mic_node_state" "$mic_node_detail"
        case "$mic_node_state" in
            OK)   any_ok=1 ;;
            FAIL) any_fail=1 ;;
        esac
    done

    # Operator-visible warning when arecord is missing — the check
    # above falls back to "bind present implies OK", which is honest
    # but weaker than the active test.
    if ! have arecord; then
        warn "mic: arecord not installed — active verification skipped; status reflects bind-mount state only"
    fi

    [ "$any_fail" = "1" ] && return 1
    return 0
}
