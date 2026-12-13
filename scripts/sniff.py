#!/usr/bin/env python3
# tcpdump, libpcap and netfilter are missing on the TV; AF_PACKET from the
# stdlib works on its kernel.

import argparse
import os
import select
import signal
import socket
import struct
import sys
import time

PROG = "sniff"

DLT_EN10MB = 1
PCAP_MAGIC = 0xA1B2C3D4
ETH_P_ALL = 0x0003
ETH_P_IP = 0x0800
ETH_P_IP6 = 0x86DD
ETH_P_VLAN = 0x8100
PROTO_TCP = 6
PROTO_UDP = 17
TCP_FIN = 0x01
TCP_SYN = 0x02
TCP_RST = 0x04
TCP_ACK = 0x10

DEFAULT_EXCLUDE_PORTS = {22, 9998}
CATEGORIES = ("dns", "sni", "syn", "blocked")

# /etc/hosts blocks names with 0.0.0.0 and ::1, so traffic to these is a
# blocked name winning against the resolver.
SINKHOLE = {4: b"\x00" * 4, 6: b"\x00" * 15 + b"\x01"}

DNS_QTYPE = {1: "A", 2: "NS", 5: "CNAME", 15: "MX",
             16: "TXT", 28: "AAAA", 33: "SRV", 65: "HTTPS"}

HELP_EPILOG = """\
examples:
  sniff.sh --seconds 30                              # 30 s of live text
  sniff.sh --pcap /tmp/tv.pcap --seconds 60          # 60 s into a pcap file
  sniff.sh --dns --sni --quiet --seconds 5           # quiet: only DNS + SNI
  sniff.sh --all --seconds 10                        # full firehose
  sniff.sh --exclude-port 443 --exclude-port 80 ...  # ignore common ports

SNI names HTTPS destinations even though the payload is encrypted — that
is the only place the destination hostname appears in cleartext for TLS.
"""


def now_hms():
    return time.strftime("%H:%M:%S", time.localtime())


def event(out, direction, tag, text):
    out.write("%s  %-3s  %-5s %s\n" % (now_hms(), direction, tag, text))
    out.flush()


def format_ip(family, b):
    if family == 4:
        return ".".join(str(x) for x in b)
    return ":".join("%04x" % int.from_bytes(b[i:i + 2], "big") for i in range(0, 16, 2))


def parse_dns_name(payload, off):
    labels = []
    cur = off
    end = None
    while cur < len(payload):
        ln = payload[cur]
        if ln == 0:
            cur += 1
            end = cur
            break
        if (ln & 0xC0) == 0xC0:
            if cur + 1 >= len(payload):
                return None, cur + 2
            ptr = ((ln & 0x3F) << 8) | payload[cur + 1]
            if ptr >= cur:
                return None, cur + 2
            sub, _ = parse_dns_name(payload, ptr)
            if sub is None:
                return None, cur + 2
            labels.append(sub)
            cur += 2
            end = cur
            break
        if cur + 1 + ln > len(payload):
            return None, len(payload)
        labels.append(payload[cur + 1:cur + 1 + ln].decode("ascii", errors="replace"))
        cur += 1 + ln
    if end is None:
        return None, cur
    name = ".".join(labels)
    if name.endswith("."):
        name = name[:-1]
    return name, end


def parse_dns_query(payload):
    if len(payload) < 12:
        return None
    flags, qdcount = struct.unpack_from(">HH", payload, 2)
    if qdcount < 1 or (flags >> 15) & 1:
        return None
    name, off = parse_dns_name(payload, 12)
    if name is None or off + 4 > len(payload):
        return None
    return name, struct.unpack_from(">H", payload, off)[0]


def parse_tls_sni(payload):
    if len(payload) < 9 or payload[0] != 0x16 or payload[1] != 0x03 or payload[2] not in (1, 2, 3, 4):
        return None
    rec_len = struct.unpack_from(">H", payload, 3)[0]
    if 5 + rec_len > len(payload) or payload[5] != 0x01:
        return None
    p = 9 + 2 + 32
    if p + 1 > len(payload):
        return None
    p += 1 + payload[p]
    if p + 2 > len(payload):
        return None
    p += 2 + struct.unpack_from(">H", payload, p)[0]
    if p + 1 > len(payload):
        return None
    p += 1 + payload[p]
    if p + 2 > len(payload):
        return None
    ext_end = min(p + 2 + struct.unpack_from(">H", payload, p)[0], len(payload))
    p += 2
    while p + 4 <= ext_end:
        ext_type, ext_len = struct.unpack_from(">HH", payload, p)
        body, body_end = p + 4, p + 4 + ext_len
        if body_end > ext_end:
            return None
        if ext_type == 0:
            if body + 5 > body_end:
                return None
            name_type = payload[body + 2]
            name_len = struct.unpack_from(">H", payload, body + 3)[0]
            name_start = body + 5
            if name_start + name_len > body_end:
                return None
            if name_type == 0:
                return payload[name_start:name_start + name_len].decode("ascii", errors="replace")
        p = body_end
    return None


