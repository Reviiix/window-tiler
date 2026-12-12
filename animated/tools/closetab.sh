#!/bin/zsh
# closetab.sh [monitor=2] [focus=same|other] [tabs=4] [rounds=1]: a tab group beside a plain window, then the front
# tab is closed one at a time until one is left. The tab that comes forward should be the group's size from the first
# frame it shows: prints, for each close, the smallest size any of the group's tabs showed while the next came forward.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tclosez; cp bin/testapp $A/tsidez
($A/tclosez $A/c $A/l >/dev/null 2>&1 &); ($A/tsidez $A/c2 $A/l2 >/dev/null 2>&1 &); sleep 1
m=${1:-2}; focus=${2:-same}; tabs=${3:-4}; rounds=${4:-1}; other=$(( m % 3 + 1 ))
for r in $(seq $rounds); do
  window-tiler focus-monitor $m 2>/dev/null; : > $A/l
  echo "open tabs=1" >> $A/c; sleep 1.5
  for i in $(seq $(( tabs - 1 ))); do echo "open tabs=1" >> $A/c; sleep 1.2; done
  [[ -s $A/l2 ]] || { echo open >> $A/c2; sleep 2; }
  sleep 1
  for k in $(seq $(( tabs - 1 ))); do
    front=$(./bin/wins | awk '$3==1 && /tclosez/ {print $1; exit}')
    tile=($(./bin/wins | awk -v f=$front '$1==f {print $4, $5, $6, $7}'))
    [[ $focus == other ]] && window-tiler focus-monitor $other 2>/dev/null
    ./bin/trackall 1800 3 > $A/t 2>/dev/null & sleep 0.1
    echo "close $front" >> $A/c; wait
    echo "-- round $r close $k (tab $front, tile $tile): $(awk '/tclosez/ {print $4, $5, $6, $7}' $A/t | sort -u | awk -v w=${tile[3]} -v h=${tile[4]} '$3<w-4 || $4<h-4' | sort -n -k3 -k4 | head -3 | tr '\n' ';')"
  done
  echo "close $(./bin/wins | awk '/tclosez/ {print $1; exit}')" >> $A/c; sleep 1.5
done
echo quit >> $A/c; echo quit >> $A/c2; sleep 0.5; pkill -f "$A/tclosez"; pkill -f "$A/tsidez"; rm -rf $A
