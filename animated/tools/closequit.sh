#!/bin/zsh
# closequit.sh [monitor=3]: the red button. A test app with two windows: the first's red button should close only that
# window, the app staying open. Then the last window's red button should quit the app (macOS leaves it running).
# Then an app with one window shown and one minimised: closing the shown one should leave the app open. Then an app whose
# red button only hides its window (as Slack's does): that should quit it too. Then a red button with the mouse moved
# away the moment it's let go. Then ⌘W on one of two windows, and on the last.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tquitz; ($A/tquitz $A/c $A/l >/dev/null 2>&1 &); sleep 1
m=${1:-3}
for i in 1 2; do echo open >> $A/c; sleep 1.5; done
ids=($(grep '^open' $A/l | awk '{print $2}')); for w in $ids; do window-tiler move-node-to-monitor --window-id $w $m 2>/dev/null; done; sleep 2
running() { pgrep -f "$A/tquitz" >/dev/null && echo running || echo "quit"; }
b=($(./bin/closebutton ${ids[1]})); ./bin/click $b[1] $b[2]; sleep 2.5
print -r -- "-- red button on ${ids[1]} of two: app $(running) (should be running), windows left: $(./bin/wins | awk '$3==1 && /tquitz/' | wc -l | tr -d ' ') (should be 1)"
b=($(./bin/closebutton ${ids[2]})); ./bin/click $b[1] $b[2]; sleep 3
print -r -- "-- red button on the last window ${ids[2]}: app $(running) (should be quit)"
pkill -f "$A/tquitz"; ($A/tquitz $A/c2 $A/l2 >/dev/null 2>&1 &); sleep 1
for i in 1 2; do echo open >> $A/c2; sleep 1.5; done
ids=($(grep '^open' $A/l2 | awk '{print $2}')); for w in $ids; do window-tiler move-node-to-monitor --window-id $w $m 2>/dev/null; done; sleep 1.5
echo "min ${ids[1]}" >> $A/c2; sleep 2
b=($(./bin/closebutton ${ids[2]})); ./bin/click $b[1] $b[2]; sleep 3
print -r -- "-- red button on ${ids[2]} with ${ids[1]} minimised: app $(running) (should be running)"
echo quit >> $A/c2; sleep 0.5; pkill -f "$A/tquitz"
($A/tquitz $A/c3 $A/l3 >/dev/null 2>&1 &); sleep 1; echo "open hideonclose=1" >> $A/c3; sleep 1.5
w=$(grep '^open' $A/l3 | awk '{print $2}'); window-tiler move-node-to-monitor --window-id $w $m 2>/dev/null; sleep 1.5
b=($(./bin/closebutton $w)); ./bin/click $b[1] $b[2]; sleep 3
print -r -- "-- red button on $w, which only hides: app $(running) (should be quit)"
pkill -f "$A/tquitz"
($A/tquitz $A/c5 $A/l5 >/dev/null 2>&1 &); sleep 1; echo open >> $A/c5; sleep 2
w=$(grep '^open' $A/l5 | awk '{print $2}'); b=($(./bin/closebutton $w)); CLICK_AWAY=1 ./bin/click $b[1] $b[2]; sleep 3
print -r -- "-- red button on $w, the mouse moved away at once: app $(running) (should be quit)"
pkill -f "$A/tquitz"
($A/tquitz $A/c4 $A/l4 >/dev/null 2>&1 &); sleep 1
for i in 1 2; do echo open >> $A/c4; sleep 1.5; done
ids=($(grep '^open' $A/l4 | awk '{print $2}'))
# ⌘W is only pressed with the test app in front.
commandW() { window-tiler focus --window-id $1; sleep 1; [ "$(window-tiler list-windows --focused --format '%{window-id}')" = $1 ] && ./bin/click key 13 cmd || echo "-- ⌘W not pressed: the test app wasn't in front"; sleep 3; }
commandW ${ids[1]}; print -r -- "-- ⌘W on ${ids[1]} of two: app $(running) (should be running)"
commandW ${ids[2]}; print -r -- "-- ⌘W on the last window ${ids[2]}: app $(running) (should be quit)"
pkill -f "$A/tquitz"; rm -rf $A
