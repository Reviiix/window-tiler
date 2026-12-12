#!/bin/zsh
# disabled.sh [monitor=2]: with Window Tiler disabled, windows should behave as macOS alone has them: a dragged or
# resized window stays where it's left, a new window opens where its app puts it, a closed window's neighbours don't
# move, a minimised window comes back where it was. Then it's enabled again and the screen should be tiled again.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/toffz; ($A/toffz $A/c $A/l >/dev/null 2>&1 &); sleep 1
window-tiler focus-monitor ${1:-2} 2>/dev/null; echo open >> $A/c; sleep 1.2; echo open >> $A/c; sleep 2
ids=($(grep '^open' $A/l | awk '{print $2}'))
show() { print -r -- "-- $1"; ./bin/wins | awk '$3==1 && /toffz/ {print "    "$1": "$4,$5,$6,$7}' | sort; }
show "tiled, enabled"
window-tiler enable off 2>/dev/null; sleep 1; show "disabled"
r=($(./bin/wins | awk -v w=${ids[1]} '$1==w {print $4, $5, $6, $7}'))
./bin/drag $((r[1] + r[3] / 2)) $((r[2] + 12)) $((r[1] + r[3] / 2 + 150)) $((r[2] + 112)) 400 150 >/dev/null; sleep 2
show "${ids[1]} dragged 150 right, 100 down: should stay there"
r=($(./bin/wins | awk -v w=${ids[1]} '$1==w {print $4, $5, $6, $7}'))
./bin/drag $((r[1] + 1)) $((r[2] + 1)) $((r[1] + 151)) $((r[2] + 101)) 400 150 >/dev/null; sleep 2
show "${ids[1]} resized from its top-left corner 150 narrower, 100 shorter: should stay so"
echo "open w=500 h=300" >> $A/c; sleep 2; show "new window opened: should be 500x300 where the app put it"
echo "close ${ids[2]}" >> $A/c; sleep 2; show "${ids[2]} closed: the others shouldn't move"
echo "min ${ids[1]}" >> $A/c; sleep 1.5; echo "unmin ${ids[1]}" >> $A/c; sleep 2; show "${ids[1]} minimised and restored: back where it was"
r=($(./bin/wins | awk -v w=${ids[1]} '$1==w {print $4, $5, $6, $7}'))
# macOS's own tiling: a window dragged to a screen's left edge and held there fills the left half on release.
left=$(window-tiler list-monitors --format '%{monitor-id}' 2>/dev/null >/dev/null; osascript -l JavaScript -e 'ObjC.import("AppKit"); const s=$.NSScreen.screens.js; const mh=s[0].frame.size.height; const p=$.NSEvent.mouseLocation; const m=s.find(x=>p.x>=x.frame.origin.x&&p.x<x.frame.origin.x+x.frame.size.width&&p.y>=x.frame.origin.y&&p.y<=x.frame.origin.y+x.frame.size.height)||s[0]; `${m.frame.origin.x}`')
./bin/drag $((r[1] + r[3] / 2)) $((r[2] + 12)) $((left + 1)) $((r[2] + 200)) 600 1200 >/dev/null; sleep 2
show "${ids[1]} dragged to its screen's left edge and held: macOS should give it the left half"
window-tiler enable on 2>/dev/null; sleep 2.5; show "enabled again: tiled"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/toffz"; rm -rf $A
