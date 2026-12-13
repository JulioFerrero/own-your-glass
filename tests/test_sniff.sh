# sniff.py's parsers run in python3 on crafted frames: no socket, no TV.
# A capture runs main() with a fake socket that hands out the frames.

T_PY=$(command -v python3 2>/dev/null)

# _sniff 'python': the snippet runs with sniff (the module), the frame
# builders below, show(*frames) and capture(*frames).
_sniff() {
    [ -n "$T_PY" ] || skip "needs python3"
    cat >"$T_TMP/sniff_t.py" <<'EOF'
import importlib.util, io, struct, sys, textwrap, types

spec = importlib.util.spec_from_file_location("sniff", sys.argv[1])
sniff = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sniff)
sniff.now_hms = lambda: "12:00:00"

MAC = b"\xaa\xbb\xcc\xdd\xee\x01"
PEER = b"\x11\x22\x33\x44\x55\x66"
WEB = bytes([93, 184, 216, 34])


def eth(body, vlan=False):
    tag = struct.pack(">HH", sniff.ETH_P_VLAN, 5) if vlan else b""
    return PEER + MAC + tag + struct.pack(">H", sniff.ETH_P_IP) + body


def ipv4(proto, body):
    return struct.pack(">BBHHHBBH4s4s", 0x45, 0, 20 + len(body), 1, 0, 64, proto, 0,
                       bytes([192, 168, 1, 9]), WEB) + body


def udp(dport, data):
    return ipv4(sniff.PROTO_UDP, struct.pack(">HHHH", 40000, dport, 8 + len(data), 0) + data)


def tcp(dport, flags, data=b""):
    return ipv4(sniff.PROTO_TCP, struct.pack(">HHIIBBHHH", 40000, dport, 1, 0, 5 << 4, flags, 1000, 0, 0) + data)


def dnsq(name):
    q = b"".join(bytes([len(p)]) + p.encode() for p in name.split(".")) + b"\0"
    return struct.pack(">HHHHHH", 7, 0x0100, 1, 0, 0, 0) + q + struct.pack(">HH", 1, 1)


def hello(sni):
    sn = sni.encode()
    ext = struct.pack(">HHHBH", 0, len(sn) + 5, len(sn) + 3, 0, len(sn)) + sn
    body = (b"\x03\x03" + b"R" * 32 + b"\x00" + struct.pack(">H", 2) + b"\x13\x01" + b"\x01\x00" +
            struct.pack(">H", len(ext)) + ext)
    hs = b"\x01" + len(body).to_bytes(3, "big") + body
    return b"\x16\x03\x01" + struct.pack(">H", len(hs)) + hs


# A record that claims 38 bytes and holds them, so the ClientHello ends
# exactly at the session-id length byte.
HELLO_CUT_AT_43 = b"\x16\x03\x01\x00\x26\x01" + b"\x00" * 37

WANT = {"dns": True, "sni": True, "syn": True, "blocked": True, "firehose": False}


def show(*frames):
    out, counts = io.StringIO(), sniff.Counts()
    for f in frames:
        sniff.handle_frame(f, 0.0, MAC, WANT, sniff.DEFAULT_EXCLUDE_PORTS, counts, out, None)
    sys.stdout.write(out.getvalue())


class FakeSocket:
    def __init__(self, frames):
        self.frames = list(frames)

    def getsockname(self):
        return ("eth0", sniff.ETH_P_ALL, 0, 1, MAC)

    def recvfrom(self, _size):
        if not self.frames:
            raise KeyboardInterrupt
        return self.frames.pop(0), None


def capture(*frames):
    sniff.setup_socket = lambda _iface: FakeSocket(frames)
    sniff.select = types.SimpleNamespace(select=lambda r, _w, _x, _t: (r, [], []))
    sys.argv = ["sniff", "-i", "eth0", "--quiet"]
    sniff.main()


exec(textwrap.dedent(sys.argv[2]))
EOF
    "$T_PY" -I -B "$T_TMP/sniff_t.py" "$OYG_SRC/scripts/sniff.py" "$1"
}

test_vlan_tagged_frames_are_read_past_the_tag() {
    [ -n "$T_PY" ] || skip "needs python3"
    out=$(_sniff '
        show(eth(udp(53, dnsq("vlan.example")), vlan=True),
             eth(tcp(443, sniff.TCP_SYN), vlan=True),
             eth(tcp(443, 0x18, hello("ads.lg.com")), vlan=True))
    ' 2>&1) || fail "$out"
    assert_eq "$out" "12:00:00  OUT  DNS   -> query vlan.example (type A)
12:00:00  OUT  TCP   -> 93.184.216.34:443 (SYN)
12:00:00  OUT  TLS   sni=ads.lg.com -> 93.184.216.34:443"
}

test_untagged_frames_still_read_the_same() {
    [ -n "$T_PY" ] || skip "needs python3"
    out=$(_sniff '
        show(eth(udp(53, dnsq("plain.example"))),
             eth(tcp(443, 0x18, hello("ads.lg.com"))))
    ' 2>&1) || fail "$out"
    assert_eq "$out" "12:00:00  OUT  DNS   -> query plain.example (type A)
12:00:00  OUT  TLS   sni=ads.lg.com -> 93.184.216.34:443"
}

test_a_clienthello_cut_at_43_bytes_has_no_sni() {
    [ -n "$T_PY" ] || skip "needs python3"
    out=$(_sniff 'print(sniff.parse_tls_sni(HELLO_CUT_AT_43))' 2>&1) || fail "$out"
    assert_eq "$out" "None"
}

test_a_cut_clienthello_does_not_end_the_capture() {
    [ -n "$T_PY" ] || skip "needs python3"
    out=$(_sniff '
        capture(eth(tcp(443, 0x18, HELLO_CUT_AT_43)), eth(udp(53, dnsq("next.example"))))
    ' 2>&1) || fail "$out"
    assert_contains "$out" "DNS   -> query next.example (type A)"
    assert_contains "$out" "packets=2 out=2 in=0"
}

test_a_packet_a_parser_chokes_on_is_skipped() {
    [ -n "$T_PY" ] || skip "needs python3"
    out=$(_sniff '
        def choke(_payload):
            raise struct.error("unpack requires a buffer")
        sniff.parse_tls_sni = choke
        capture(eth(tcp(443, 0x18, hello("ads.lg.com"))), eth(udp(53, dnsq("next.example"))))
    ' 2>&1) || fail "$out"
    assert_contains "$out" "DNS   -> query next.example (type A)"
    assert_contains "$out" "parse_skip=1"
}
