#!/bin/zsh
# thirdwide.sh [shots folder]: a third window that can't go narrower than 875, on a laptop with room for two. The one
# that has just arrived should fill the screen, the others be minimised, and a red outline show for about two seconds:
# when it's new, and when it's restored. One restored where there is room should just share, and they should all give
# way to a plain window (see giveway.sh). Other windows are minimised meanwhile, then restored.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/twide; shots=$1
others=($(window-tiler list-windows --all --format '%{window-id} %{window-layout}' | awk '$2!="floating"{print $1}'))
showing=($(./bin/wins | awk '$3==1{print $1}')); others=(${others:*showing})
# Each in an app of its own, as Unity editors are: macOS holds an app up while it minimises its own windows.
finish() { for n in 1 2 3 4; do echo quit >> $A/c$n; done; sleep 0.5; pkill -f "$A/twide"; (( $#others )) && ./bin/unmin $others; rm -rf $A }
trap finish EXIT
for w in $others; do window-tiler macos-native-minimize --window-id $w; done; sleep 1.5
for n in 1 2 3 4; do ($A/twide $A/c$n $A/l$n >/dev/null 2>&1 &); done; sleep 1.5
do_() { echo "$2" >> $A/c$1 }
id() { grep '^open' $A/l$1 | awk '{print $2; exit}' }
# (The outline is a Window Tiler window at the floating level, bigger than the tile by 4 all round.)
outline() { ./bin/wins floating | grep -q Window_Tiler && echo "red outline" || echo "no outline" }
show() { echo "-- $1 ($(outline))"; ./bin/wins | grep twide | awk '$3==1{print "   ",$1": "$4,$5,$6,$7}' | sort; [ -n "$shots" ] && screencapture -x -D1 "$shots/${1%%:*}.png" }
wide="open minw=875 minh=328"
do_ 1 $wide; sleep 1; do_ 2 $wide; sleep 4; show "1 two: stacked, no outline"
do_ 3 $wide; for i in {1..30}; do sleep 0.2; [ "$(outline)" = "red outline" ] && break; done; sleep 0.8
show "2 a third, new: it fills the screen ($(id 3)); the outline was round the two that went, as its limit is not known yet"; sleep 3; show "3 a moment later: the same, no outline"
do_ 1 "unmin $(id 1)"; sleep 4; show "4 the first restored: it fits, two stacked, no outline"
do_ 2 "unmin $(id 2)"; sleep 1; show "5 the second restored: it fills the screen ($(id 2)), red outline"; sleep 3
do_ 1 "unmin $(id 1)"; sleep 3; do_ 4 open; sleep 1.8; show "6 a plain one: the two wide ones give way, no outline"; do_ 4 open; sleep 1
do_ 3 "unmin $(id 3)"; sleep 1; show "7 the third restored beside two plain ones: they share, no outline"
