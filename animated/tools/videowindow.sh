#!/bin/zsh
# videowindow.sh [app="Brave Business"]: a video in a window of its own. Uses a throwaway copy of that Brave with a
# temporary profile (yours isn't touched) and a small extension that moves a tab to a bare window as Windowed does.
# Alone on the Dock's screen that window should fill it with no gaps; beside a plain window, it should have them.
# (Give or take a point of height: macOS often stops a window one short of the Dock, whoever asks for more.) A
# window opened by a page (with an address bar) should keep its gaps when it's alone. Minimises the windows that are
# open on that screen, and puts them back.
cd ${0:A:h}; app=${1:-Brave Business}; A=$(mktemp -d /private/tmp/videowindow-XXXX); mkdir $A/ext $A/www
print -r -- '{"manifest_version":3,"name":"t","version":"1","permissions":["tabs"],"background":{"service_worker":"b.js"}}' > $A/ext/manifest.json
print -r -- 'chrome.tabs.onUpdated.addListener(async (id, change, tab) => {
  const from = await chrome.windows.get(tab.windowId)
  if (change.url?.endsWith("#popup") && from.type === "normal")
    chrome.windows.create({ tabId: id, type: "popup", focused: true, left: from.left + 60, top: from.top + 80, width: 900, height: 600 }) })' > $A/ext/b.js
print -r -- '<!doctype html><title>video test</title><body style="background:#c33"><script>
if (location.search == "?popup") setTimeout(() => location.hash = "popup", 1500)
if (location.search == "?open") setTimeout(() => open("/v.html", "x", "width=600,height=500"), 1500)</script>' > $A/www/v.html
python3 -I -m http.server 8931 --bind 127.0.0.1 -d $A/www >/dev/null 2>&1 & server=$!
brave() { open -n "/Applications/$app.app" --args --user-data-dir=$A/p --no-first-run --no-default-browser-check --use-mock-keychain --disable-popup-blocking --load-extension=$A/ext --disable-features=DisableLoadExtensionCommandLineSwitch "$@"; }
pid() { pgrep -f -- "MacOS/Brave Browser --user-data-dir=$A/p" | head -1; }
windows() { window-tiler list-windows --all --format '%{app-pid} %{window-id}' | awk -v p=$(pid) '$1==p {print $2}'; }
frame() { ./bin/wins | awk -v w=$1 '$1==w {print $4, $5, $6, $7}'; }
await() { for i in {1..40}; do [ "$(windows | grep -c .)" -ge $1 ] && break; sleep 0.25; done; }
visible=$(./bin/wins | awk '$1=="screen" && $3==0 && $4==0 {print $9, $10, $11, $12}')
open=($(./bin/wins | awk '$3==1 && $7>100 && $1!="screen" && $4+$6/2>=0 && $4+$6/2<1496 && $5+$7/2>=0 && !/Window_Tiler/ {print $1}'))
for w in $open; do window-tiler macos-native-minimize --window-id $w; done; sleep 1

brave "http://127.0.0.1:8931/v.html?popup"; await 1; sleep 4.5; w=$(windows)
print -r -- "-- video alone: $(frame $w) (should be $visible, or 1 less high)"
./bin/testapp $A/c $A/l & t=$!; sleep 1; echo "open 600 400" >> $A/c; sleep 2.5
print -r -- "-- beside another window: $(frame $w) (should have gaps)"
echo quit >> $A/c; sleep 2.5
print -r -- "-- alone again: $(frame $w) (should be $visible, or 1 less high)"
window-tiler close --window-id $w; sleep 2; [ -n "$(pid)" ] && kill $(pid) && sleep 1
brave "http://127.0.0.1:8931/v.html?open"; await 2; sleep 2; list=($(windows)); new=${list[(r)$(print -l $list | sort -n | tail -1)]}
for x in $list; do [ $x = $new ] || window-tiler macos-native-minimize --window-id $x; done; sleep 2
print -r -- "-- opened by a page, alone: $(frame $new) (should have gaps)"
[ -n "$(pid)" ] && kill $(pid); kill $server; sleep 1; rm -rf $A
for w in $open; do ./bin/unmin $w; sleep 1; done
