#!/bin/zsh
# dockscreen.sh [from=1]: opens test windows with focus on another screen (monitor `from`, as `window-tiler
# list-monitors` numbers them) and prints where each ends up. A new window should open on the screen with the Dock,
# even one opened beside a window of its own app; ones that won't go narrower than 60% and 80% of that screen should end
# up on a screen with room for them, if there is one, rather than squeezing the windows beside them. A window minimised on another screen should come back on the Dock's.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tdock; ($A/tdock $A/c $A/l >/dev/null 2>&1 &); sleep 1
dock=$(swift -e 'import AppKit; for (i, s) in NSScreen.screens.enumerated() where s.visibleFrame.minY > s.frame.minY || s.visibleFrame.minX > s.frame.minX || s.visibleFrame.maxX < s.frame.maxX { let top = NSScreen.screens[0].frame.maxY - s.frame.maxY; print(s.frame.minX, s.frame.maxX, top, top + s.frame.height, Int(s.frame.width * 0.8), Int(s.frame.width * 0.6)) }' 2>/dev/null | head -1)
read dockMinX dockMaxX dockMinY dockMaxY wide half <<< "$dock"
echo "Dock screen: x $dockMinX..$dockMaxX, y $dockMinY..$dockMaxY"
show() {
    echo "-- $1"
    ./bin/wins | grep tdock | awk -v a=$dockMinX -v b=$dockMaxX -v c=$dockMinY -v d=$dockMaxY \
        '{x=$4+$6/2; y=$5+$7/2; print "   ",$1": "$4,$5,$6,$7, (x>=a && x<b && y>=c && y<d) ? "on the Dock screen" : "elsewhere"}' | sort
}
window-tiler focus-monitor ${1:-1} 2>/dev/null; sleep 0.5
echo open >> $A/c; sleep 2; show "a window opened with focus on monitor ${1:-1}"
window-tiler focus-monitor ${1:-1} 2>/dev/null; sleep 0.5
echo open >> $A/c; sleep 2; show "a second window of the same app"
first=$(grep '^open' $A/l | head -1 | awk '{print $2}')
window-tiler move-node-to-monitor --window-id $first ${1:-1} 2>/dev/null; sleep 2; show "the first moved to monitor ${1:-1}"
echo "min $first" >> $A/c; sleep 2; echo "unmin $first" >> $A/c; sleep 3; show "it minimised there and restored: back on the Dock screen"
echo "open minw=$half" >> $A/c; sleep 4; show "one that won't go narrower than $half: elsewhere, if a screen has room for it"
echo "open minw=$wide minh=300" >> $A/c; sleep 4; show "one that won't go narrower than $wide"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tdock"; rm -rf $A
