#!/bin/zsh
# bubble.sh [monitor=2] [count=6] [ms=500]: a window alone on its tile while its app flashes a link-preview bubble at
# its bottom left, as a browser does when the pointer passes over links. The bubble is a tooltip: the window should
# keep its size the whole time and the bubble should never be given a tile.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tbubblez; ($A/tbubblez $A/c $A/l >/dev/null 2>&1 &); sleep 1
window-tiler focus-monitor ${1:-2} 2>/dev/null; echo open >> $A/c; sleep 2.5
w=$(grep '^open' $A/l | awk '{print $2}'); tile=($(./bin/wins | awk -v w=$w '$1==w {print $4, $5, $6, $7}'))
print "window $w at ${tile[*]}"
count=${2:-6}; ms=${3:-500}
./bin/trackall $(( count * ms * 2 + 1500 )) 3 > $A/t 2>/dev/null & sleep 0.1
echo "bubble $w $count $ms" >> $A/c; wait
b=$(grep '^bubble' $A/l | awk '{print $2}')
print "smallest the window got: $(awk -v w=$w '$2==w {print $6 "x" $7}' $A/t | sort -t x -n -k1 | head -1)  (should stay ${tile[3]}x${tile[4]})"
print "bubble $b frames: $(awk -v b=$b '$2==b {print $4","$5" "$6"x"$7}' $A/t | sort -u | tr '\n' ';')  (should stay 242x22)"
window-tiler list-windows --all --format '%{window-id} %{app-name} %{window-layout}' | awk '/tbubblez/ {print "  window-tiler has:", $0}'
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tbubblez"; rm -rf $A
