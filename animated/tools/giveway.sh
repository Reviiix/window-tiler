#!/bin/zsh
# giveway.sh [shots folder]: a window that won't go narrower than 875 (a stand-in Unity editor, then a plain app's) is
# open on the laptop and another one opens. The wide one should get a red outline where it is, then be minimised, and the
# other should have its room, without being squeezed in beside it first. An editor has to go straight away; another app's
# window the first time once it has refused its share. A window of its own app shouldn't send it away. Restored beside
# plain windows, the wide one should fill the screen with a red outline and they be minimised: nothing should ever be
# squeezed into what it leaves. Other windows are minimised meanwhile, then restored.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; shots=$1
source ./hubsafe.sh
bundle() { # name, id
    mkdir -p $A/$1.app/Contents/MacOS; cp bin/testapp $A/$1.app/Contents/MacOS/$1
    /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $2" -c "Add :CFBundleExecutable string $1" \
      -c "Add :CFBundleName string $1" -c "Add :CFBundlePackageType string APPL" $A/$1.app/Contents/Info.plist >/dev/null
}
others=($(window-tiler list-windows --all --format '%{window-id} %{window-layout}' | awk '$2!="floating"{print $1}'))
showing=($(./bin/wins | awk '$3==1{print $1}')); others=(${others:*showing})
finish() { for n in 1 2 3 4 5; do echo quit >> $A/c$n; done; sleep 0.5; pkill -f "$A/"; (( $#others )) && ./bin/unmin $others; rm -rf $A }
trap finish EXIT
for w in $others; do window-tiler macos-native-minimize --window-id $w; done; sleep 1.5
bundle tedit1 com.unity3d.UnityEditor5.x; bundle twide2 local.twide$$; for n in 3 4 5; do bundle tplain$n local.tplain$n; done
for n in 1 2 3 4 5; do a=($A/*$n.app); ($a/Contents/MacOS/${a:t:r} $A/c$n $A/l$n >/dev/null 2>&1 &); done; sleep 1.5
do_() { echo "$2" >> $A/c$1 }
id() { grep '^open' $A/l$1 | awk '{print $2}' | tail -1 }
outline() { ./bin/wins floating | grep Window_Tiler | awk '{printf "red outline %s,%s %sx%s ",$4,$5,$6,$7; f=1} END{if(!f) printf "no outline"}' }
show() { echo "-- $1 ($(outline))"; ./bin/wins | awk '$3==1 && /tedit|twide|tplain/{print "   ",$1": "$4,$5,$6,$7,$8}' | sort; }
shot() { [ -n "$shots" ] && screencapture -x -D1 "$shots/$1.png" }
wide="minw=875 minh=328"
do_ 1 "open $wide"; sleep 2.5; show "an editor on its own"
do_ 3 open; sleep 0.45; show "0.45 s after a plain one opened: the editor where it was, red outline"; shot outline
sleep 1.6; show "2 s: the plain one has the screen"; shot after
# (Back within three seconds without a click, it would be taken for one that never went.)
sleep 2; do_ 1 "unmin $(id 1)"; sleep 1.1; show "the editor restored: it fills the screen, red outline"
sleep 2.5; do_ 4 open; sleep 2; show "a second plain one: the editor gives way, the plain one has the screen"
sleep 1.5; do_ 3 "unmin $(id 3)"; sleep 1.5; show "the first plain one restored: side by side"
do_ 1 "unmin $(id 1)"; sleep 1.1; show "the editor restored beside the two: it fills the screen, red outline"; shot fills
sleep 2.5; do_ 5 open; sleep 2; show "a third plain one: it has the screen"
for n in 3 4 5; do do_ $n quit; done; sleep 1.5
do_ 2 "open $wide"; sleep 2.5; do_ 2 "open"; sleep 2.5; show "a wide window and another of its own app: both stay"
do_ 2 "close $(id 2)"; sleep 1; rm $A/c4 $A/l4; a=($A/*4.app); ($a/Contents/MacOS/${a:t:r} $A/c4 $A/l4 >/dev/null 2>&1 &); sleep 1
do_ 4 open; sleep 4; show "and one of another app: the wide one gives way"
do_ 2 "unmin $(grep '^open' $A/l2 | awk '{print $2; exit}')"; sleep 1.1; show "the wide one restored: it fills the screen, red outline"
