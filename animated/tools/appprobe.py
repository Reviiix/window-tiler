#!/usr/bin/env python3
"""appprobe.py [app names...]: how real apps take to being tiled.

Launches each named app that isn't already running (never one that is), next to test windows on the laptop screen,
and records what Window Tiler did with its window in a half tile and in a quarter tile: tiled or floating, the size it
ended up, whether it overhangs its tile or the screen. Then quits the app. Results go to runs/appprobe-<stamp>.txt.
"""
import os, sys, time, subprocess
import matrix as m

DEFAULT = ['TextEdit', 'Calculator', 'Dictionary', 'Font Book', 'Chess', 'Stickies', 'Clock', 'Shortcuts', 'Automator',
           'Script Editor', 'Console', 'Disk Utility', 'Activity Monitor', 'System Information', 'Digital Color Meter',
           'Grapher', 'ColorSync Utility', 'QuickTime Player', 'Image Capture', 'Calendar', 'Contacts', 'Notes',
           'Reminders', 'Terminal', 'Audio MIDI Setup', 'Screen Sharing', 'Tips', 'Voice Memos', 'Freeform', 'Preview',
           'VLC', 'mGBA']
MON = 2


def running(name):
    return m.sh('osascript', '-e', f'application "{name}" is running').strip() == 'true'


def windows_of(name):
    t, b = m.tree(), m.bounds()
    return {i: (w, b.get(i)) for i, w in t.items() if w['app'].lower() == name.lower() and b.get(i)}


def describe(name, vis):
    out = []
    for i, (w, r) in sorted(windows_of(name).items()):
        x, y, wd, ht = r['rect']
        off = x < vis[0] - 1 or y < vis[1] - 1 or x + wd > vis[0] + vis[2] + 1 or y + ht > vis[1] + vis[3] + 1
        out.append(f"{w['layout']} mon{w['mon']} {int(wd)}x{int(ht)} at {int(x)},{int(y)}{' OFF-SCREEN' if off and r['on'] else ''}{'' if r['on'] else ' (hidden)'}")
    return '; '.join(out) or 'no window'


def main():
    names = sys.argv[1:] or DEFAULT
    stamp = time.strftime('%m%d-%H%M%S')
    run_dir = os.path.join(m.HERE, 'runs', f'appprobe-{stamp}')
    os.makedirs(run_dir, exist_ok=True)
    out = open(os.path.join(m.HERE, 'runs', f'appprobe-{stamp}.txt'), 'w')
    def log(s):
        print(s, flush=True); out.write(s + '\n'); out.flush()
    vis = m.screens()[MON - 1]['visible']
    app = m.App('tprobe', run_dir)
    m.tiler('focus-monitor', str(MON))
    first = app.send('open').split()[1]
    time.sleep(1.2)
    log(f'laptop tiles: half 736x857, quarter 736x424 (visible {tuple(int(v) for v in vis)})')
    for name in names:
        if running(name):
            log(f'{name:22} | already running: left alone'); continue
        m.tiler('focus', '--window-id', first)
        subprocess.run(['open', '-a', name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        end = time.time() + 8
        while time.time() < end and not windows_of(name):
            time.sleep(0.4)
        time.sleep(3.0)
        half = describe(name, vis)
        extra = [app.send('open').split()[1], app.send('open').split()[1]]
        time.sleep(3.2)
        quarter = describe(name, vis)
        mine = {int(first), *map(int, extra)}
        b = m.bounds()
        others = '; '.join(f"{int(b[i]['rect'][2])}x{int(b[i]['rect'][3])} at {int(b[i]['rect'][0])},{int(b[i]['rect'][1])}" for i in sorted(mine) if i in b)
        log(f'{name:22} | half: {half} | quarter: {quarter} | test windows: {others}')
        m.sh('osascript', '-e', f'tell application "{name}" to quit', timeout=6)
        for w in extra:
            app.send(f'close {w}', wait=False)
        end = time.time() + 5
        while time.time() < end and running(name):
            time.sleep(0.4)
        if running(name):
            m.sh('pkill', '-x', name); log(f'{name:22} | had to be told twice to quit')
        time.sleep(1.2)
    app.quit()
    out.close()


if __name__ == '__main__':
    main()
