#!/bin/zsh
# dockcmd.sh [monitor=2]: a command-click on a test app's Dock icon, while another test app is in front on the same
# screen, should bring the first forward and minimise the other app's windows so it fills the screen; no Finder window
# should come up (macOS's own command-click). Then the same with every window of the app minimised: the one minimised
# last should come back filling the screen. The other app's windows are restored at the end and should return to slots.
# Any other window on that screen is minimised as well; every window minimised that wasn't open at the start is put back.
cd ${0:A:h}; before=($(window-tiler list-windows --monitor all --format '%{window-id}')); A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tdockz; cp bin/testapp $A/totherz
($A/totherz $A/o $A/ol >/dev/null 2>&1 &); sleep 1
window-tiler focus-monitor ${1:-2} 2>/dev/null
for i in 1 2; do echo open >> $A/o; sleep 1.2; done
($A/tdockz $A/c $A/l >/dev/null 2>&1 &); sleep 1; echo open >> $A/c; sleep 1.5
# Put on the screen asked for: a new window goes where focus is, which a click elsewhere during the test moves, and the
# command-click would then minimise whatever else is on that screen.
for w in $(cat $A/ol $A/l | awk '/^open/ {print $2}'); do window-tiler move-node-to-monitor --window-id $w ${1:-2} 2>/dev/null; done; sleep 1.5
show() { print -r -- "-- $1"; ./bin/wins | awk '$3==1 && /t(dock|other)z/ {print "    "$1": "$4,$5,$6,$7,$8}' | sort; }
finders() { ./bin/wins | awk '$3==1 && $8=="Finder"' | wc -l | tr -d ' '; }
mine=$(grep '^open' $A/l | awk '{print $2}'); others=($(grep '^open' $A/ol | awk '{print $2}'))
show "three open; ${mine} is tdockz"
window-tiler focus --window-id ${others[1]}; sleep 1
f0=$(finders); icon=($(./bin/dockicon tdockz))
./bin/click ${icon[1]} ${icon[2]} 1 cmd; sleep 2.5
show "command-click on tdockz's icon: only ${mine}, filling the screen"
print -r -- "    Finder windows: $f0 before, $(finders) after (should match)"
for i in $others; do echo "unmin $i" >> $A/o; sleep 1.5; done
window-tiler focus --window-id ${others[1]}; sleep 1
echo "min $mine" >> $A/c; sleep 2
show "${mine} minimised, the others back"
./bin/click ${icon[1]} ${icon[2]} 1 cmd; sleep 3
show "command-click again: ${mine} restored, filling the screen"
for i in $others; do echo "unmin $i" >> $A/o; sleep 1.5; done
show "the others restored: back in their slots"
after=($(window-tiler list-windows --monitor all --format '%{window-id}')); gone=(${before:|after})
(( $#gone )) && ./bin/unmin $gone | sed 's/^/    yours: /'
echo quit >> $A/c; echo quit >> $A/o; sleep 0.5; pkill -f "$A/tdockz"; pkill -f "$A/totherz"; rm -rf $A
