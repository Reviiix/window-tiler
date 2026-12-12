#!/bin/zsh
# report.sh [--titles] [log lines=150]: everything a bug report needs about the current state, as Markdown for the
# "Report" field of the bug report form. Pipe it to pbcopy. Window titles are left out unless --titles is given (they
# can name private documents, repositories and pages).
cd ${0:A:h}
titles=0; [[ $1 == --titles ]] && { titles=1; shift }
lines=${1:-150}
cli=$(command -v window-tiler || echo "/Applications/Window Tiler.app/Contents/MacOS/window-tiler")
section() { print; print "### $1"; print; print '```'; }
close_block() { print '```' }

print "Report taken $(date '+%Y-%m-%d %H:%M:%S %Z')"
section "Versions"
"$cli" --version 2>&1
sw_vers 2>/dev/null | tr '\n' ' '; print
print "Mac: $(sysctl -n hw.model 2>/dev/null)"
close_block

section "Screens (top-left origin; window-tiler monitor id, name, main)"
"$cli" list-monitors --format '%{monitor-id} | %{monitor-name} | main=%{monitor-is-main}' 2>&1
osascript -l JavaScript -e '
ObjC.import("AppKit");
const screens = $.NSScreen.screens.js; const mainH = screens[0].frame.size.height;
screens.map(s => { const f = s.frame, v = s.visibleFrame;
  const top = mainH - f.origin.y - f.size.height;
  return `${s.localizedName.js}: frame ${f.origin.x},${top} ${f.size.width}x${f.size.height}, visible height ${v.size.height}, ${s.maximumFramesPerSecond} Hz`;
}).join("\n")' 2>&1
print "Displays have separate Spaces: $(defaults read com.apple.spaces spans-displays 2>/dev/null | sed 's/1/off/; s/0/on/')"
print "Dock minimises into app icon: $(defaults read com.apple.dock minimize-to-application 2>/dev/null | sed "s/1/on/; s/0/off/" || print off)"
close_block

section "Windows (window-tiler's view: id | app | bundle | layout | monitor | workspace | full screen$( (( titles )) && print ' | title'))"
fmt='%{window-id} | %{app-name} | %{app-bundle-id} | %{window-layout} | mon %{monitor-id} | ws %{workspace} | fs %{window-is-fullscreen}'
(( titles )) && fmt="$fmt | %{window-title}"
"$cli" list-windows --all --format "$fmt" 2>&1
close_block

if [[ -x bin/wins ]]; then
  section "Windows on screen (window server: id pid on-screen x y w h owner)"
  ./bin/wins 2>/dev/null | awk '$3==1 && $8 != "Window_Server" && $8 != "Dock"'
  close_block
fi

section "Config (~/.window-tiler.toml, comments left out)"
config=~/.window-tiler.toml; [[ -f $config ]] || config=${XDG_CONFIG_HOME:-~/.config}/window-tiler/window-tiler.toml
[[ -f $config ]] && grep -v '^\s*#' "$config" | grep -v '^\s*$' || print "(no config file)"
close_block

section "Debug log (last $lines lines)"
if [[ -f ~/.window-tiler.log ]]; then
  tr -d '\000' < ~/.window-tiler.log | tail -n $lines
  print "(times are seconds within the day's clock, mod 100000; now: $(python3 -c 'import time; print("%.3f" % (time.time() % 100000))'))"
else
  print "(off: touch ~/.window-tiler.log and restart Window Tiler to turn it on)"
fi
close_block
