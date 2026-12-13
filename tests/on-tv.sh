#!/bin/sh
# Runs the app's buttons on a TV with the exact commands the app runs.
#   OYG_TV=root@<tv-ip> sh tests/on-tv.sh install apply status reboot
# Steps run in order and stop at the first that fails:
#   install    build the app and install it through Homebrew Channel
#   <button>   apply check revert-all dns-on dns-off store-open store-close
#              home-clean home-stock restore-net
#   status     the fast status: every line that is not OK
#   reboot     reboot and wait for the boot hook (OYG_TV_SCREEN_OFF=1: screen off after)
# Logs, and a backup of the toolkit's state taken before the first step that
# changes the TV, go to $OYG_TV_LOGS (a new temp folder by default).
# Steps that change the TV refuse to run while a video app is on screen, or
# when the screen cannot be read, unless OYG_TV_FORCE=1.

set -u
case ${1:-} in
    "") sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 64 ;;
    -h | --help) sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 0 ;;
esac
REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TV=${OYG_TV:?set OYG_TV to the TV as ssh reaches it, like root@<tv-ip>}
APPID=org.ownyourglass.control
APPS=/media/developer/apps/usr/palm/applications
ROOT=/var/lib/own-your-glass
WORK=/tmp/oyg-on-tv

say() { printf '%s\n' "$*"; }
die() { printf 'on-tv: %s\n' "$*" >&2; exit 1; }

# BatchMode: a password prompt would hang the step.
tv() {
    ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 \
        -o ServerAliveCountMax=3 "$TV" "$@"
}

guard() {
    [ "${OYG_TV_FORCE:-0}" = "1" ] && return 0
    tv 'luna-send -n 1 -w 5000 -f luna://com.webos.service.tvpower/power/getPowerState "{}" </dev/null
        luna-send -n 1 -w 5000 -f luna://com.webos.applicationManager/getForegroundAppInfo "{}" </dev/null' \
        >"$LOGS/screen.json" 2>/dev/null
    grep -qE '"state": *"(Screen Off|Active Standby)"' "$LOGS/screen.json" && return 0
    app=$(sed -n 's/.*"appId": *"\([^"]*\)".*/\1/p' "$LOGS/screen.json")
    case $app in
        "") die "cannot tell what is on screen (OYG_TV_FORCE=1 runs anyway)" ;;
        com.webos.app.home | "$APPID") return 0 ;;
    esac
    die "$app is on screen and someone may be watching (OYG_TV_FORCE=1 runs anyway)"
}

backed=""
backup() {
    [ -z "$backed" ] || return 0
    tv 'cd / && p=$(ls -d '"${ROOT#/}"' var/lib/webosbrew/init.d 2>/dev/null); [ -z "$p" ] || tar czf - $p' \
        >"$LOGS/backup.tgz"
    rc=$?
    [ "$rc" = "0" ] || die "could not back up $ROOT (ssh exit $rc)"
    if [ ! -s "$LOGS/backup.tgz" ]; then
        say "backup: nothing on the TV to back up yet"
    elif tar tzf "$LOGS/backup.tgz" >/dev/null 2>&1; then
        say "backup: $LOGS/backup.tgz"
    else
        die "the backup of $ROOT is not a readable archive: $LOGS/backup.tgz"
    fi
    backed=1
}

# The page's cmdFor() run in node; the page code that needs a browser throws,
# after the functions are defined.
cmd_for() {
    node -e '
        var fs = require("fs"), vm = require("vm");
        var html = fs.readFileSync(process.argv[1], "utf8");
        var page = vm.createContext({ location: { search: "" } });
        try { vm.runInContext(html.match(/<script>([\s\S]*?)<\/script>/)[1], page); } catch (e) {}
        var cmd = page.cmdFor(process.argv[2], "$d");
        if (!cmd) process.exit(1);
        process.stdout.write(cmd);
    ' "$REPO/app/index.html" "$1"
}

