#!/bin/zsh
# widestart.sh: a stand-in Unity editor (875 wide at least) and a plain window are both on the laptop as Window Tiler
# starts. The one in use should have the screen and the other be minimised, whichever it is. Restarts Window Tiler
# twice. Other windows are minimised meanwhile, then restored, except a real editor's: click its Dock icon.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A
source ./hubsafe.sh
bundle() { # name, id
    mkdir -p $A/$1.app/Contents/MacOS; cp bin/testapp $A/$1.app/Contents/MacOS/$1
    /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $2" -c "Add :CFBundleExecutable string $1" \
      -c "Add :CFBundleName string $1" -c "Add :CFBundlePackageType string APPL" $A/$1.app/Contents/Info.plist >/dev/null
}
others=($(window-tiler list-windows --all --format '%{window-id} %{window-layout}' | awk '$2!="floating"{print $1}'))
showing=($(./bin/wins | awk '$3==1{print $1}')); others=(${others:*showing})
stop() { for n in 1 2; do echo quit >> $A/c$n; done; sleep 0.7; pkill -f "$A/"; rm -f $A/c?(N) $A/l?(N) }
finish() { stop; (( $#others )) && ./bin/unmin $others; rm -rf $A }
trap finish EXIT
for w in $others; do window-tiler macos-native-minimize --window-id $w; done; sleep 1.5
bundle tedit1 com.unity3d.UnityEditor5.x; bundle tplain2 local.tplain2
start() { a=($A/*$1.app); ($a/Contents/MacOS/${a:t:r} $A/c$1 $A/l$1 >/dev/null 2>&1 &); for i in {1..100}; do grep -q ^ready $A/l$1 2>/dev/null && break; sleep 0.1; done }
show() { echo "-- $1"; ./bin/wins | awk '$3==1 && /tedit|tplain/{print "   ",$1": "$4,$5,$6,$7,$8}' | sort }
try() { # the app opened first, the one opened last (in use), what should happen
    pkill -x WindowTiler; sleep 1
    start $1; start $2; for n in $1 $2; do (( n == 1 )) && echo "open minw=875 minh=328" >> $A/c1 || echo open >> $A/c2; sleep 1; done
    show "before it starts"; open "/Applications/Window Tiler.app"; sleep 6; show "$3"; stop; sleep 1
}
try 2 1 "the editor in use: it alone, filling the screen"
try 1 2 "the plain one in use: it alone, filling the screen"
