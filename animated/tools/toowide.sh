#!/bin/zsh
# toowide.sh [monitor=2]: a test app window that won't go narrower than 60% of that screen's width is opened there,
# beside what's already on it. Two such windows can't be side by side, so it should move to another screen with room
# for it (as WhatsApp beside Discord on the laptop should), and overlap nothing. With no screen that has room, it stays
# and overlaps, as before. Its frame and anything it overlaps are printed.
cd ${0:A:h}; m=${1:-2}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/twidez; ($A/twidez $A/c $A/l >/dev/null 2>&1 &); sleep 1
index=$(window-tiler list-monitors --format '%{monitor-id} %{monitor-appkit-nsscreen-screens-id}' | awk -v m=$m '$1==m {print $2}')
width=$(osascript -l JavaScript -e "ObjC.import('AppKit'); \$.NSScreen.screens.objectAtIndex($index - 1).frame.size.width")
minw=$(( width * 6 / 10 ))
windows() { ./bin/wins | awk '$3==1 && $6>200 && $7>200' | grep -v -E 'Window_Server|Dock|Control|SystemUI|Wallpaper|Menubar|CursorUI|Spotlight|TextInput'; }
# Opened on that screen (new windows go to the focused one): moving it there by command would put it back each time.
window-tiler focus-monitor $m 2>/dev/null; echo "open minw=$minw w=$minw" >> $A/c; sleep 5
w=$(grep '^open' $A/l | awk '{print $2}')
print -r -- "-- window $w (at least $minw wide) put on monitor $m: now on monitor $(window-tiler list-windows --all --format '%{window-id} %{monitor-id}' | awk -v w=$w '$1==w {print $2}')"
windows | awk -v w=$w '$1==w {x=$4; y=$5; r=$4+$6; b=$5+$7; print "    at "$4","$5" "$6"x"$7} $1!=w {X[$1]=$4; Y[$1]=$5; R[$1]=$4+$6; B[$1]=$5+$7; N[$1]=$8}
  END {n=0; for (i in X) if (X[i] < r-2 && R[i] > x+2 && Y[i] < b-2 && B[i] > y+2) {print "    overlaps "i" "N[i]; n++} print "    windows it overlaps: "n" (should be 0)"}'
echo quit >> $A/c; sleep 0.5; pkill -f "$A/twidez"; rm -rf $A
