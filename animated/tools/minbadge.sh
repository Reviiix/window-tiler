#!/bin/zsh
# minbadge.sh: a test app with one window. Its Dock icon should have a screen number badge while the window shows, none
# while it's minimised (it comes back on the Dock's screen, so there's no screen to show), and one again once restored.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A; cp bin/testapp $A/tminb; ($A/tminb $A/c $A/l >/dev/null 2>&1 &); sleep 1.5
echo open >> $A/c; sleep 2.5; w=$(grep '^open' $A/l | awk '{print $2}')
badge() {
    x=${${=$(./bin/dockicon tminb)}[1]}; b=""
    for l in "${(@f)$(./bin/badges)}"; do [[ -n $l ]] && (( ${${=l}[1]} > x - 30 && ${${=l}[1]} < x )) && b=$l; done
    print -r -- "-- $1: badge ${b:-none}  (should be $2)"
}
badge "window $w showing" "one"
echo "min $w" >> $A/c; sleep 2.5; badge "minimised" "none"
echo "unmin $w" >> $A/c; sleep 3; badge "restored" "one"
echo quit >> $A/c; sleep 0.5; pkill -f "$A/tminb"; rm -rf $A
