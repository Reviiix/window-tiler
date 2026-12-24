#!/bin/zsh
# unminhome.sh [rounds]: a window on a screen other than the Dock's is minimised and restored, again and again; each
# time a second window opens just as it's restored, so another refresh runs alongside. It should come back on the
# Dock's screen every time, and never be seen on the other one on its way.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tunmh; ($A/tunmh $A/c $A/l >/dev/null 2>&1 &); sleep 1
dock=$(swift -e 'import AppKit; for s in NSScreen.screens where s.visibleFrame.minY > s.frame.minY || s.visibleFrame.minX > s.frame.minX || s.visibleFrame.maxX < s.frame.maxX { let top = NSScreen.screens[0].frame.maxY - s.frame.maxY; print(Int(s.frame.minX), Int(s.frame.maxX), Int(top), Int(top + s.frame.height)) }' 2>/dev/null | head -1)
read dockMinX dockMaxX dockMinY dockMaxY <<< "$dock"
where() {
    ./bin/wins | awk -v w=$1 -v a=$dockMinX -v b=$dockMaxX -v c=$dockMinY -v d=$dockMaxY \
        '$1==w {x=$4+$6/2; y=$5+$7/2; print (x>=a && x<b && y>=c && y<d) ? "dock" : "elsewhere"}'
}
other=$(window-tiler list-monitors --format '%{monitor-id} %{monitor-name}' | grep -v -i built-in | head -1 | awk '{print $1}')
echo open >> $A/c; sleep 2.5; w=$(grep '^open' $A/l | awk '{print $2}')
pass=0; fail=0; strays=0
for i in $(seq ${1:-6}); do
    window-tiler move-node-to-monitor --window-id $w $other 2>/dev/null; sleep 2
    [[ $(where $w) == dock ]] && { echo "round $i: couldn't move it off the Dock's screen"; continue }
    echo "min $w" >> $A/c; sleep 2.5
    ./bin/trackall 3000 4 > $A/trace & sleep 0.3
    echo "unmin $w" >> $A/c; echo open >> $A/c; wait %+ 2>/dev/null; sleep 0.3
    # (By its corner: behind the picture shown while it's resized, it's in the Dock's screen's bottom right corner.)
    stray=$(awk -v w=$w -v a=$dockMinX -v b=$dockMaxX -v c=$dockMinY -v d=$dockMaxY \
        '$2==w {x=$4; y=$5; if (!(x>=a && x<b && y>=c && y<d)) n++} END {print n+0}' $A/trace)
    strays=$((strays + (stray > 0)))
    r=$(where $w); [[ $r == dock ]] && pass=$((pass+1)) || fail=$((fail+1)); echo "round $i: $r, seen elsewhere in $stray samples; first at $(awk -v w=$w '$2==w {print $4","$5" "$6"x"$7; exit}' $A/trace)"
    x=$(grep '^open' $A/l | tail -1 | awk '{print $2}'); echo "close $x" >> $A/c; sleep 1.5
done
echo "-- $pass on the Dock's screen, $fail elsewhere (should be 0); seen elsewhere first $strays times (should be 0)"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tunmh"; rm -rf $A
