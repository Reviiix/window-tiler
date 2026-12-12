#!/bin/zsh
# growleft.sh <windowId of a window alone on its screen>: opens a test window beside it, puts the given window on the
# right, closes the test window and prints how the given window's right edge behaved while it grew to the left.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tplain; ($A/tplain $A/c $A/l >/dev/null 2>&1 &); sleep 1
window-tiler focus --window-id $1 2>/dev/null; sleep 0.3; echo open >> $A/c; sleep 1.5
W=$(grep '^open' $A/l | tail -1 | awk '{print $2}')
window-tiler swap --window-id $W --wrap-around dfs-prev 2>/dev/null; sleep 1
./bin/trackall 1500 2 > $A/close.txt & sleep 0.25; echo "close $W" >> $A/c; wait
grep " $1 " $A/close.txt | awk 'NR==1{r0=$4+$6} {r=$4+$6; d=r-r0; if(d<0)d=-d; if(d>m)m=d; n++; printf "%s x=%s w=%s right=%d\n",$1,$4,$6,r} END{printf "updates %d, right edge off by at most %d px\n",n,m}' | tail -${2:-30}
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tplain"; rm -rf $A
