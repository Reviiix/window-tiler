#!/bin/zsh
# sameframe.sh [monitor=1]: a test app opens a second window exactly on top of its first, as a JetBrains IDE opens a
# second project. The two are windows of their own, not tabs: each should end up with a tile of its own and stay put,
# not hand one tile back and forth (which moves focus to and fro, so nothing can be typed).
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tsamez; ($A/tsamez $A/c $A/l >/dev/null 2>&1 &); sleep 1
window-tiler focus-monitor ${1:-1} 2>/dev/null; echo open >> $A/c; sleep 2
first=$(grep '^open' $A/l | awk '{print $2}'); window-tiler move-node-to-monitor --window-id $first ${1:-1} 2>/dev/null; sleep 1.5
echo "open like=$first" >> $A/c; sleep 1.5
second=$(grep '^open' $A/l | tail -1 | awk '{print $2}')
show() { print -r -- "-- $1"; ./bin/wins | awk '$3==1 && /tsamez/ {print "    "$1": "$4,$5,$6,$7}' | sort; }
show "second window $second opened on top of $first"
pid=$(pgrep -f "$A/tsamez"); t0=$(date +%s | awk '{print $1%100000}')
sleep 6; show "6 s later: both tiled, side by side"
print -r -- "    hand-overs between them in those 6 s: $(awk -v t=$t0 '$1>=t' ~/.window-tiler.log | grep -c -E "take tile: window=($first|$second) takes the tile of ($first|$second)")  (should be 0)"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tsamez"; rm -rf $A
