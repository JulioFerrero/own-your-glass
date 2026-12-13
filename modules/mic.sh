OYG_MOD_MIC=1

# amixer cannot close the capture path here: the driver answers "Operation
# not permitted" (F8). Each capture PCM node gets /dev/null bound over it.

MIC_NONE="mic: no built-in microphone (no capture device; the remote's mic is the voice module's)"

# Capture devices whose /proc/asound/pcm name matches (any case) carry the
# TV's own sound: binding one silences Bluetooth headphones or the soundbar
# (#1, #17). webOS 11 card 1 has SpeakerFeedback, MixerCapture,
# SoundEngineCapture and BluetoothCapture next to "WoV PDM Mic"; webOS 10
# calls the soundbar one MARS WOWCAST.
MIC_LOOPBACK_NAMES='feedback|mixer|soundengine|bluetooth|wowcast|loopback'

# Only where neither /dev/snd nor /proc/asound/pcm exists to scan.
MIC_KNOWN_NODES='/dev/snd/pcmC0D11c
/dev/snd/pcmC0D12c
/dev/snd/pcmC0D13c
/dev/snd/pcmC1D0c'

_mod_mic_pcm_src() {
    if [ -n "${OYG_PROC_ASOUND_PCM:-}" ] && [ -r "$OYG_PROC_ASOUND_PCM" ]; then
        _pcm_src=$OYG_PROC_ASOUND_PCM
    elif [ -r /proc/asound/pcm ]; then
        _pcm_src=/proc/asound/pcm
    else
        _pcm_src=
    fi
}

# _mod_mic_pcm_scan mic|loop — the capture nodes in $_pcm_src that are
# microphones, or that carry the TV's own sound.
_mod_mic_pcm_scan() {
    [ -n "$_pcm_src" ] || return 0
    awk -F': ' -v want="$1" -v loop="$MIC_LOOPBACK_NAMES" '
        /^ *[0-9]+-[0-9]+:/ {
            split($1, hd, "-");
            card = hd[1] + 0; dev = hd[2] + 0;
            rest = $0; sub(/^[^:]*:[^:]*: /, "", rest);
            if (rest !~ /capture/) next;
            # Card 0 by number, as webOS 11 names its devices only lg115x.N:
            # dev 10 is the Bluetooth audio source, dev 14 the WOWCAST soundbar.
            is_loop = (card == 0 && (dev == 10 || dev == 14)) \
                || tolower($2 " " $3) ~ loop;
            if ((want == "loop") == is_loop) printf "/dev/snd/pcmC%dD%dc\n", card, dev;
        }
    ' "$_pcm_src" 2>/dev/null
}

_mod_mic_listed() {
    printf '%s\n' "$2" | grep -Fxq -- "$1"
}

# Status calls this too: it must not write any file.
mod_mic_list_capture_nodes() {
    _mod_mic_pcm_src
    _mic_proc=$(_mod_mic_pcm_scan mic)
    _mic_loop=$(_mod_mic_pcm_scan loop)
    _mic_devs=
    if [ -d /dev/snd ]; then
        for n in /dev/snd/pcmC*c; do
            [ -e "$n" ] || continue
            _mod_mic_listed "$n" "$_mic_loop" || _mic_devs="$_mic_devs $n"
        done
    fi

    if [ -n "$_mic_devs" ] && [ -n "$_mic_proc" ]; then
        for n in $_mic_devs; do
            _mod_mic_listed "$n" "$_mic_proc" && printf '%s\n' "$n"
        done
    elif [ -n "$_mic_devs" ]; then
        printf '%s\n' $_mic_devs
    elif [ -n "$_mic_proc" ]; then
        printf '%s\n' "$_mic_proc"
    elif [ ! -d /dev/snd ] && [ -z "$_pcm_src" ]; then
        printf '%s\n' "$MIC_KNOWN_NODES"
    fi
    return 0
}

_mod_mic_alsa() {
    printf '%s\n' "${1##*/}" | sed -nE 's/^pcmC([0-9]+)D([0-9]+)c$/hw:\1,\2/p'
}

_mod_mic_release() {
    oyg_unbind_null mic "$1" "mic.node.${1##*/}.mode.orig" "mic.node.${1##*/}.bound"
}

