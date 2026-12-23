#!/bin/zsh
# fifth.sh: a fifth window on the laptop, and an app too busy to minimise. A plain fifth window floats, and should be tiled
# as soon as one of the four goes. A stand-in Unity editor as the fifth shouldn't float: it fills the screen. Then an
# editor that takes no notice the first twice it's asked to minimise, with a second editor opened: the second should
# keep the screen throughout and the first go once it answers, without the two changing places. Other windows are
# minimised meanwhile, then restored.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A
pgrep -f "Unity Hub.app/Contents/MacOS/Unity Hub$" >/dev/null && ! pgrep -f "Unity.app/Contents/MacOS/Unity" >/dev/null && { echo "close Unity Hub first"; exit 1 }
bundle() { # name, id
    mkdir -p $A/$1.app/Contents/MacOS; cp bin/testapp $A/$1.app/Contents/MacOS/$1
    /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $2" -c "Add :CFBundleExecutable string $1" \
      -c "Add :CFBundleName string $1" -c "Add :CFBundlePackageType string APPL" $A/$1.app/Contents/Info.plist >/dev/null
}
others=($(window-tiler list-windows --all --format '%{window-id} %{window-layout}' | awk '$2!="floating"{print $1}'))
showing=($(./bin/wins | awk '$3==1{print $1}')); others=(${others:*showing})
finish() { for n in 1 2 3 4; do echo quit >> $A/c$n; done; sleep 0.5; pkill -f "$A/"; (( $#others )) && ./bin/unmin $others; rm -rf $A }
trap finish EXIT
for w in $others; do window-tiler macos-native-minimize --window-id $w; done; sleep 1.5
bundle tedit1 com.unity3d.UnityEditor5.x; bundle tedit2 com.unity3d.UnityEditor5.x; for n in 3 4; do bundle tplain$n local.tplain$n; done
for n in 1 2 3 4; do a=($A/*$n.app); ($a/Contents/MacOS/${a:t:r} $A/c$n $A/l$n >/dev/null 2>&1 &); done
for n in 1 2 3 4; do for i in {1..100}; do grep -q ^ready $A/l$n 2>/dev/null && break; sleep 0.1; done; done; sleep 0.5
do_() { echo "$2" >> $A/c$1 }
id() { grep '^open' $A/l$1 | awk '{print $2}' | tail -1 }
show() { echo "-- $1"; window-tiler list-windows --all --format '%{window-id} %{app-name} %{window-layout}' | awk '/tedit|tplain/{print $1,$3}' > $A/layouts
    ./bin/wins | awk -v f=$A/layouts 'BEGIN{while((getline l < f)>0){split(l,p," ");y[p[1]]=p[2]}} $3==1 && /tedit|tplain/{print "   ",$1": "$4,$5,$6,$7,$8,y[$1]}' | sort }
for i in 1 2 3 4; do do_ 3 open; sleep 0.9; done; do_ 4 open; sleep 1.5; fifth=$(id 4); show "four plain, and a fifth ($fifth): it floats"
do_ 3 "close $(id 3)"; sleep 1.5; show "one of the four closed: $fifth is tiled"
do_ 3 open; sleep 1.2; do_ 3 "open dialog=1 w=334 h=173"; sleep 1.2; dialog=$(id 3); do_ 1 "open minw=875 minh=328 missmin=2"; sleep 1.5; show "an editor as the next one ($(id 1)): it fills the screen, but for a dialog ($dialog)"
sleep 2; show "the dialog, which can't be minimised, still floats"; ./bin/trackall 7000 4 > $A/trace & sleep 0.2
do_ 2 "open minw=875 minh=328"; sleep 1.2; show "a second editor ($(id 2)); the first takes no notice yet"
sleep 5.5; wait %+ 2>/dev/null; show "once it has: the second alone"
echo "   the second's frames once it had opened: $(grep " $(id 2) " $A/trace | awk '{print $4","$5" "$6"x"$7}' | uniq | tail -3 | tr '\n' ' ')"