def parse_l3(frame):
    if len(frame) < 18:
        return None
    etype = struct.unpack_from(">H", frame, 12)[0]
    off = 14
    if etype == ETH_P_VLAN:
        etype = struct.unpack_from(">H", frame, 16)[0]
        off = 18
    if etype == ETH_P_IP:
        return parse_ipv4(frame, off)
    if etype == ETH_P_IP6:
        return parse_ipv6(frame, off)
    return None


def parse_ipv4(frame, off):
    if off + 20 > len(frame):
        return None
    ihl = (frame[off] & 0x0F) * 4
    if ihl < 20 or off + ihl > len(frame):
        return None
    flags_frag = struct.unpack_from(">H", frame, off + 6)[0]
    return {
        "family": 4, "proto": frame[off + 9], "dst": frame[off + 16:off + 20],
        "payload_off": off + ihl, "frag_off": flags_frag & 0x1FFF, "mf": (flags_frag >> 13) & 0x1,
    }


def parse_ipv6(frame, off):
    if off + 40 > len(frame):
        return None
    return {
        "family": 6, "proto": frame[off + 6], "dst": frame[off + 24:off + 40],
        "payload_off": off + 40, "frag_off": 0, "mf": 0,
    }


def parse_udp(payload):
    if len(payload) < 8:
        return None
    return struct.unpack_from(">HHH", payload, 0)


def parse_tcp(payload):
    if len(payload) < 20:
        return None
    sport, dport = struct.unpack_from(">HH", payload, 0)
    return sport, dport, (payload[12] >> 4) * 4, payload[13]


def ports(proto, payload):
    if proto == PROTO_UDP:
        udp = parse_udp(payload)
        return udp and udp[:2]
    if proto == PROTO_TCP:
        tcp = parse_tcp(payload)
        return tcp and tcp[:2]
    return None


def tcp_tag(flags):
    if flags & TCP_SYN:
        return "SYN-ACK" if flags & TCP_ACK else "SYN"
    if flags & TCP_FIN:
        return "FIN"
    if flags & TCP_RST:
        return "RST"
    return "TCP"


def direction_for(frame, my_mac):
    if len(frame) < 12 or my_mac is None:
        return None
    if frame[6:12] == my_mac:
        return "OUT"
    if frame[0:6] == my_mac:
        return "IN"
    return None


def port_excluded(sport, dport, excluded):
    return sport in excluded or dport in excluded


def open_pcap(path):
    f = open(path, "wb", buffering=0)
    f.write(struct.pack("<IHHiIII", PCAP_MAGIC, 2, 4, 0, 0, 65535, DLT_EN10MB))
    return f


def pcap_record(ts, data):
    sec = int(ts)
    usec = int((ts - sec) * 1_000_000)
    return struct.pack("<IIII", sec, usec, len(data), len(data)) + data


class Counts:
    __slots__ = ("total", "dns", "sni", "syn", "blocked",
                 "fragments", "parse_skip", "out", "in_")

    def __init__(self):
        for name in self.__slots__:
            setattr(self, name, 0)


def handle_frame(frame, ts, my_mac, want, excluded, counts, out, pcap_fh):
    if pcap_fh is not None:
        pcap_fh.write(pcap_record(ts, frame))

    direction = direction_for(frame, my_mac)
    if direction is None:
        counts.parse_skip += 1
        return
    l3 = parse_l3(frame)
    if l3 is None:
        counts.parse_skip += 1
        return
    if l3["frag_off"] or l3["mf"]:
        counts.fragments += 1
        return

    counts.total += 1
    if direction == "OUT":
        counts.out += 1
    else:
        counts.in_ += 1

    dst_ip = format_ip(l3["family"], l3["dst"])
    proto = l3["proto"]
    payload = frame[l3["payload_off"]:]

    if l3["dst"] == SINKHOLE[l3["family"]]:
        if want["blocked"]:
            counts.blocked += 1
            sport_dport = ports(proto, payload)
            port = " sport=%d dport=%d" % sport_dport if sport_dport else ""
            event(out, direction, "BLOCKED->",
                  "a blocked domain resolved to the sinkhole (%s%s)" % (dst_ip, port))
        return

    if proto == PROTO_UDP:
        udp = parse_udp(payload)
        if udp is None:
            return
        sport, dport, ulen = udp
        if port_excluded(sport, dport, excluded) or 53 not in (sport, dport) or not want["dns"]:
            return
        query = parse_dns_query(payload[8:ulen])
        if query is not None:
            name, qtype = query
            counts.dns += 1
            event(out, direction, "DNS", "-> query %s (type %s)" % (name, DNS_QTYPE.get(qtype, str(qtype))))
        return

    if proto != PROTO_TCP:
        return
    tcp = parse_tcp(payload)
    if tcp is None:
        return
    sport, dport, data_off, flags = tcp
    if port_excluded(sport, dport, excluded):
        return
    if want["firehose"]:
        event(out, direction, "TCP", "%s -> %s:%d" % (tcp_tag(flags), dst_ip, dport))
        return
    if flags & TCP_SYN and not flags & TCP_ACK and want["syn"]:
        counts.syn += 1
        event(out, direction, "TCP", "-> %s:%d (SYN)" % (dst_ip, dport))
        return
    if want["sni"] and 20 <= data_off <= len(payload):
        sni = parse_tls_sni(payload[data_off:])
        if sni:
            counts.sni += 1
            event(out, direction, "TLS", "sni=%s -> %s:%d" % (sni, dst_ip, dport))


