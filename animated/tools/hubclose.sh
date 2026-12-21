#!/bin/zsh
# hubclose.sh [monitor=3] [plain|behind|back|hub]: a test app whose red button hides the whole app, as Unity Hub's
# does, and which refuses to quit, so it can be watched afterwards. What the app saw is printed.
#   plain:  it should be hidden, and asked to quit.
#   behind: the same with another app in front, and busy, as the red button is pressed.
#   back:   the app is brought forward again 50 ms after it hides (a press that started bringing it forward and
#           finished late, with a Unity editor busy): it should still be asked to quit.
#   hub:    the same, as a Unity Hub (a copy in a bundle with the Hub's id). With a Unity editor open, the Hub is left
#           running, and should be hidden again, staying hidden. Needs a Unity editor open.
cd ${0:A:h}; m=${1:-3}; mode=${2:-plain}; A=/tmp/tapp-$$; mkdir -p $A
exe=$A/thubz
if [[ $mode == hub ]]; then
  mkdir -p $A/thubz.app/Contents/MacOS; exe=$A/thubz.app/Contents/MacOS/thubz
  /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string com.unity3d.unityhub" -c "Add :CFBundleExecutable string thubz" \
    -c "Add :CFBundleName string thubz" -c "Add :CFBundlePackageType string APPL" $A/thubz.app/Contents/Info.plist >/dev/null
fi
cp bin/testapp $exe; ($exe $A/c $A/l >/dev/null 2>&1 &); sleep 1
echo refusequit >> $A/c; window-tiler focus-monitor $m 2>/dev/null
echo "open hideonclose=$([[ $mode == back || $mode == hub ]] && echo 3 || echo 2)" >> $A/c; sleep 3
w=$(grep '^open' $A/l | awk '{print $2}')
if [[ $mode == behind ]]; then
  cp bin/testapp $A/tfrontz; ($A/tfrontz $A/c2 $A/l2 >/dev/null 2>&1 &); sleep 1; echo "open w=300 h=200" >> $A/c2; sleep 2
fi
b=($(./bin/closebutton $w))
# The app in front is busy as the red button is pressed (a Unity editor importing).
[[ $mode == behind ]] && { echo "busy 2500" >> $A/c2; sleep 0.1; }
./bin/click $b[1] $b[2]; sleep 4
print -r -- "-- red button on $w ($mode): what the app saw"
grep -E '^(hidden|shown|refused quit)' $A/l | sed 's/^/    /'
print -r -- "    hidden at the end: $(lsappinfo info $(lsappinfo find pid=$(pgrep -f "$exe")) | grep -q '(hidden)' && echo yes || echo no)"
echo quit >> $A/c; echo quit >> $A/c2 2>/dev/null; sleep 0.5; pkill -f "$exe"; pkill -f "$A/tfrontz"; rm -rf $A
