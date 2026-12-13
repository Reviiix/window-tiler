#!/bin/zsh
# tabmin.sh [monitor=1] [tabs=3] [restart] [tiler|fill]: a tab group beside a plain window on a screen; the group is minimised and restored.
# It should come back to the slot it left, on the same screen, showing the same tab; its background tabs should never
# get tiles of their own (here or on another screen) and the other windows shouldn't move. Then a switch to a
# background tab and back: each tab in turn should have the group's slot. With restart, Window Tiler is restarted
# once the group is made, so it only meets the background tabs while the group is minimised (as with an app left
# open across a restart); the other windows may be laid out afresh by the restart. With tiler, the group is minimised
# by Window Tiler's minimise command, or with fill by a double-click on the plain window's title bar (as a command-click
# on the Dock does too), and restored by the unmin tool, not by the app.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/ttabminz; cp bin/testapp $A/tplainz
($A/ttabminz $A/c $A/l >/dev/null 2>&1 &); ($A/tplainz $A/c2 $A/l2 >/dev/null 2>&1 &); sleep 1
m=${1:-1}; window-tiler focus-monitor $m 2>/dev/null; echo "open tabs=1" >> $A/c; sleep 1.5
for i in $(seq 2 ${2:-3}); do echo "open tabs=1" >> $A/c; sleep 1.5; done
window-tiler focus-monitor $m 2>/dev/null; echo open >> $A/c2; sleep 2
show() { print -r -- "-- $1"; ./bin/wins | awk '$3==1' | grep -v -E 'Window_Server|Dock|Control|SystemUI|Wallpaper|Menubar|CursorUI|Spotlight|TextInput' | awk '{print "    "$1": "$4,$5,$6,$7,$8}' | sort; }
if [[ $3 == restart ]]; then pkill -x WindowTiler; sleep 1; open "/Applications/Window Tiler.app"; sleep 5; fi
front=$(grep '^open' $A/l | tail -1 | awk '{print $2}')
show "tab group (front tab $front) and a plain window"
plain=$(grep '^open' $A/l2 | awk '{print $2}')
if [[ $4 == tiler ]]; then window-tiler macos-native-minimize --window-id $front
elif [[ $4 == fill ]]; then r=($(./bin/wins | awk -v w=$plain '$1==w {print $4, $5, $6, $7}')); ./bin/click $((r[1] + r[3] / 2)) $((r[2] + 12)) 2
else echo "min $front" >> $A/c; fi
sleep 2; show "group minimised"
if [[ $4 == tiler || $4 == fill ]]; then ./bin/unmin $front >/dev/null; else echo "unmin $front" >> $A/c; fi
sleep 3; show "group restored: $front back in its slot, nothing else moved"
tabs=($(grep '^open' $A/l | awk '{print $2}')); back=${tabs[1]}
echo "front $back" >> $A/c; sleep 2.5; show "switched to tab $back: it takes the group's slot"
echo "front $front" >> $A/c; sleep 2.5; show "switched back to $front: the group's slot again"
echo quit >> $A/c; echo quit >> $A/c2; sleep 0.5; pkill -f "$A/ttabminz"; pkill -f "$A/tplainz"; rm -rf $A
