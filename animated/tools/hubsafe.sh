# hubsafe.sh: for the scripts that open stand-in Unity editors, to source. The last editor to quit takes a Unity Hub that
# shows no window with it, and an editor filling the screen minimises a Hub on it. So with the Hub open and no real
# editor, they only run if the Hub's window is showing on another screen than the first (the laptop).
if pgrep -f "Unity Hub.app/Contents/MacOS/Unity Hub$" >/dev/null && ! pgrep -f "Unity.app/Contents/MacOS/Unity" >/dev/null; then
    ./bin/wins | awk '$1=="screen" && $2==1{x=$3; y=$4; w=$5; h=$6}
        /Unity_Hub/ && $3==1{cx=$4+$6/2; cy=$5+$7/2; if (cx<x || cx>=x+w || cy<y || cy>=y+h) safe=1} END{exit !safe}' ||
        { echo "close Unity Hub first, or move its window to another screen"; exit 1 }
fi
