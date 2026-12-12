#!/bin/zsh
# slots.sh [monitor=2]: opens four test windows on a screen, then minimises and restores one, and sends one into macOS
# full screen and back, printing where every window is after each step. A window should come back to the slot it left,
# and the others shouldn't move while one is in full screen.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tslots; ($A/tslots $A/c $A/l >/dev/null 2>&1 &); sleep 1
window-tiler focus-monitor ${1:-2} 2>/dev/null; for i in 1 2 3 4; do echo open >> $A/c; sleep 0.9; done; sleep 0.6
show() { echo "-- $1"; ./bin/wins | grep tslots | awk '{print "   ",$1": "$4,$5,$6,$7}' | sort; }
ids=($(grep '^open' $A/l | awk '{print $2}')); show "four open: ${ids[*]}"
for w in ${ids[2]} ${ids[1]}; do
  echo "min $w" >> $A/c; sleep 2.2; show "minimised $w"
  echo "unmin $w" >> $A/c; sleep 2.5; show "restored $w"
done
w=${ids[3]}; echo "fs $w" >> $A/c; sleep 3; show "full screen $w"
echo "fs $w" >> $A/c; sleep 3; show "back from full screen $w"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tslots"; rm -rf $A
