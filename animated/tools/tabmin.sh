#!/bin/zsh
# tabmin.sh [monitor=1] [tabs=3]: a tab group beside a plain window on a screen; the group is minimised and restored.
# It should come back to the slot it left, on the same screen, showing the same tab; its background tabs should never
# get tiles of their own (here or on another screen) and the other windows shouldn't move.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/ttabminz; cp bin/testapp $A/tplainz
($A/ttabminz $A/c $A/l >/dev/null 2>&1 &); ($A/tplainz $A/c2 $A/l2 >/dev/null 2>&1 &); sleep 1
m=${1:-1}; window-tiler focus-monitor $m 2>/dev/null; echo "open tabs=1" >> $A/c; sleep 1.5
for i in $(seq 2 ${2:-3}); do echo "open tabs=1" >> $A/c; sleep 1.5; done
window-tiler focus-monitor $m 2>/dev/null; echo open >> $A/c2; sleep 2
show() { print -r -- "-- $1"; ./bin/wins | awk '$3==1' | grep -v -E 'Window_Server|Dock|Control|SystemUI|Wallpaper|Menubar|CursorUI|Spotlight|TextInput' | awk '{print "    "$1": "$4,$5,$6,$7,$8}' | sort; }
front=$(grep '^open' $A/l | tail -1 | awk '{print $2}')
show "tab group (front tab $front) and a plain window"
echo "min $front" >> $A/c; sleep 2; show "group minimised"
echo "unmin $front" >> $A/c; sleep 3; show "group restored: $front back in its slot, nothing else moved"
echo quit >> $A/c; echo quit >> $A/c2; sleep 0.5; pkill -f "$A/ttabminz"; pkill -f "$A/tplainz"; rm -rf $A
