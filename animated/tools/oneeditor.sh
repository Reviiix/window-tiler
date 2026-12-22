#!/bin/zsh
# oneeditor.sh: Unity editors on a screen too narrow for two side by side (the laptop), with stand-ins (copies of the test
# app with Unity's bundle id, 875 wide at least). Only one should show at a time: the one just opened or restored fills
# the screen with a red outline and everything else is minimised, straight away, not after lying over the other. One
# editor opened beside a plain window should just share (the other way round, see giveway.sh). Other windows are minimised meanwhile, then restored, except a real
# editor's: click its Dock icon.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A
# (The last editor to go takes a hidden Unity Hub with it, so not with the Hub open and no real editor.)
pgrep -f "Unity Hub.app/Contents/MacOS/Unity Hub$" >/dev/null && ! pgrep -f "Unity.app/Contents/MacOS/Unity" >/dev/null && { echo "close Unity Hub first"; exit 1 }
bundle() { # name, id
    mkdir -p $A/$1.app/Contents/MacOS; cp bin/testapp $A/$1.app/Contents/MacOS/$1
    /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $2" -c "Add :CFBundleExecutable string $1" \
      -c "Add :CFBundleName string $1" -c "Add :CFBundlePackageType string APPL" $A/$1.app/Contents/Info.plist >/dev/null
}
others=($(window-tiler list-windows --all --format '%{window-id} %{window-layout}' | awk '$2!="floating"{print $1}'))
showing=($(./bin/wins | awk '$3==1{print $1}')); others=(${others:*showing})
finish() { for n in 1 2 3; do echo quit >> $A/c$n; done; sleep 0.5; pkill -f "$A/"; (( $#others )) && ./bin/unmin $others; rm -rf $A }
trap finish EXIT
for w in $others; do window-tiler macos-native-minimize --window-id $w; done; sleep 1.5
bundle tedit1 com.unity3d.UnityEditor5.x; bundle tedit2 com.unity3d.UnityEditor5.x; bundle tplain3 local.tplain
for n in 1 2 3; do a=($A/*$n.app); ($a/Contents/MacOS/${a:t:r} $A/c$n $A/l$n >/dev/null 2>&1 &); done; sleep 1.5
do_() { echo "$2" >> $A/c$1 }
id() { grep '^open' $A/l$1 | awk '{print $2; exit}' }
outline() { ./bin/wins floating | grep -q Window_Tiler && echo "red outline" || echo "no outline" }
show() { echo "-- $1 ($(outline))"; ./bin/wins | awk '$3==1 && /tedit|tplain/{print "   ",$1": "$4,$5,$6,$7,$8}' | sort }
do_ 3 open; sleep 2; do_ 1 "open minw=875 minh=328"; sleep 2; show "an editor opened beside a plain window: side by side, no outline"
./bin/trackall 1500 4 > $A/trace & sleep 0.2
do_ 2 "open minw=875 minh=328"; sleep 1.1; show "a second editor: it fills the screen ($(id 2) once opened), red outline"; wait %+ 2>/dev/null
echo "   the second editor's frames: $(grep " $(id 2) " $A/trace | awk '{print $4","$5" "$6"x"$7}' | sed -n '1p;$p' | tr '\n' ' ')"
sleep 2; do_ 1 "unmin $(id 1)"; sleep 1.1; show "the first restored: it fills the screen ($(id 1)), red outline"
sleep 2.5; do_ 3 "unmin $(id 3)"; sleep 1.9; show "the plain one restored: it has the screen, no outline"
