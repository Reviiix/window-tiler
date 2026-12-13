#!/bin/zsh
# dockbadges.sh [first=1] [second=3]: two copies of one test app, each with a window on a different screen. Each copy's
# Dock icon should get a badge of its own showing only its own screen (17 or 18 wide), the earlier copy's icon first.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tdupz
($A/tdupz $A/c1 $A/l1 >/dev/null 2>&1 &); sleep 1.5; ($A/tdupz $A/c2 $A/l2 >/dev/null 2>&1 &); sleep 1.5
window-tiler focus-monitor ${1:-1} 2>/dev/null; echo open >> $A/c1; sleep 1.5
window-tiler focus-monitor ${2:-3} 2>/dev/null; echo open >> $A/c2; sleep 3
w1=$(grep '^open' $A/l1 | awk '{print $2}'); w2=$(grep '^open' $A/l2 | awk '{print $2}')
print -r -- "-- first copy's window $w1 on screen $(window-tiler list-windows --monitor all --format '%{window-id} %{monitor-id}' | awk -v w=$w1 '$1==w {print $2}'), second's $w2 on $(window-tiler list-windows --monitor all --format '%{window-id} %{monitor-id}' | awk -v w=$w2 '$1==w {print $2}')"
icons=("${(@f)$(./bin/dockicon tdupz)}"); badges=("${(@f)$(./bin/badges)}")
for i in 1 2; do
  x=${${=icons[i]}[1]}
  b=${badges[(r)*]}; b=""; for l in $badges; do (( ${${=l}[1]} > x - 30 && ${${=l}[1]} < x )) && b=$l; done
  print -r -- "    icon $i at x=$x: badge ${b:-none}  (should be one, 17 or 18 wide)"
done
echo quit >> $A/c1; echo quit >> $A/c2; sleep 0.5; pkill -f "$A/tdupz"; rm -rf $A
