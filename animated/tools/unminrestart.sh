#!/bin/zsh
# unminrestart.sh: a window on a screen other than the Dock's is minimised, Window Tiler is restarted, and the window is
# restored. It should come back on the Dock's screen, like any restored window, without being seen where it was before.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tunmr; ($A/tunmr $A/c $A/l >/dev/null 2>&1 &); sleep 1
dock=$(swift -e 'import AppKit; for s in NSScreen.screens where s.visibleFrame.minY > s.frame.minY || s.visibleFrame.minX > s.frame.minX || s.visibleFrame.maxX < s.frame.maxX { let top = NSScreen.screens[0].frame.maxY - s.frame.maxY; print(Int(s.frame.minX), Int(s.frame.maxX), Int(top), Int(top + s.frame.height)) }' 2>/dev/null | head -1)
read dockMinX dockMaxX dockMinY dockMaxY <<< "$dock"
where() {
    ./bin/wins | awk -v w=$1 -v a=$dockMinX -v b=$dockMaxX -v c=$dockMinY -v d=$dockMaxY \
        '$1==w {x=$4+$6/2; y=$5+$7/2; print (x>=a && x<b && y>=c && y<d) ? "the Dock screen" : "elsewhere"}'
}
other=$(window-tiler list-monitors --format '%{monitor-id} %{monitor-name}' | grep -v -i built-in | head -1 | awk '{print $1}')
echo open >> $A/c; sleep 2.5; w=$(grep '^open' $A/l | awk '{print $2}')
window-tiler move-node-to-monitor --window-id $w $other 2>/dev/null; sleep 2; echo "-- moved to monitor $other: $(where $w)"
echo "min $w" >> $A/c; sleep 2.5
pkill -x WindowTiler; sleep 1; open "/Applications/Window Tiler.app"; sleep 6
./bin/trackall 3500 4 > $A/trace & sleep 0.3; echo "unmin $w" >> $A/c; wait %+ 2>/dev/null; echo "-- restored after a restart: $(where $w)  (should be the Dock screen)"
echo "   seen elsewhere in $(awk -v w=$w -v a=$dockMinX -v b=$dockMaxX -v c=$dockMinY -v d=$dockMaxY '$2==w && !($4>=a && $4<b && $5>=c && $5<d) {n++} END {print n+0}' $A/trace) samples (should be 0)"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tunmr"; rm -rf $A
