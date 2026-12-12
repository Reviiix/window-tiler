#!/bin/zsh
# dragslow.sh [n=6] [focus=other|same] [x=-167] [y=-540]: a window whose app is slow to redraw (70 ms a frame) is
# dragged by its title bar from the laptop screen to a point on the left screen, n times (and sent back by command in
# between), with the other window of the laptop focused first (or not). After each drop it should be in a tile on the
# screen it was dropped on, not left where the pointer let go of it.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tdragz; cp bin/testapp $A/tdragy
($A/tdragz $A/c $A/l >/dev/null 2>&1 &); ($A/tdragy $A/c2 $A/l2 >/dev/null 2>&1 &); sleep 1
window-tiler focus-monitor 2 2>/dev/null; echo "open slow=28" >> $A/c2; sleep 1.5; echo "open slow=70" >> $A/c; sleep 2.5
w=$(grep '^open' $A/l | awk 'NR==1 {print $2}'); o=$(grep '^open' $A/l2 | awk 'NR==1 {print $2}')
for i in $(seq ${1:-6}); do
  [[ ${2:-other} == other ]] && { window-tiler focus --window-id $o 2>/dev/null; sleep 0.4; }
  set -- ${1:-6} ${2:-other} ${3:--167} ${4:--540} $(./bin/wins | awk -v w=$w '$1==w {print $4, $5, $6, $7}')
  ./bin/drag $(($5 + $7 / 2)) $(($6 + 12)) $3 $4 450 150 >/dev/null; sleep 2.6
  echo "-- drop $i: $(./bin/wins | awk -v w=$w '$1==w {print $4, $5, $6, $7}')   (Window Tiler: monitor $(window-tiler list-windows --all --format '%{window-id} %{monitor-id}' 2>/dev/null | awk -v w=$w '$1==w {print $2}'))"
  window-tiler move-node-to-monitor --window-id $w 2 2>/dev/null; sleep 2.2
done
echo quit >> $A/c; echo quit >> $A/c2; sleep 0.5; pkill -f "$A/tdragz"; pkill -f "$A/tdragy"; rm -rf $A
