#!/bin/zsh
# least.sh [monitor=2] [minw=875] [minh=300]: opens a test window that can't go below the given size on a screen, then a
# plain one, and prints the tiles every half second. The one that can't shrink should end up with the room it needs and
# the other with the rest, neither overlapping nor off the screen. (It's opened first: opened after the plain one, it
# would be a newcomer that doesn't fit its share, and go to another screen with room, as dockscreen.sh checks.)
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tleast; ($A/tleast $A/c $A/l >/dev/null 2>&1 &); sleep 1
window-tiler focus-monitor ${1:-2} 2>/dev/null; echo "open minw=${2:-875} minh=${3:-300}" >> $A/c; sleep 1; echo open >> $A/c
show() { echo "-- $1"; ./bin/wins | grep tleast | awk '{print "   ",$1": "$4,$5,$6,$7,"right="$4+$6}' | sort; }
for t in 0.6 1.2 1.8 2.4 3.4; do sleep 0.6; show "${t}s after opening"; done
echo open >> $A/c; sleep 3.5; show "a third window"
ids=($(grep '^open' $A/l | awk '{print $2}')); echo "close ${ids[1]}" >> $A/c; sleep 2; show "the one that can't shrink closed"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tleast"; rm -rf $A
