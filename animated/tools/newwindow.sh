#!/bin/zsh
# newwindow.sh [n=4]: opens test windows one at a time, focus on each screen in turn, and prints where each was drawn as
# it opened, with the debug log's clock. A new window should be in sight where its app put it for no more than a frame
# or two (it's hidden until it has a tile), then grow into its tile from a strip, with nothing in between.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tnewz; ($A/tnewz $A/c $A/l >/dev/null 2>&1 &); sleep 1
monitors=(3 2 1); for i in $(seq ${1:-4}); do
  m=${monitors[$(( (i - 1) % 3 + 1 ))]}; window-tiler focus-monitor $m 2>/dev/null; sleep 0.6
  (TRACKALL_START=1 ./bin/trackall 2500 4 > $A/t 2>/dev/null &); sleep 0.2
  echo open >> $A/c; sleep 2.6
  id=$(grep '^open' $A/l | tail -1 | awk '{print $2}'); s=$(awk '/^# start/ {print $3}' $A/t)
  print -r -- "-- window $id, opened with focus on monitor $m"
  awk -v w=$id -v s=$s '$2==w {x=$4; y=$5; if (n++ == 0 || (x-px)^2+(y-py)^2 > 400) { if (n == 1) hidden = $4 >= 1490 && $5 >= 860; if (n > 1 && !shown) { if (hidden) print "     (never in sight where its app put it)"; else printf "     (in sight where its app put it for %d ms)\n", ($1 - t0); shown=1 } printf "    %.3f drawn at %s %s %sx%s\n", s + $1/1000, $4, $5, $6, $7; t0=$1 } px=x; py=y}' $A/t
  grep "new window=$id " ~/.window-tiler.log | tail -1 | cut -c1-140 | sed 's/^/    /'
  echo "close $id" >> $A/c; sleep 1.5
done
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tnewz"; rm -rf $A
