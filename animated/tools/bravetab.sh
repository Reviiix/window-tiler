#!/bin/zsh
# bravetab.sh [app="Brave Business"]: closing a Brave window by its tabs. Uses a throwaway copy of that Brave with a
# temporary profile (yours isn't touched). The × of one of two tabs, or of the only tab of one of two windows, should
# leave it running; the × of the last window's only tab, or ⌘W there, should quit it, unless one of its web apps (a
# stand-in here) is open: then once that quits. ⌘W is only pressed with the test Brave in front.
cd ${0:A:h}; app=${1:-Brave Business}; A=$(mktemp -d /private/tmp/bravetab-XXXX)
brave() { open -n "/Applications/$app.app" --args --user-data-dir=$A/p --no-first-run --no-default-browser-check --use-mock-keychain "$@"; }
pid() { pgrep -f -- "MacOS/Brave Browser --user-data-dir=$A/p" | head -1; }
windows() { local p=$(pid); [ -n "$p" ] && window-tiler list-windows --all --format '%{app-pid} %{window-id}' | awk -v p=$p '$1==p {print $2}'; }
state() { [ -n "$(pid)" ] && echo running || echo quit; }
count() { windows | grep -c . }
await() { for i in {1..40}; do [ "$(count)" -ge $1 ] && break; sleep 0.25; done; sleep 1.5; }
pressX() { local b=($(./bin/closebutton $1 tab $2)); ./bin/click $b[1] $b[2]; }
# The only tab's ×, from the window's corner (a tab is 248 wide, starting 89 in), so that Brave's accessibility isn't
# woken up first and a slow first answer shows.
pressOnlyX() { local f=($(./bin/wins | awk -v w=$1 '$1==w {print $4, $5}')); ./bin/click $((f[1] + 318)) $((f[2] + 15)); }

brave about:blank; await 1; w=$(windows); pressOnlyX $w; sleep 2.5
print -r -- "-- × on the last window's only tab: $(state), $(count) windows left (should be quit, 0)"
[ -n "$(pid)" ] && kill $(pid) && sleep 1

brave about:blank about:blank; await 1; w=$(windows); tabs=$(./bin/closebutton $w tab 0); pressX $w 1; sleep 2
print -r -- "-- × on one of $tabs tabs: $(state), $(./bin/closebutton $w tab 0) tab left (should be 2, running, 1)"
brave --new-window about:blank; await 2; new=$(windows | grep -vx $w); pressX $new 1; sleep 2
print -r -- "-- × on the only tab of one of two windows: $(state), $(count) window (should be running, 1)"

W=$A/webapp.app; mkdir -p $W/Contents/MacOS "$A/p/-/Web Applications/_crx_test"; cp bin/testapp $W/Contents/MacOS/webapp
id=$(plutil -extract CFBundleIdentifier raw "/Applications/$app.app/Contents/Info.plist")
for kv in CFBundleIdentifier=$id.app.bravetabtest CFBundleExecutable=webapp CFBundleName=webapp CFBundlePackageType=APPL "CrAppModeUserDataDir=$A/p/-/Web Applications/_crx_test"; do
    defaults write $W/Contents/Info ${kv%%=*} -string "${kv#*=}"
done
open -n -g $W --args $A/c $A/l; sleep 1.5; pressX $w 1
# A red flash: a Window Tiler window at the Dock's level, bigger than a badge.
red="no flash"; for i in {1..25}; do ./bin/badges | awk '$4>30 {f=1} END{exit !f}' && { red="flashed red"; break }; sleep 0.1; done; sleep 1
print -r -- "-- × on the last window with a web app open: $(state), $(count) windows left, $red (should be running, 0, flashed red)"
echo quit >> $A/c; sleep 5
print -r -- "-- that web app quit too: $(state) (should be quit)"
[ -n "$(pid)" ] && kill $(pid) && sleep 1

brave about:blank; await 1; w=$(windows); window-tiler focus --window-id $w; sleep 1
if [ "$(window-tiler list-windows --focused --format '%{app-pid}')" = "$(pid)" ]; then
    ./bin/click key 13 cmd; sleep 2.5
    print -r -- "-- ⌘W on the last window's only tab: $(state), $(count) windows left (should be quit, 0)"
else print -r -- "-- ⌘W not tried: the test Brave wasn't in front"; fi
[ -n "$(pid)" ] && kill $(pid); pkill -f $W; sleep 1; rm -rf $A
