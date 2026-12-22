#!/bin/zsh
# widepair.sh: test windows that can't go narrower than 875, on a laptop's 1480 points. Two of them should be stacked;
# with a plain window as well they should share a column; three can't all fit, but none should be off the screen; and
# one that's minimised and restored should have its room at once. Other windows are minimised meanwhile, then restored.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/twide
others=($(window-tiler list-windows --all --format '%{window-id} %{window-layout}' | awk '$2!="floating"{print $1}'))
showing=($(./bin/wins | awk '$3==1{print $1}')); others=(${others:*showing})
finish() { echo quit >> $A/c; sleep 0.5; pkill -f "$A/twide"; (( $#others )) && ./bin/unmin $others; rm -rf $A }
trap finish EXIT
for w in $others; do window-tiler macos-native-minimize --window-id $w; done; sleep 1.5
($A/twide $A/c $A/l >/dev/null 2>&1 &); sleep 1
show() { echo "-- $1"; ./bin/wins | grep twide | awk '$3==1{print "   ",$1": "$4,$5,$6,$7,"right="$4+$6}' | sort; }
echo "open minw=875" >> $A/c; sleep 1; echo "open minw=875" >> $A/c; sleep 4; show "two wide: stacked"
echo open >> $A/c; sleep 2; show "and a plain one: the wide ones share a column"
echo "open minw=875" >> $A/c; sleep 4; show "three wide and a plain one: none past 1488"
ids=($(grep '^open' $A/l | awk '{print $2}')); echo "close $ids[4]" >> $A/c; sleep 1.5
echo "min $ids[1]" >> $A/c; sleep 1.5; show "one wide minimised"
echo "unmin $ids[1]" >> $A/c; sleep 1.2; show "1.2 s after it's restored"
echo "close $ids[1]" >> $A/c; sleep 1.5; show "it's closed: side by side"
