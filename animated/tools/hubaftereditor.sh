#!/bin/zsh
# hubaftereditor.sh [shown]: a stand-in Unity Hub, hidden with no window showing, and a stand-in Unity editor (copies of the test
# app with their bundle ids). The editor quits by itself, not by its red button (⌘Q, File > Exit). The Hub should be
# quit after it. With "shown", the Hub has a window showing instead, and should be left running. Run with no real
# Unity Hub or editor open.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A
pgrep -f "Unity Hub.app/Contents/MacOS/Unity Hub$|Unity.app/Contents/MacOS/Unity" >/dev/null && { echo "close the real Unity Hub and editors first"; exit 1 }
bundle() { # name, id
    mkdir -p $A/$1.app/Contents/MacOS; cp bin/testapp $A/$1.app/Contents/MacOS/$1
    /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $2" -c "Add :CFBundleExecutable string $1" \
      -c "Add :CFBundleName string $1" -c "Add :CFBundlePackageType string APPL" $A/$1.app/Contents/Info.plist >/dev/null
}
bundle thubq com.unity3d.unityhub; bundle teditq com.unity3d.UnityEditor5.x
($A/thubq.app/Contents/MacOS/thubq $A/hc $A/hl >/dev/null 2>&1 &); ($A/teditq.app/Contents/MacOS/teditq $A/ec $A/el >/dev/null 2>&1 &); sleep 1.5
echo open >> $A/ec; sleep 2
if [[ $1 == shown ]]; then echo open >> $A/hc; sleep 2.5; state=showing; expect=yes
else osascript -e 'tell application "System Events" to set visible of (first process whose unix id is '$(pgrep -f thubq.app)') to false'; sleep 1; state=hidden; expect=no; fi
echo "-- Hub $state, editor open: Hub running? $(pgrep -f thubq.app >/dev/null && echo yes || echo no)  (should be yes)"
echo quit >> $A/ec; sleep 3
echo "-- editor quit by itself: Hub running? $(pgrep -f thubq.app >/dev/null && echo yes || echo no)  (should be $expect)"
pkill -f "$A/thubq"; pkill -f "$A/teditq"; rm -rf $A
