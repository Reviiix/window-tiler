#!/bin/zsh
# unminhome.sh [rounds]: a window on a screen other than the Dock's is minimised and restored, again and again; each
# time a second window opens just as it's restored, so another refresh runs alongside. It should come back on the
# Dock's screen every time.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tunmh; ($A/tunmh $A/c $A/l >/dev/null 2>&1 &); sleep 1
dock=$(swift -e 'import AppKit; for s in NSScreen.screens where s.visibleFrame.minY > s.frame.minY || s.visibleFrame.minX > s.frame.minX || s.visibleFrame.maxX < s.frame.maxX { let top = NSScreen.screens[0].frame.maxY - s.frame.maxY; print(Int(s.frame.minX), Int(s.frame.maxX), Int(top), Int(top + s.frame.height)) }' 2>/dev/null | head -1)
read dockMinX dockMaxX dockMinY dockMaxY <<< "$dock"
where() {
    ./bin/wins | awk -v w=$1 -v a=$dockMinX -v b=$dockMaxX -v c=$dockMinY -v d=$dockMaxY \
        '$1==w {x=$4+$6/2; y=$5+$7/2; print (x>=a && x<b && y>=c && y<d) ? "dock" : "elsewhere"}'
}
other=$(window-tiler list-monitors --format '%{monitor-id} %{monitor-name}' | grep -v -i built-in | head -1 | awk '{print $1}')
echo open >> $A/c; sleep 2.5; w=$(grep '^open' $A/l | awk '{print $2}')
pass=0; fail=0
for i in $(seq ${1:-6}); do
    window-tiler move-node-to-monitor --window-id $w $other 2>/dev/null; sleep 2
    [[ $(where $w) == dock ]] && { echo "round $i: couldn't move it off the Dock's screen"; continue }
    echo "min $w" >> $A/c; sleep 2.5
    echo "unmin $w" >> $A/c; echo open >> $A/c; sleep 3.5
    r=$(where $w); [[ $r == dock ]] && pass=$((pass+1)) || fail=$((fail+1)); echo "round $i: $r"
    x=$(grep '^open' $A/l | tail -1 | awk '{print $2}'); echo "close $x" >> $A/c; sleep 1.5
done
echo "-- $pass on the Dock's screen, $fail elsewhere (should be 0)"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tunmh"; rm -rf $A
