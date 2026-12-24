#!/bin/zsh
# tallone.sh: a window that won't go lower than 600, as WhatsApp's (but narrower: 700), among ones that won't go lower
# than 400, as Claude's: on the laptop it can't be stacked with one. With two of them it should get a column to itself. Its app is
# opened twice: the second time its limit is known from the first, so nothing should lie over anything even at first.
# It gives way to a third low one (see giveway.sh). Restored where there are three, it should fill the screen with a red
# outline and the others be minimised. Other windows are minimised meanwhile, then restored.
cd ${0:A:h}; A=/tmp/tapp-$$; mkdir -p $A
bundle() { # name, id
    mkdir -p $A/$1.app/Contents/MacOS; cp bin/testapp $A/$1.app/Contents/MacOS/$1
    /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $2" -c "Add :CFBundleExecutable string $1" \
      -c "Add :CFBundleName string $1" -c "Add :CFBundlePackageType string APPL" $A/$1.app/Contents/Info.plist >/dev/null
}
others=($(window-tiler list-windows --all --format '%{window-id} %{window-layout}' | awk '$2!="floating"{print $1}'))
showing=($(./bin/wins | awk '$3==1{print $1}')); others=(${others:*showing})
finish() { for n in 1 2 3 4; do echo quit >> $A/c$n; done; sleep 0.5; pkill -f "$A/"; (( $#others )) && ./bin/unmin $others; rm -rf $A }
trap finish EXIT
for w in $others; do window-tiler macos-native-minimize --window-id $w; done; sleep 1.5
bundle ttall1 local.ttall1; for n in 2 3 4; do bundle tlow$n local.tlow$n; done
start() { a=($A/*$1.app); ($a/Contents/MacOS/${a:t:r} $A/c$1 $A/l$1 >/dev/null 2>&1 &) }
for n in 1 2 3 4; do start $n; done
for n in 1 2 3 4; do for i in {1..100}; do grep -q ^ready $A/l$n 2>/dev/null && break; sleep 0.1; done; done; sleep 0.5
do_() { echo "$2" >> $A/c$1 }
id() { grep '^open' $A/l$1 | awk '{print $2; exit}' }
outline() { ./bin/wins floating | grep -q Window_Tiler && echo "red outline" || echo "no outline" }
overlaps() { # any two of the test windows showing lie over each other
    ./bin/wins | awk '$3==1 && /ttall|tlow/{n++; x[n]=$4; y[n]=$5; w[n]=$6; h[n]=$7}
        END{for(i=1;i<=n;i++)for(j=i+1;j<=n;j++) if (x[i]+w[i]>x[j]+4 && x[j]+w[j]>x[i]+4 && y[i]+h[i]>y[j]+4 && y[j]+h[j]>y[i]+4) o=1; print o ? "OVERLAP" : "no overlap"}'
}
show() { echo "-- $1 ($(outline), $(overlaps))"; ./bin/wins | awk '$3==1 && /ttall|tlow/{print "   ",$1": "$4,$5,$6,$7,$8}' | sort }
# (Heights are without the title bar, which adds 32.)
low="open minw=600 minh=368"
do_ 2 $low; sleep 1.2; do_ 3 $low; sleep 2; show "two low ones"
tall="open w=700 h=568 minw=700 minh=568"
do_ 1 $tall; sleep 5; show "5 s after the tall one opened: a column to itself"
do_ 1 quit; sleep 1.5; rm $A/c1 $A/l1; start 1; sleep 1.5
do_ 1 $tall; sleep 0.8; show "0.8 s after its app was opened again: a column to itself already"
sleep 3; show "3 s later: the same"
do_ 4 $low; sleep 2.5; show "a third low one ($(id 4)): the tall one gives way, no outline left"
sleep 1; do_ 1 "unmin $(id 1)"; sleep 1.3; show "the tall one restored: it fills the screen, red outline"; sleep 2
do_ 2 "unmin $(id 2)"; sleep 2; show "a low one restored: it has the screen, no outline"
