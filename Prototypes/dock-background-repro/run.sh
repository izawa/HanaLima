#!/bin/bash
# Which leftovers make macOS say that an app that quit is still running? See README.md.
#   ./run.sh            the cases that raise no system notification
#   ./run.sh --all      also the ones that add a background item (macOS shows a notification)
#   ./run.sh --quiet    no Dock icons (LSUIElement); only the LaunchServices record is checked
#   ./run.sh --hold     wait for Return before cleaning up, to look at the Dock
#   CASES="none mre smrelay" ./run.sh --quiet   only these cases (see README.md)
#   ./run.sh --build    only build bin/probe, for Macs without the command line tools
# Apple Silicon, macOS 13 or later.
set -u
cd "$(dirname "$0")"; HERE=$(pwd)
CASES="${CASES:-none child running idle socket}"; QUIET=false; HOLD=0
for a in "$@"; do case $a in
    --all) CASES="$CASES managed mapp mre smappservice smrelay" ;;
    --quiet) QUIET=true ;;
    --hold) HOLD=1 ;;
    --build) rm -f bin/probe; CASES="" ;;
    *) sed -n '2,9p' "$0"; exit 2 ;;
esac; done

if [ ! -x bin/probe ] || { [ Probe.swift -nt bin/probe ] && xcrun -f swiftc >/dev/null 2>&1; }; then
    mkdir -p bin
    swiftc -O -target arm64-apple-macos13.0 -o bin/probe Probe.swift || exit 1
fi
[ -n "$CASES" ] || exit 0

DIR=$(mktemp -d /tmp/dockprobe.XXXXXX) || exit 1   # short: a socket path has at most 104 bytes
PREFIX="org.izawa.$(basename "$DIR")"; GUI="gui/$(id -u)"   # mktemp made the name unique
managed_plist() { echo "$HOME/Library/LaunchAgents/$PREFIX.$1.job.plist"; }

REMOVED=0
remove_work() { # only what this run made
    [ $REMOVED = 0 ] || return; REMOVED=1
    for c in $CASES; do case $c in
        none) ;;
        child) pid=$(awk '$1=="pid"{print $2}' "$DIR/child.result" 2>/dev/null)
            [ -n "$pid" ] && [ "$(ps -o command= -p "$pid")" = "/bin/sleep 120" ] && kill "$pid" ;;
        sm*) launchctl bootout "$GUI/$PREFIX.$c.target" 2>/dev/null; [ -d "$(app "$c")" ] && open -g -n -W "$(app "$c")" --args --unregister ;;
        *) launchctl bootout "$GUI/$PREFIX.$c.job" 2>/dev/null ;;
    esac; done
    for c in $CASES; do rm -f "$(managed_plist $c)"; done
}
cleanup() {
    trap - EXIT INT TERM
    pkill -f "$DIR/DockProbe-" && sleep 1   # interrupted before the apps quit
    remove_work
    left=$(launchctl list | grep -cF "$PREFIX")
    if [ "$left" = 0 ]; then rm -rf "$DIR"; else echo "Could not remove $left job(s) named $PREFIX.*; files left in $DIR"; fi
}
trap cleanup EXIT; trap 'exit 130' INT TERM

plist() { # case, program, extra keys
    cat <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>Label</key><string>$PREFIX.$1.job</string>$2$3</dict></plist>
P
}
program() { local s=""; for w in "$@"; do s="$s<string>$w</string>"; done; echo "<key>ProgramArguments</key><array>$s</array>"; }
socket() { echo "<key>Sockets</key><dict><key>L</key><dict><key>SockPathName</key><string>$DIR/$1.sock</string></dict></dict>"; }
app() { echo "$DIR/DockProbe-$1.app"; }
job_field() { launchctl print "$GUI/$PREFIX.$1.job" 2>/dev/null | awk -v k="$2" '$1==k && $2=="=" {print $3; exit}'; }
record() { # the LaunchServices entry of this run's app: entries start with "NN) "
    lsappinfo list 2>/dev/null | awk -v id="bundleID=\"$PREFIX.$1\"" \
        '/^ *[0-9]+\) /{if (hit) printf "%s", e; e=""; hit=0} {e=e $0 "\n"} index($0,id){hit=1} END{if (hit) printf "%s", e}'
}
shown() { record "$1" | grep -q 'exited-with-subordinates' && echo yes || echo no; }

