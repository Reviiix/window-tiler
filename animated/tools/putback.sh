#!/bin/zsh
# putback.sh <window id>:<monitor id>...: un-minimises windows a test minimised and puts each back on its screen. One at a
# time: a restored window comes to the Dock's screen first, and several at once there can be too many to fit, so some of
# them would be minimised again to make room.
cd ${0:A:h}
for it in $@; do
    w=${it%:*}; m=${it#*:}
    window-tiler list-windows --all --format '%{window-id} %{window-layout}' | grep -q "^$w .*tiles" || { ./bin/unmin $w > /dev/null; sleep 1.2 }
    window-tiler move-node-to-monitor --window-id $w $m 2>/dev/null; sleep 0.5
done