# A ConnMan restart (Variant C) drops Wi-Fi for up to 30 s and the ssh session
# with it: the script runs under nohup and is polled. It is sent in its own ssh
# call, because "cat >f && sh f &" would put cat in the background too, reading
# nothing.
run_detached() {
    tv "mkdir -p $WORK && rm -f $WORK/$1.log && cat >$WORK/$1.sh && sh -n $WORK/$1.sh" <"$LOGS/$1.sh" ||
        die "could not send $1"
    pid=$(tv "nohup sh $WORK/$1.sh >$WORK/$1.log 2>&1 </dev/null & echo \$!")
    case $pid in
        "" | *[!0-9]*) die "could not start $1" ;;
    esac
    running=$1
    end=$(($(date +%s) + ${OYG_TV_TIMEOUT:-900}))
    while :; do
        state=$(tv "kill -0 $pid 2>/dev/null; alive=\$?
            if grep -q '^@@EXIT' $WORK/$1.log; then echo done
            elif [ \$alive = 0 ]; then echo running
            else echo gone; fi" 2>/dev/null)
        case $state in
            done) break ;;
            gone) running=""; die "$1 stopped on the TV without finishing; its log there: $WORK/$1.log" ;;
        esac
        [ "$(date +%s)" -lt "$end" ] || die "$1 still runs after ${OYG_TV_TIMEOUT:-900} s"
        sleep 5
    done
    running=""
    tv "cat $WORK/$1.log" >"$LOGS/$1.log" || die "could not read the log of $1 from the TV"
}

report() {
    rc=$(sed -n 's/^@@EXIT //p' "$LOGS/$1.log")
    say "$1: exit $rc, $(grep -c ' ERR ' "$LOGS/$1.log") ERR, $(grep -c ' WARN ' "$LOGS/$1.log") WARN"
    grep -E ' ERR |\|FAIL\|' "$LOGS/$1.log" | sed 's/^/    /'
    [ "$rc" = "0" ] || { say "    the TV keeps the run in $WORK"; return 1; }
}

button() {
    cmd=$(cmd_for "$1") || die "could not read the command of $1 from the app"
    [ "$1" = "check" ] || { guard && backup; }
    # The app's own way to find its folder. The subshell: Check again ends in exec.
    {
        printf 'for d in %s/%s /usr/palm/applications/%s; do [ -d "$d/toolkit" ] && break; done\n' \
            "$APPS" "$APPID" "$APPID"
        printf '( %s )\n' "$cmd"
        printf 'echo "@@EXIT $?"\n'
    } >"$LOGS/$1.sh"
    run_detached "$1"
    report "$1"
}

install_app() {
    guard && backup
    sh "$REPO/scripts/build-app.sh" >"$LOGS/build.log" 2>&1 || die "build failed: $LOGS/build.log"
    version=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$REPO/app/appinfo.json")
    ipk=$APPID-$version.ipk
    [ -f "$REPO/dist/$ipk" ] || die "the build left no dist/$ipk"
    sha=$(shasum -a 256 "$REPO/dist/$ipk" | awk '{ print $1 }')
    # The TV fetches the package from this computer, at the address it sees us on.
    me=$(tv 'echo ${SSH_CLIENT%% *}')
    [ -n "$me" ] || die "the TV did not say which address it sees this computer on"
    case $me in
        *:*) host="[$me]" ;;
        *) host=$me ;;
    esac
    port=${OYG_TV_PORT:-8765}
    python3 -m http.server "$port" --bind "$me" --directory "$REPO/dist" >"$LOGS/http.log" 2>&1 &
    server=$!
    sleep 1
    kill -0 "$server" 2>/dev/null || die "cannot serve on $host:$port: $LOGS/http.log"
    tv sh -s -- "http://$host:$port/$ipk" "$sha" "$APPID" >"$LOGS/install.log" 2>&1 <<'EOF'
out=/tmp/oyg-on-tv-install.$$
luna-send -w 180000 -n 100 -f luna://org.webosbrew.hbchannel.service/install \
    "{\"id\":\"$3\",\"ipkUrl\":\"$1\",\"ipkHash\":\"$2\",\"subscribe\":true}" </dev/null >"$out" 2>&1 &
ls=$!
n=0
while [ "$n" -lt 150 ] && kill -0 "$ls" 2>/dev/null; do
    grep -q '"finished"[[:space:]]*:[[:space:]]*true\|"errorText"' "$out" && break
    sleep 1
    n=$((n + 1))
