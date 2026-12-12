#!/bin/zsh
# fillscreen.sh [monitor=2]: four windows on a screen; a double-click on one's title bar should minimise the other three
# and leave it filling the screen. Then a double-click on a window's content, and one on a lone window, should do
# nothing of the kind. The minimised windows are restored from the test app at the end and should return to their slots.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tfillz; ($A/tfillz $A/c $A/l >/dev/null 2>&1 &); sleep 1
window-tiler focus-monitor ${1:-2} 2>/dev/null
for i in 1 2 3; do echo open >> $A/c; sleep 1.2; done; sleep 1.5
show() { print -r -- "-- $1"; ./bin/wins | awk '$3==1 && /tfillz/ {print "    "$1": "$4,$5,$6,$7}' | sort; }
ids=($(grep '^open' $A/l | awk '{print $2}'))
show "three open"
r=($(./bin/wins | awk -v w=${ids[2]} '$1==w {print $4, $5, $6, $7}'))
./bin/click $((r[1] + r[3] / 2)) $((r[2] + r[4] / 2)) 2; sleep 2
show "double-click inside ${ids[2]}: nothing changes"
./bin/click $((r[1] + r[3] / 2)) $((r[2] + 12)) 2; sleep 2.5
show "double-click on ${ids[2]}'s title bar: only it, filling the screen"
r=($(./bin/wins | awk -v w=${ids[2]} '$1==w {print $4, $5, $6, $7}'))
./bin/click $((r[1] + r[3] / 2)) $((r[2] + 12)) 2; sleep 2.5
show "double-click on the lone window's title bar: nothing minimised (macOS's own action may resize it)"
for i in ${ids[1]} ${ids[3]}; do echo "unmin $i" >> $A/c; sleep 2; done
show "the others restored: back in their slots"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tfillz"; rm -rf $A
