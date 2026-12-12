#!/bin/zsh
# dragacross.sh [monitor=2] [ms=1500] [extra=1]: a test window beside `extra` others is dragged by its title bar from
# the middle of its tile to the far side of the screen, slowly. Prints how far the window was behind the pointer at
# each point of the way: it should follow the pointer the whole way, with no place where it stops.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tdragq; ($A/tdragq $A/c $A/l >/dev/null 2>&1 &); sleep 1
m=${1:-2}; window-tiler focus-monitor $m 2>/dev/null
for i in $(seq ${3:-1}); do echo open >> $A/c; sleep 1.2; done
echo open >> $A/c; sleep 2.5; w=$(grep '^open' $A/l | tail -1 | awk '{print $2}')
r=($(./bin/wins | awk -v w=$w '$1==w {print $4, $5, $6, $7}')); sx=$((r[1] + r[3] / 2)); sy=$((r[2] + 12))
scr=($(window-tiler list-monitors --format '%{monitor-id}' 2>/dev/null))
# to the other side: if it's on the left half go right, else left
if (( sx < 760 && m == 2 )) || (( m != 2 && r[1] < (m == 1 ? -600 : 1300) )); then ex=$((sx + 1000)); else ex=$((sx - 1000)); fi
echo "window $w at ${r[*]}; dragging from $sx,$sy to $ex,$sy over ${2:-1500} ms"
./bin/follow $w $(( ${2:-1500} + 1500 )) 2 > $A/t & sleep 0.1
./bin/drag $sx $sy $ex $sy ${2:-1500} 300 >/dev/null; wait
# offset = how far the window's left edge is from where the pointer says it should be (0 all the way when it follows)
awk -v x0=${r[1]} -v sx=$sx 'NR==1 {print "first: " $0} { off = ($4 - x0) - ($2 - sx); if (off != lastoff) { print $1" ms pointer "$2" window x "$4" w "$6"  behind by " off; lastoff = off } }' $A/t | awk 'NR<3 || ($NF+0 > 8 || $NF+0 < -8)' | head -40
./bin/wins | awk '$3==1 && /tdragq/ {print "   end:", $1, $4, $5, $6, $7}'
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tdragq"; rm -rf $A
