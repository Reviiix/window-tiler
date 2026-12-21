#!/bin/zsh
# leaststale.sh [minw=875] [minh=300] [real]: two test windows share the Dock's screen, one of which can't go below the
# given size, so it's given more than its half. Then its app lets it go smaller, as when it was only stuck at that size
# for a moment. Within 25 s the two should be the same size. With "real" the limit stays: it should keep the room it
# needs, and never be seen changing size (sampled every 20 ms or so).
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tstale; ($A/tstale $A/c $A/l >/dev/null 2>&1 &); sleep 1
size() { ./bin/wins | awk -v w=$1 '$1==w {print $6"x"$7}'; }
echo "open minw=${1:-875} minh=${2:-300}" >> $A/c; sleep 1.5; echo open >> $A/c; sleep 4
ids=($(grep '^open' $A/l | awk '{print $2}'))
echo "-- limit learned: $(size $ids[1]) beside $(size $ids[2])"
[[ $3 == real ]] || echo "limit $ids[1]" >> $A/c
start=$SECONDS; seen=()
while (( SECONDS - start < 25 )); do
    seen+=($(size $ids[1])); sleep 0.02
    [[ $3 != real && ${seen[-1]%x*} == ${$(size $ids[2])%x*} ]] && break
done
sleep 1; echo "-- $((SECONDS - start)) s later: $(size $ids[1]) beside $(size $ids[2])"
[[ $3 == real ]] && echo "-- sizes seen meanwhile: ${(@u)seen}  (should be one)"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tstale"; rm -rf $A