for c in $CASES; do
    b=$(app "$c"); mkdir -p "$b/Contents/MacOS"; cp bin/probe "$b/Contents/MacOS/DockProbe-$c"
    job="$DIR/$c.plist"
    case $c in
        running) plist "$c" "$(program /bin/sleep 120)" "<key>RunAtLoad</key><true/>" > "$job" ;;
        idle) plist "$c" "$(program /usr/bin/true)" "" > "$job" ;;
        socket) plist "$c" "$(program /usr/bin/true)" "$(socket "$c")" > "$job" ;;
        m*) plist "$c" "$(program /usr/bin/true)" "$(socket "$c")" > "$job"; src="$job"; job="$(managed_plist $c)"
            case $c in *app*) ;; *) cp "$src" "$job" ;; esac ;;
        sm*) mkdir -p "$b/Contents/Library/LaunchAgents"
            plist "$c" "<key>BundleProgram</key><string>Contents/MacOS/DockProbe-$c</string>$(if [ $c = smrelay ]; then program "DockProbe-$c" --relay "$(managed_plist $c)" "$PREFIX.$c.target"; else program "DockProbe-$c" --noop; fi)$([ $c = smrelay ] && echo "<key>RunAtLoad</key><true/>")" "$(socket "$c")" \
                > "$b/Contents/Library/LaunchAgents/$PREFIX.$c.job.plist" ;;
    esac
    # The app registers $job itself, except for smappservice, whose plist is in the bundle.
    cat > "$b/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>$PREFIX.$c</string><key>CFBundleName</key><string>DockProbe-$c</string>
<key>CFBundleExecutable</key><string>DockProbe-$c</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><$QUIET/><key>ProbeCase</key><string>$c</string><key>ProbeDir</key><string>$DIR</string><key>ProbeSrc</key><string>$DIR/$c.plist</string><key>ProbePlist</key><string>$job</string></dict></plist>
P
    codesign --force --sign "${SIGN_IDENTITY:--}" "$b" 2>/dev/null
done


for c in $CASES; do [ $c = smrelay ] && plist "$c" "$(program /usr/bin/true)" "$(socket "$c.t")" | sed "s/$c\.job/$c.target/" > "$(managed_plist $c)"; done
for c in $CASES; do open -g "$(app "$c")"; done
for _ in $(seq 30); do sleep 0.5; pgrep -f "$DIR/DockProbe-" >/dev/null || break; done
sleep 5

for c in $CASES; do [ $c != smrelay ] || launchctl print "$GUI/$PREFIX.$c.target" >/dev/null 2>&1 || echo "failed: not loaded" > "$DIR/smrelay.result"; done
echo "macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)), $(csrutil status 2>/dev/null | sed 's/System Integrity Protection status: /SIP /'), quiet=$QUIET"
for c in $CASES; do
    if [ "$c" = child ]; then pid=$(awk '$1=="pid"{print $2}' "$DIR/child.result" 2>/dev/null); runs=-
    else pid=$(job_field "$c" pid); runs=$(job_field "$c" runs); fi
    jobs=$(record "$c" | grep -q "loadedJobs.*$PREFIX\.$c\.job" && echo yes || echo no)
    eval "row_$c=\"$(printf '%-13s %-22s %-8s %-5s %-6s %-6s' "$c" "$(cut -c1-22 "$DIR/$c.result" 2>/dev/null | tr -d '"$`')" "${pid:--}" "${runs:--}" "$(shown "$c")" "$jobs")\""
done
if [ $HOLD = 1 ]; then echo "Look at the Dock for DockProbe-* now, then press Return."; read -r _; fi
remove_work; sleep 2
printf '%-13s %-22s %-8s %-5s %-6s %-6s %s\n' case made process runs kept byjob "kept after removal"
for c in $CASES; do eval "printf '%s %s\n' \"\$row_$c\" \"$(shown "$c")\""; done
