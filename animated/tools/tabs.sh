#!/bin/zsh
# tabs.sh [monitor=1] [focus=other|same] [n=6] [extra=0]: a tab group above a plain window in one column of a screen
# (with `extra` more plain windows on that screen first), then n new tabs in the group, opened while another screen
# has focus (the hard case) or the group's own. After each, the group should still be on top and the two the same height.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/ttabz; cp bin/testapp $A/tplainz
($A/ttabz $A/c $A/l >/dev/null 2>&1 &); ($A/tplainz $A/c2 $A/l2 >/dev/null 2>&1 &); sleep 1
m=${1:-1}; window-tiler focus-monitor $m 2>/dev/null; echo "open tabs=1" >> $A/c; sleep 1.5; echo open >> $A/c2; sleep 2
for i in $(seq ${4:-0}); do window-tiler focus-monitor $m 2>/dev/null; echo open >> $A/c2; sleep 2; done
show() { echo "-- $1"; ./bin/wins | grep -E "ttabz|tplainz" | awk '$3==1 {print "   ",$1": "$4,$5,$6,$7,$8}' | sort; }
show "tab window and plain window"
for i in $(seq ${3:-6}); do
  [[ ${2:-other} == other ]] && window-tiler focus-monitor $(( (m + i) % 3 + 1 == m ? (m % 3) + 1 : (m + i) % 3 + 1 )) 2>/dev/null
  echo "open tabs=1" >> $A/c; sleep 2.2; show "new tab $i"
done
echo quit >> $A/c; echo quit >> $A/c2; sleep 0.5; pkill -f "$A/ttabz"; pkill -f "$A/tplainz"; rm -rf $A
