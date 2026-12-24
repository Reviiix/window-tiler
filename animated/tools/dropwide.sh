#!/bin/zsh
# dropwide.sh: a window that won't go narrower than 60% of the Dock's screen opens there beside a plain window, and is
# moved to another screen. It's then dragged by its title bar back onto the Dock's screen and dropped. It should stay
# where it was dropped, not be sent back for needing more than its share. (Both are of one app, so they share.)
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tdropw; ($A/tdropw $A/c $A/l >/dev/null 2>&1 &); sleep 1
dock=$(swift -e 'import AppKit; for s in NSScreen.screens where s.visibleFrame.minY > s.frame.minY || s.visibleFrame.minX > s.frame.minX || s.visibleFrame.maxX < s.frame.maxX { let top = NSScreen.screens[0].frame.maxY - s.frame.maxY; print(Int(s.frame.minX), Int(s.frame.maxX), Int(top), Int(top + s.frame.height), Int(s.frame.width * 0.6)) }' 2>/dev/null | head -1)
read dockMinX dockMaxX dockMinY dockMaxY wide <<< "$dock"
echo "Dock screen: x $dockMinX..$dockMaxX, y $dockMinY..$dockMaxY"
show() {
    echo "-- $1"
    ./bin/wins | grep tdropw | awk -v a=$dockMinX -v b=$dockMaxX -v c=$dockMinY -v d=$dockMaxY \
        '{x=$4+$6/2; y=$5+$7/2; print "   ",$1": "$4,$5,$6,$7, (x>=a && x<b && y>=c && y<d) ? "on the Dock screen" : "elsewhere"}' | sort
}
echo open >> $A/c; sleep 2
echo "open minw=$wide minh=300" >> $A/c; sleep 4; show "a plain window, and one that won't go narrower than $wide"
w=$(grep '^open' $A/l | tail -1 | awk '{print $2}')
other=$(window-tiler list-monitors --format '%{monitor-id} %{monitor-name}' | grep -v -i built-in | head -1 | awk '{print $1}')
window-tiler move-node-to-monitor --window-id $w $other 2>/dev/null; sleep 2; show "the wide one moved to monitor $other"
r=($(./bin/wins | awk -v w=$w '$1==w {print $4, $5, $6, $7}'))
./bin/drag $((r[1] + r[3] / 2)) $((r[2] + 12)) $(((dockMinX + dockMaxX) / 2)) $((dockMinY + 300)) 800 300 >/dev/null
sleep 1.5; show "the wide one dropped on the Dock screen"
sleep 4; show "4 s later: still there"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tdropw"; rm -rf $A
