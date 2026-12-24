#!/bin/zsh
# thirdwide.sh [shots folder]: windows of several apps (not Unity's) that can't go narrower than 875, more than half the
# laptop. The one that has just arrived should fill the screen, the others be minimised, and a red outline show for about
# two seconds: when it's new (once it has refused its share, the first time), and when it's restored, beside another such
# window or plain ones. They should give way to a plain window (see giveway.sh). Other windows are minimised meanwhile,
# then restored.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/twide; shots=$1
others=($(window-tiler list-windows --all --format '%{window-id} %{window-layout}' | awk '$2!="floating"{print $1}'))
showing=($(./bin/wins | awk '$3==1{print $1}')); others=(${others:*showing})
# Each in an app of its own, as Unity editors are: macOS holds an app up while it minimises its own windows.
finish() { for n in 1 2 3 4; do echo quit >> $A/c$n; done; sleep 0.5; pkill -f "$A/twide"; (( $#others )) && ./bin/unmin $others; rm -rf $A }
trap finish EXIT
for w in $others; do window-tiler macos-native-minimize --window-id $w; done; sleep 1.5
for n in 1 2 3 4; do ($A/twide $A/c$n $A/l$n >/dev/null 2>&1 &); done
for n in 1 2 3 4; do for i in {1..100}; do grep -q ^ready $A/l$n 2>/dev/null && break; sleep 0.1; done; done; sleep 0.5
do_() { echo "$2" >> $A/c$1 }
id() { grep '^open' $A/l$1 | awk '{print $2; exit}' }
# (The outline is a Window Tiler window at the floating level, bigger than the tile by 4 all round.)
outline() { ./bin/wins floating | grep -q Window_Tiler && echo "red outline" || echo "no outline" }
show() { echo "-- $1 ($(outline))"; ./bin/wins | grep twide | awk '$3==1{print "   ",$1": "$4,$5,$6,$7}' | sort; [ -n "$shots" ] && screencapture -x -D1 "$shots/${1%%:*}.png" }
wide="open minw=875 minh=328"
outlined() { for i in {1..30}; do sleep 0.2; [ "$(outline)" = "red outline" ] && break; done; sleep 0.5 }
do_ 1 $wide; sleep 2.5; do_ 2 $wide; outlined; show "1 a second, new: it has the screen ($(id 2)); the outline was round the first if its limit was found out first"; sleep 3
do_ 3 $wide; outlined; show "2 a third, new: the same ($(id 3))"; sleep 3; show "3 a moment later: the same, no outline"
do_ 1 "unmin $(id 1)"; outlined; show "4 the first restored: it fills the screen ($(id 1)), red outline"; sleep 3
do_ 4 open; sleep 1.8; show "5 a plain one: the wide one gives way, no outline"; do_ 4 open; sleep 2
do_ 3 "unmin $(id 3)"; outlined; show "6 the third restored beside two plain ones: it fills the screen ($(id 3)), red outline"
