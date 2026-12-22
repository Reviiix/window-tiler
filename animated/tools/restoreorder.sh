#!/bin/zsh
# restoreorder.sh: four test windows on the laptop, three of them minimised and brought back one at a time, in several
# orders: each time all four should end up where they were. Other windows are minimised meanwhile, then restored.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tback
others=($(window-tiler list-windows --all --format '%{window-id} %{window-layout}' | awk '$2!="floating"{print $1}'))
showing=($(./bin/wins | awk '$3==1{print $1}')); others=(${others:*showing})
finish() { echo quit >> $A/c; sleep 0.5; pkill -f "$A/tback"; (( $#others )) && ./bin/unmin $others; rm -rf $A }
trap finish EXIT
for w in $others; do window-tiler macos-native-minimize --window-id $w; done; sleep 1.5
($A/tback $A/c $A/l >/dev/null 2>&1 &); sleep 1
for i in 1 2 3 4; do echo open >> $A/c; sleep 1.2; done; sleep 1
ids=($(grep '^open' $A/l | awk '{print $2}'))
frames() { ./bin/wins | awk '$3==1 && /tback/{print $1": "$4,$5,$6,$7}' | sort }
before=$(frames); print -r -- "$before"
for try in "123 123" "123 321" "123 213" "412 142" "341 413"; do
    for i in ${(s::)${try% *}}; do echo "min $ids[$i]" >> $A/c; sleep 0.9; done; sleep 0.5
    for i in ${(s::)${try#* }}; do echo "unmin $ids[$i]" >> $A/c; sleep 1.1; done; sleep 0.8
    after=$(frames)
    if [ "$after" = "$before" ]; then echo "-- minimised ${try% *}, restored ${try#* }: all back where they were"
    else echo "-- minimised ${try% *}, restored ${try#* }: MOVED"; print -r -- "$after"; fi
done
