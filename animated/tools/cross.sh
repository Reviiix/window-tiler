#!/bin/zsh
# cross.sh [from-monitor=3] [to-monitor=2] [windows already on the target=3]: moves a test window from one screen to a
# tile on another and prints how it travelled (time ms, x y w h), then where it ended up against the windows there.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tcross; ($A/tcross $A/c $A/l >/dev/null 2>&1 &); sleep 1
FROM=${1:-3}; TO=${2:-2}; N=${3:-3}
window-tiler focus-monitor $TO 2>/dev/null; for i in $(seq $N); do echo open >> $A/c; sleep 0.9; done
window-tiler focus-monitor $FROM 2>/dev/null; sleep 0.3; echo "open w=1700 h=1000" >> $A/c; sleep 1.5
W=$(grep '^open' $A/l | tail -1 | awk '{print $2}')
./bin/trackall 2600 2 > $A/t.txt & sleep 0.25; window-tiler move-node-to-monitor --window-id $W --focus-follows-window $TO 2>/dev/null; wait
grep " $W " $A/t.txt | awk '{printf "%s  %s %s %s %s\n",$1,$4,$5,$6,$7}' | tail -${4:-40}
echo "end:"; ./bin/wins | grep tcross
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tcross"; rm -rf $A
