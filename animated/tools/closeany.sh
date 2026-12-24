#!/bin/zsh
# closeany.sh [shot.png]: an app's last window closed other than by its red button, a tab's × or ⌘W (here the app closes it
# just after a key press, as from a menu): the app should quit. One that closes by itself, with no press, shouldn't quit
# the app. An app that refuses to quit should have its Dock icon flash red after 3 s, and be forced to after 20 s as it
# has no window. A pinned one (the first) should leave the Dock too. One that quits leaving
# something it started running keeps its icon, which should flash too. The key is
# F13, which does nothing; leave the keyboard and mouse alone, as a press of yours counts too. Takes about a minute.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; shot=$1
for n in tany1 tany2 tany3 tany4; do
    mkdir -p $A/$n.app/Contents/MacOS; cp bin/testapp $A/$n.app/Contents/MacOS/$n
    /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string local.$n" -c "Add :CFBundleExecutable string $n" \
      -c "Add :CFBundleName string $n" -c "Add :CFBundlePackageType string APPL" $A/$n.app/Contents/Info.plist >/dev/null
    open -n -g $A/$n.app --args $A/c$n $A/l$n
done
trap 'pkill -9 -f "$A/"; rm -rf $A' EXIT
do_() { echo "$2" >> $A/c$1 }
id() { grep '^open' $A/l$1 | awk '{print $2}' | tail -1 }
state() { pgrep -f "$A/$1.app/Contents/MacOS" >/dev/null && echo running || echo quit }
press() { ./bin/click key 105 }
# Whether a red flash (a Window Tiler window at the Dock's level, bigger than a badge) shows over the app's icon within $2 s.
flashes() { local end=$((SECONDS + $2)); while (( SECONDS < end )); do
        x=$(./bin/dockicon $1 | awk '{print $1; exit}')
        [ -n "$x" ] && ./bin/badges | awk -v x=$x '$4>30 && x>=$1 && x<=$1+$3 {f=1} END{exit !f}' && { echo "flashed red"; return }
        sleep 0.1; done; echo "no flash" }
sleep 16 # an app that has only just started is left alone
for n in tany1 tany2 tany3; do do_ $n open; sleep 1; done
./bin/dockpin tany1; sleep 5; do_ tany2 "close $(id tany2)"; sleep 5
print -r -- "-- closed by itself, no press: $(state tany2) (should be running)"
press; do_ tany1 "close $(id tany1)"; sleep 5
print -r -- "-- last window closed another way: $(state tany1), its pinned icon $(sleep 3; ./bin/dockicon tany1 >/dev/null && echo there || echo gone) (should be quit, gone)"
do_ tany3 refusequit; press; do_ tany3 "close $(id tany3)"; sleep 3
print -r -- "-- one that refuses to quit: $(flashes tany3 6), $(state tany3) (should be flashed red, running)"
[ -n "$shot" ] && { sleep 0.1; screencapture -x $shot }
sleep 2; do_ tany4 "child 16"; sleep 0.5; do_ tany4 quit; sleep 1
print -r -- "-- one that has quit with something it started still running: $(state tany4), icon $(./bin/dockicon tany4 >/dev/null && echo there || echo gone), $(flashes tany4 11)"
for i in {1..20}; do [ $(state tany3) = quit ] && break; sleep 1; done
print -r -- "-- the one that refused, 20 s after it was asked: $(state tany3) (should be quit)"
