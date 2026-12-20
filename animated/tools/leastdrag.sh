#!/bin/zsh
# leastdrag.sh [monitor=2]: a plain window beside one that can't go below 875 wide (so it has more than its half).
# Drags the divider between them, then drags the plain window across the other, and prints the tiles after each.
# The divider should follow the pointer and stay where it's left; the swap should happen once, not back and forth.
# The big one is opened first, so it isn't a newcomer too big for its share, sent to another screen (dockscreen.sh).
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tldrag; ($A/tldrag $A/c $A/l >/dev/null 2>&1 &); sleep 1
window-tiler focus-monitor ${1:-2} 2>/dev/null; echo "open minw=875 minh=300" >> $A/c; sleep 1; echo open >> $A/c; sleep 4
show() { echo "-- $1"; ./bin/wins | grep tldrag | awk '{print "   ",$1": "$4,$5,$6,$7,"right="$4+$6}' | sort; }
show "settled"
set -- $(./bin/wins | grep tldrag | sort -n -k4 | awk 'NR==2 {print $4, $5, $6, $7}'); x=$1; y=$(($2 + $4 / 2))
./bin/drag $((x + 2)) $y $((x - 98)) $y 500 200 >/dev/null; sleep 1.5; show "divider dragged 100 left (the big one can't shrink below 875)"
set -- $(./bin/wins | grep tldrag | sort -n -k4 | awk 'NR==2 {print $4, $5, $6, $7}'); x=$1
./bin/drag $((x + 2)) $y $((x + 52)) $y 500 200 >/dev/null; sleep 1.5; show "divider dragged 50 right (the big one grows)"
set -- $(./bin/wins | grep tldrag | sort -n -k4 | awk 'NR==1 {print $4, $5, $6, $7}')
(./bin/trackall 2600 8 > $A/trace 2>/dev/null &); sleep 0.2
./bin/drag $(($1 + $3 / 2)) $(($2 + 12)) $(($1 + $3 / 2 + 500)) $(($2 + 60)) 1500 300 >/dev/null; sleep 1.5; show "plain window dragged 500 right over the big one"
echo "   direction changes of each window during the drag:"; for w in $(grep '^open' $A/l | awk '{print $2}'); do
  awk -v w=$w '$2==w {x=$4; if (n++ && x!=px) {d=(x>px)?1:-1; if (pd && d!=pd) c++; pd=d}; px=x} END {print "    ",w": "c+0}' $A/trace; done
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tldrag"; rm -rf $A
