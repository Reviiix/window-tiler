#!/bin/zsh
# minkeep.sh: three test windows on the laptop. One goes, another is minimised, and the first comes back. The minimised one
# should be left out of the tiles, with the other two sharing the screen between them. Other windows are minimised
# meanwhile, then restored.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tkeep
others=($(window-tiler list-windows --all --format '%{window-id} %{window-layout}' | awk '$2!="floating"{print $1}'))
showing=($(./bin/wins | awk '$3==1{print $1}')); others=(${others:*showing})
finish() { echo quit >> $A/c; sleep 0.5; pkill -f "$A/tkeep"; (( $#others )) && ./bin/unmin $others; rm -rf $A }
trap finish EXIT
for w in $others; do window-tiler macos-native-minimize --window-id $w; done; sleep 1.5
($A/tkeep $A/c $A/l >/dev/null 2>&1 &); sleep 1
for i in 1 2 3; do echo open >> $A/c; sleep 1.2; done; sleep 1
ids=($(grep '^open' $A/l | awk '{print $2}'))
tiled() { window-tiler list-windows --all --format '%{window-id} %{app-name} %{window-layout}' | awk '/tkeep/ && /tiles/ {print $1}' | sort | xargs }
frames() { ./bin/wins | awk '$3==1 && /tkeep/{print "   "$1": "$4,$5,$6,$7}' | sort }
start=$(wc -l < ~/.window-tiler.log)
echo "-- open: $ids; tiled: $(tiled)"
echo "out $ids[1]" >> $A/c; sleep 2.5; echo "-- $ids[1] gone; tiled: $(tiled)"
echo "min $ids[2]" >> $A/c; sleep 2; echo "-- $ids[2] minimised; tiled: $(tiled)"
echo "in $ids[1]" >> $A/c; sleep 3; now=$(tiled); echo "-- $ids[1] back; tiled: $now"; frames
want=$(print -l $ids[1] $ids[3] | sort | xargs)
[ "$now" = "$want" ] && echo "-- right: the minimised one has no tile" || echo "-- WRONG: should be $want"
sed -n "$((start + 1)),\$p" ~/.window-tiler.log | grep -E " is gone$|had gone and is back" | sed 's/^/   log: /'
