#!/bin/zsh
# rowdown.sh [n=3]: on the left screen, Claude's window (Electron: it applies a size late) on the right of a test
# window, which is then moved up, so Claude's goes from the right half to the bottom row: down, shorter and wider at
# once. It should end in the bottom row, never on the laptop screen below (y 28). Moved back and repeated n times.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/trowz; ($A/trowz $A/c $A/l >/dev/null 2>&1 &); sleep 1
c=$(window-tiler list-windows --all --format '%{window-id} %{app-name}' 2>/dev/null | awk '$2=="Claude" {print $1; exit}')
window-tiler focus --window-id $c 2>/dev/null; sleep 0.5; echo open >> $A/c; sleep 2.5; w=$(grep '^open' $A/l | awk 'NR==1 {print $2}')
show() { ./bin/wins | awk -v c=$c -v w=$w '$1==c || $1==w {print "    "($1==c ? "Claude" : "test  ")": "$4,$5,$6,$7}'; }
echo "-- start"; show
for i in $(seq ${1:-3}); do
  window-tiler move --window-id $w up 2>/dev/null
  worst=$(for k in $(seq 30); do ./bin/wins | awk -v c=$c '$1==c {print $5}'; sleep 0.05; done | sort -n | tail -1)
  sleep 1.5; echo "-- $i: test window moved up (lowest Claude's top got on the way: y $worst)"; show
  window-tiler move --window-id $w left 2>/dev/null; sleep 2.5; echo "   and back beside it"; show
done
echo quit >> $A/c; sleep 0.5; pkill -f "$A/trowz"; rm -rf $A