done
kill "$ls" 2>/dev/null
cat "$out"
rm -f "$out"
EOF
    kill "$server" 2>/dev/null
    wait "$server" 2>/dev/null
    server=""
    if grep -q '"errorText"' "$LOGS/install.log" || ! grep -q '"finished"[[:space:]]*:[[:space:]]*true' "$LOGS/install.log"; then
        die "install failed: $LOGS/install.log"
    fi
    on_tv=$(tv "cat $APPS/$APPID/appinfo.json" | sed -n 's/.*"version": *"\([^"]*\)".*/\1/p')
    say "install: $ipk (the TV now has $on_tv)"
    [ "$on_tv" = "$version" ]
}

status() {
    tv "sh $ROOT/scripts/status-fast.sh" >"$LOGS/status.log" 2>&1
    rc=$?
    say "status: $(grep -c '|OK|' "$LOGS/status.log") OK, ssh exit $rc"
    grep -vE '\|(OK|HEADER)\|' "$LOGS/status.log" | sed 's/^/    /'
    [ "$rc" = "0" ] && grep -q '^[A-Z0-9_]*|[A-Z]*|' "$LOGS/status.log" &&
        ! grep -q '|FAIL|' "$LOGS/status.log"
}

screen_off() {
    n=0
    while [ "$n" -lt 6 ]; do
        tv 'luna-send -n 1 -w 5000 -f luna://com.webos.service.tvpower/power/turnOffScreen "{}" </dev/null >/dev/null
            luna-send -n 1 -w 5000 -f luna://com.webos.service.tvpower/power/getPowerState "{}" </dev/null' \
            2>/dev/null | grep -q '"state": *"Screen Off"' && return 0
        sleep 10
        n=$((n + 1))
    done
    say "reboot: the screen did not turn off"
}

# boot.log starts again at each boot: the run is this boot's once its first
# line has changed.
reboot_tv() {
    guard && backup
    before=$(tv "head -n 1 $ROOT/boot.log" 2>/dev/null)
    tv '(sleep 2; reboot) >/dev/null 2>&1 </dev/null &'
    sleep 30
    end=$(($(date +%s) + 600))
    until tv "[ \"\$(head -n 1 $ROOT/boot.log)\" != \"$before\" ] && grep -q 'boot-hook done' $ROOT/boot.log" 2>/dev/null; do
        [ "$(date +%s)" -lt "$end" ] || die "no finished boot hook 10 min after the reboot"
        sleep 5
    done
    tv "cat $ROOT/boot.log" >"$LOGS/boot.log"
    [ "${OYG_TV_SCREEN_OFF:-0}" = "1" ] && screen_off
    say "reboot: boot hook done, $(grep -c ' ERR ' "$LOGS/boot.log") ERR, $(grep -c ' WARN ' "$LOGS/boot.log") WARN"
    grep ' ERR ' "$LOGS/boot.log" | sed 's/^/    /'
    ! grep -q ' ERR ' "$LOGS/boot.log"
}

for step in "$@"; do
    case $step in
        install | status | reboot) ;;
        *)
            command -v node >/dev/null 2>&1 || die "needs node, to read the app's commands"
            cmd_for "$step" >/dev/null || die "no step or app button named $step (sh tests/on-tv.sh --help)" ;;
    esac
done
LOGS=${OYG_TV_LOGS:-$(mktemp -d "${TMPDIR:-/tmp}/oyg-on-tv.XXXXXX")}
mkdir -p "$LOGS" || exit 1
server="" running=""
trap '[ -z "$server" ] || kill "$server" 2>/dev/null
    [ -z "$running" ] || say "on-tv: $running goes on running on the TV; its log there: $WORK/$running.log" >&2' EXIT
trap 'exit 130' HUP INT TERM
tv true || die "cannot reach $TV over ssh"
say "logs: $LOGS"
for step in "$@"; do
    case $step in
        install) install_app ;;
        status) status ;;
        reboot) reboot_tv ;;
        *) button "$step" ;;
    esac || die "$step failed; logs in $LOGS"
done
tv "rm -rf $WORK"
say "done: $*"
