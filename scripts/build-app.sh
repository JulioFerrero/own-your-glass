#!/bin/sh
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO=$(CDPATH= cd -- "$HERE/.." && pwd)
SRC=${1:-$REPO/app}
DIST=${2:-$REPO/dist}

die() { echo "build-app: $*" >&2; exit 1; }

[ -f "$SRC/appinfo.json" ] || die "no appinfo.json in $SRC"
json() { sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$SRC/appinfo.json" | head -1; }
ID=$(json id)
VER=$(json version)
[ -n "$ID" ] || die "appinfo.json has no id"
[ -n "$VER" ] || VER=0.0.0

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Without it macOS tar adds AppleDouble members (._name), which end up in the
# installed app and confuse the webOS app manager.
COPYFILE_DISABLE=1
export COPYFILE_DISABLE

PAYLOAD="$WORK/data/usr/palm/applications/$ID"
mkdir -p "$PAYLOAD"
cp -R "$SRC"/. "$PAYLOAD"/

TOOLKIT="$PAYLOAD/toolkit"
mkdir -p "$TOOLKIT"
for d in modules scripts lib etc; do
    [ -d "$REPO/$d" ] && cp -R "$REPO/$d" "$TOOLKIT"/
done
for f in oyg install.sh uninstall.sh LICENSE NOTICE README.md; do
    [ -f "$REPO/$f" ] && cp "$REPO/$f" "$TOOLKIT"/
done
find "$TOOLKIT" -name '._*' -delete 2>/dev/null
find "$TOOLKIT" -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null
echo "bundled toolkit: $(find "$TOOLKIT" -type f | wc -l | tr -d ' ') files"

# The TV installs without it, but the webosbrew store's checker reads the app
# id from here, as ares-package writes it.
mkdir -p "$WORK/data/usr/palm/packages/$ID"
printf '{\n  "id": "%s",\n  "version": "%s",\n  "app": "%s",\n  "services": []\n}\n' \
    "$ID" "$VER" "$ID" > "$WORK/data/usr/palm/packages/$ID/packageinfo.json"

# Member names without a leading ./ (usr/palm/..., control): the webosbrew
# store opens them by exact name.
( cd "$WORK/data" && tar czf "$WORK/data.tar.gz" usr )

# The store's checker flags a package without Installed-Size and the two
# webOS-* fields as assembled by hand.
SIZE=$(find "$WORK/data" -type f -exec cat {} + | wc -c | tr -d ' ')
mkdir -p "$WORK/control"
cat > "$WORK/control/control" <<EOF
Package: $ID
Version: $VER
Section: misc
Priority: optional
Architecture: all
Installed-Size: $SIZE
Maintainer: own-your-glass
Description: own-your-glass control panel
webOS-Package-Format-Version: 2
webOS-Packager-Version: own-your-glass build-app.sh
EOF
( cd "$WORK/control" && tar czf "$WORK/control.tar.gz" control )

printf '2.0\n' > "$WORK/debian-binary"

# macOS /usr/bin/ar cannot build an ipk: it treats the archive as a Mach-O
# library, adds a __.SYMDEF SORTED member and the rest become unreadable.
mkdir -p "$DIST"
OUT="$DIST/$ID-$VER.ipk"
rm -f "$OUT"

python3 - "$OUT" "$WORK/debian-binary" "$WORK/control.tar.gz" "$WORK/data.tar.gz" <<'PYEOF'
import os, sys
out, members = sys.argv[1], sys.argv[2:]
with open(out, "wb") as fh:
    fh.write(b"!<arch>\n")
    for path in members:
        data = open(path, "rb").read()
        name = os.path.basename(path)
        if len(name) > 15:
            raise SystemExit("app: member name too long for ar: %s" % name)
        # name, mtime, uid, gid, mode, size. No "/" after the name (Debian
        # style): the store opens members by exact name.
        hdr = "%-16s%-12s%-6s%-6s%-8s%-10s`\n" % (name, "0", "0", "0", "100644", len(data))
        fh.write(hdr.encode("ascii"))
        fh.write(data)
        if len(data) % 2:
            fh.write(b"\n")
PYEOF

# macOS ar cannot read it back either: check it here.
python3 - "$OUT" <<'PYEOF'
import sys
data = open(sys.argv[1], "rb").read()
assert data[:8] == b"!<arch>\n", "bad ar magic"
off, names = 8, []
while off + 60 <= len(data):
    hdr = data[off:off + 60]
    name = hdr[0:16].decode().strip().rstrip("/")
    size = int(hdr[48:58].decode().strip())
    names.append((name, size))
    off += 60 + size + (size % 2)
print("members:", ", ".join("%s(%d)" % n for n in names))
PYEOF

SHA=$(shasum -a 256 "$OUT" | awk '{print $1}')

# Launchers and stores install from releases/latest/download/<appId>.manifest.json:
# its name and the fields id, version, ipkUrl and ipkHash.sha256 must not change.
REPO_URL=https://github.com/${OYG_REPO:-JulioFerrero/own-your-glass}
python3 - "$SRC/appinfo.json" "$DIST/$ID.manifest.json" "$REPO_URL" "$(basename "$OUT")" "$SHA" <<'PYEOF'
import json, sys
appinfo, out, repo, ipk, sha = sys.argv[1:]
info = json.load(open(appinfo))
manifest = {
    "id": info["id"],
    "version": info["version"],
    "type": info["type"],
    "title": info["title"],
    "appDescription": "Hardens a rooted LG webOS TV: microphones, screen capture, ads, telemetry and ACR.",
    "iconUri": "https://raw.githubusercontent.com/%s/main/app/largeIcon.png" % repo.split("github.com/")[1],
    "sourceUrl": repo,
    "rootRequired": True,
    "ipkUrl": "%s/releases/download/v%s/%s" % (repo, info["version"], ipk),
    "ipkHash": {"sha256": sha},
}
with open(out, "w") as fh:
    json.dump(manifest, fh, indent=2)
    fh.write("\n")
PYEOF

echo "built:  $OUT"
echo "size:   $(wc -c < "$OUT" | tr -d ' ') bytes"
echo "sha256: $SHA"
echo "appId:  $ID"
echo "manifest: $DIST/$ID.manifest.json"