def setup_socket(iface):
    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(ETH_P_ALL))
    s.bind((iface, 0))
    s.setblocking(False)
    return s


def get_my_mac(s):
    name = s.getsockname()
    if len(name) >= 5 and isinstance(name[4], (bytes, bytearray)) and len(name[4]) == 6:
        return bytes(name[4])
    return None


def print_summary(out, counts, iface, pcap_path):
    parts = [
        "",
        "summary: iface=%s packets=%d out=%d in=%d" % (
            iface, counts.total, counts.out, counts.in_),
        "  dns=%d sni=%d syn=%d blocked=%d fragments=%d parse_skip=%d" % (
            counts.dns, counts.sni, counts.syn, counts.blocked,
            counts.fragments, counts.parse_skip),
    ]
    if pcap_path:
        parts.append("  pcap written to %s" % pcap_path)
    out.write("\n".join(parts) + "\n")


def parse_args():
    p = argparse.ArgumentParser(
        prog=PROG, add_help=True,
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=HELP_EPILOG)
    p.add_argument("-i", "--iface", help="capture interface (default: auto)")
    p.add_argument("-d", "--seconds", type=int, default=0,
                   help="stop after N seconds (default: unbounded)")
    p.add_argument("--pcap", help="write libpcap-format capture to FILE")
    p.add_argument("--exclude-port", action="append", type=int, default=[],
                   help="exclude a port (repeatable). Default-excludes TCP 22 + 9998.")
    p.add_argument("--dns", action="store_true", help="show DNS queries")
    p.add_argument("--sni", action="store_true", help="show TLS SNI from ClientHello")
    p.add_argument("--tcp", action="store_true", help="show TCP SYN attempts")
    p.add_argument("--blocked", action="store_true", help="show sinkhole hits")
    p.add_argument("--all", action="store_true",
                   help="dump every packet (firehose; overwhelms ssh)")
    p.add_argument("-q", "--quiet", action="store_true",
                   help="suppress the banner")
    return p.parse_args()


def main():
    args = parse_args()

    iface = args.iface or os.environ.get("OYG_SNIFF_IFACE", "")
    if not iface:
        sys.stderr.write("sniff: no interface (pass -i IFACE)\n")
        sys.exit(2)

    excluded = DEFAULT_EXCLUDE_PORTS | set(args.exclude_port)
    picked = {"dns": args.dns, "sni": args.sni, "syn": args.tcp, "blocked": args.blocked}
    none_picked = not any(picked.values())
    want = {k: v or none_picked for k, v in picked.items()}
    want["firehose"] = args.all
    stop_after = max(args.seconds, 0)
    deadline = time.monotonic() + stop_after if stop_after else 0
    pcap_fh = open_pcap(args.pcap) if args.pcap else None
    out = sys.stdout

    if not args.quiet and pcap_fh is None:
        out.write("sniff: iface=%s exclude_ports=%s seconds=%s categories=%s\n" % (
            iface,
            ",".join(str(x) for x in sorted(excluded)),
            stop_after or "none",
            "all" if want["firehose"] else ",".join(k for k in CATEGORIES if want[k])))
        out.write("sniff: SNI names HTTPS destinations even though the payload is encrypted\n")
        out.flush()

    try:
        s = setup_socket(iface)
    except OSError as e:
        sys.stderr.write("sniff: bind(%s) failed: %s\n" % (iface, e))
        if pcap_fh:
            pcap_fh.close()
        sys.exit(2)
    my_mac = get_my_mac(s)
    counts = Counts()

    def stop(_signum, _frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGINT, stop)
    signal.signal(signal.SIGTERM, stop)

    try:
        while True:
            timeout = 1.0
            if deadline:
                remain = deadline - time.monotonic()
                if remain <= 0:
                    break
                timeout = min(remain, 1.0)
            try:
                ready, _, _ = select.select([s], [], [], timeout)
            except InterruptedError:
                break
            if not ready:
                continue
            try:
                frame, _ = s.recvfrom(65535)
            except BlockingIOError:
                continue
            try:
                handle_frame(frame, time.time(), my_mac, want, excluded, counts, out, pcap_fh)
            except (IndexError, struct.error):
                counts.parse_skip += 1
    except KeyboardInterrupt:
        pass
    finally:
        if pcap_fh:
            pcap_fh.close()

    print_summary(out, counts, iface, args.pcap)
    out.flush()


if __name__ == "__main__":
    main()