mod_mic_harden() {
    require_root
    ensure_dirs
    nodes=$(mod_mic_list_capture_nodes)
    if [ -z "$nodes" ]; then
        print_status N/A "$MIC_NONE"
        return 0
    fi

    rc=0
    bound=0
    for n in $nodes; do
        case $n in
            */pcmC0D10c | */pcmC0D14c)
                warn "mic: skipping internal audio loopback $n"
                continue ;;
            /dev/snd/pcmC[0-9]*D[0-9]*c) ;;
            *)
                err "mic: refusing to touch non-capture node $n"
                rc=1
                continue ;;
        esac
        base=${n##*/}
        oyg_bind_null mic "$n" "mic.node.${base}.mode.orig" "mic.node.${base}.bound" 660
        case $? in
            0) bound=$((bound + 1)) ;;
            1) rc=1 ;;
        esac
    done
    [ "$bound" -gt 0 ] && state_put mic.applied 1

    # An older version bound loopbacks too: give them back now, not at the
    # next restart (#17).
    _mod_mic_pcm_src
    for n in $(_mod_mic_pcm_scan loop); do
        base=${n##*/}
        [ -n "$(state_get "mic.node.${base}.bound")$(state_get "mic.node.${base}.mode.orig")" ] || continue
        _mod_mic_release "$n" || rc=1
        if oyg_dry; then
            ok "mic: would release $n — it carries the TV's own sound, not the room"
        elif ! oyg_mounted "$n"; then
            ok "mic: released $n — it carries the TV's own sound, not the room"
        fi
    done
    return $rc
}

mod_mic_restore() {
    require_root
    rc=0
    # Also every node in the state: one missing from /proc/asound right now
    # is still restored.
    nodes=$( { mod_mic_list_capture_nodes
               awk -F= '$1 ~ /^mic\.node\..*\.(bound|mode\.orig)$/ {
                   k = $1; sub(/^mic\.node\./, "", k); sub(/\.(bound|mode\.orig)$/, "", k)
                   print "/dev/snd/" k }' "$OYG_STATE" 2>/dev/null; } | sort -u)
    for n in $nodes; do
        _mod_mic_release "$n" || rc=1
    done
    # The amixer keys of versions before the bind.
    for k in mic.applied \
             mic.Capture.prev mic.Capture.noperm \
             mic.Mic.prev mic.Mic.noperm \
             mic.numid628.prev mic.numid628.noperm; do
        state_drop "$k"
    done
    return $rc
}

# _mod_mic_check <node> — prints the node's status line; returns 1 on FAIL.
_mod_mic_check() {
    if oyg_dry; then
        if [ "$(state_get "mic.node.${1##*/}.bound")" = "1" ]; then
            print_status OK "mic: $1 bind-mounted to /dev/null (dry-run)"
        else
            print_status N/A "mic: $1 not bound (dry-run)"
        fi
        return 0
    fi
    if ! oyg_mounted "$1"; then
        print_status FAIL "mic: $1 NOT bound to /dev/null — capture still live"
        return 1
    fi
    if ! have arecord; then
        print_status OK "mic: $1 bind-mounted to /dev/null (arecord missing — active check skipped)"
        return 0
    fi
    _m_alsa=$(_mod_mic_alsa "$1")
    if [ -z "$_m_alsa" ]; then
        print_status OK "mic: $1 bind-mounted to /dev/null (no ALSA device string derivable)"
        return 0
    fi
    # wc counts from the pipe: $(...) drops NULs, and silence is all NULs.
    _m_out=$( { { arecord -D "$_m_alsa" -f S16_LE -r 16000 -c 1 -d 1 -t raw 2>/dev/null
                  echo "rc=$?" >&3; } | wc -c; } 3>&1 )
    _m_rc=$(printf '%s\n' "$_m_out" | sed -n 's/^rc=//p')
    _m_bytes=$(printf '%s\n' "$_m_out" | sed '/^rc=/d; s/ //g')
    if [ "$_m_bytes" = "0" ] || [ "$_m_rc" != "0" ]; then
        print_status OK "mic: $_m_alsa ($1) bound, arecord produced 0 bytes / rc=$_m_rc"
        return 0
    fi
    print_status FAIL "mic: $_m_alsa ($1) bound BUT arecord produced $_m_bytes bytes — re-apply required"
    return 1
}

mod_mic_status() {
    nodes=$(mod_mic_list_capture_nodes)
    if [ -z "$nodes" ]; then
        print_status N/A "$MIC_NONE"
        return
    fi
    if [ "$(state_get mic.applied)" != "1" ]; then
        print_status N/A "mic: not hardened"
        return
    fi

    any_fail=0
    for n in $nodes; do
        _mod_mic_check "$n" || any_fail=1
    done
    have arecord \
        || warn "mic: arecord not installed — active verification skipped; status reflects bind-mount state only"
    [ "$any_fail" = "0" ]
}
