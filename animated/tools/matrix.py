#!/usr/bin/env python3
"""matrix.py [--seed N] [--steps N] [--only a,b,c] [--keep]

Drives the Window Tiler with a random walk of window actions on test apps (and, with --real, Terminal and
TextEdit), and after every action checks:
  - layout: every tiled window on a screen sits exactly on one tile of that screen's 1-4 window shape;
  - motion: no window that should slide jumps, edges don't go back and forth, everything settles quickly.
Results go to runs/<stamp>/ (log.txt, one trace per step, summary at the end). Needs bin/ built (see README).
Only windows the run opened are closed afterwards.
"""
import argparse, os, random, shutil, subprocess, sys, time, collections

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(HERE, 'bin')
GAP = 8
TILED = ('h_tiles', 'v_tiles', 'h_accordion', 'v_accordion')

# kind -> options for `open`, and how exact its size must be
KINDS = {
    'plain': '',
    'small': 'w=300 h=200',
    'huge': 'w=1700 h=1000',
    'grid': 'incw=7 inch=15',            # snaps like Terminal
    'wide': 'minw=820 minh=300',         # can't be as narrow as half the laptop screen
    'tall': 'minw=300 minh=620',         # can't be as short as a quarter
    'capped': 'maxw=560 maxh=460',       # can't fill a tile
    'slow': 'slow=28',                   # heavy redraw
    'slower': 'slow=70',
    'late': 'late=140',                  # applies frames late
    'tabs': 'tabs=1',
}


def sh(*cmd, timeout=10):
    try:
        return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=timeout, text=True).stdout
    except subprocess.TimeoutExpired:
        return ''


def tiler(*args):
    return sh('window-tiler', *args)


class App:
    def __init__(self, name, run_dir):
        self.name = name
        self.exe = os.path.join(run_dir, 'apps', name)
        os.makedirs(os.path.dirname(self.exe), exist_ok=True)
        shutil.copy(os.path.join(BIN, 'testapp'), self.exe)
        self.cmd = os.path.join(run_dir, f'{name}.cmd')
        self.log = os.path.join(run_dir, f'{name}.log')
        self.proc = subprocess.Popen([self.exe, self.cmd, self.log], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.lines = 0
        self.wait_line()  # ready

    def wait_line(self, timeout=4.0):
        end = time.time() + timeout
        while time.time() < end:
            try:
                lines = open(self.log).read().split('\n')[:-1]
            except FileNotFoundError:
                lines = []
            if len(lines) > self.lines:
                self.lines += 1
                return lines[self.lines - 1]
            time.sleep(0.01)
        return ''

    def send(self, line, wait=True):
        with open(self.cmd, 'a') as f:
            f.write(line + '\n')
        return self.wait_line() if wait else ''

    def quit(self):
        try:
            self.send('quit', wait=False)
            self.proc.wait(timeout=3)
        except Exception:
            self.proc.kill()


def screens():
    out = []
    for line in sh(os.path.join(BIN, 'wins')).split('\n'):
        if line.startswith('screen '):
            p = line.split()
            out.append({'frame': tuple(map(float, p[2:6])), 'visible': tuple(map(float, p[8:12])), 'hz': int(p[13])})
    out.sort(key=lambda s: (s['frame'][0], s['frame'][1]))  # Window Tiler's monitor order
    return out


def bounds():
    res = {}
    for line in sh(os.path.join(BIN, 'wins')).split('\n'):
        p = line.split()
        if len(p) >= 8 and p[0].isdigit():
            res[int(p[0])] = {'pid': int(p[1]), 'on': p[2] == '1', 'rect': tuple(map(float, p[3:7])), 'owner': p[7]}
    return res


def tree():
    res = {}
    for line in tiler('list-windows', '--all', '--format', '%{window-id}|%{monitor-id}|%{window-layout}|%{app-name}').split('\n'):
        p = line.split('|')
        if len(p) >= 4 and p[0].strip().isdigit():
            res[int(p[0])] = {'mon': int(p[1]) if p[1].strip().isdigit() else 0, 'layout': p[2].strip(), 'app': p[3].strip()}
    return res


def tiles(visible, n):
    """Allowed shapes for n windows: a list of lists of rects (x, y, w, h)."""
    x, y, w, h = visible[0] + GAP, visible[1] + GAP, visible[2] - 2 * GAP, visible[3] - 2 * GAP
    cw, rh = (w - GAP) / 2, (h - GAP) / 2
    x2, y2 = x + cw + GAP, y + rh + GAP
    full = (x, y, w, h)
    L, R = (x, y, cw, h), (x2, y, cw, h)
    LT, LB, RT, RB = (x, y, cw, rh), (x, y2, cw, rh), (x2, y, cw, rh), (x2, y2, cw, rh)
    return {1: [[full]], 2: [[L, R]], 3: [[L, RT, RB], [LT, LB, R]], 4: [[LT, LB, RT, RB]]}.get(n, [])


def fits(kind, rect, tile):
    """Does a window of this kind count as sitting on this tile?"""
    dx, dy, dw, dh = (rect[i] - tile[i] for i in range(4))
    if abs(dx) > 2 or abs(dy) > 2:
        # a window with a minimum size may overhang, but its top left corner is still the tile's
        return False
    if kind in ('plain', 'small', 'huge', 'slow', 'slower', 'late', 'tabs'):
        return abs(dw) <= 2 and abs(dh) <= 2
    if kind == 'grid':
        # the test app's grid rounds to the nearest cell, so up to half a cell over (still inside the gap) or under
        return -8 <= dw <= 4 and -16 <= dh <= 8
    if kind in ('wide', 'tall'):
        return dw >= -2 and dh >= -2
    if kind == 'capped':
        return dw <= 2 and dh <= 2
    return abs(dw) <= 24 and abs(dh) <= 40  # someone else's app: within what Window Tiler itself calls close enough


class Run:
    def __init__(self, args):
        self.args = args
        self.rng = random.Random(args.seed)
        self.dir = os.path.join(HERE, 'runs', time.strftime('%m%d-%H%M%S') + f'-seed{args.seed}')
        os.makedirs(self.dir)
        self.logf = open(os.path.join(self.dir, 'log.txt'), 'w')
        self.apps = {}
        self.mine = {}       # id -> {'app': App, 'kind': str}
        self.minimised = set()
        self.screens = screens()
        self.issues = collections.Counter()
        self.motion = []     # (step, action, id, owner, reversals, wobble, maxgap, settle, jump)
        self.step = 0
        self.drag_ms = 0
        self.manual = {}

    def log(self, s):
        self.logf.write(s + '\n'); self.logf.flush()
        if self.args.verbose:
            print(s, flush=True)

    def app(self, name):
        if name not in self.apps:
            self.apps[name] = App(name, self.dir)
        return self.apps[name]

    # ---------- waiting and checking ----------
    def settle(self, limit=3.0, quiet=0.35):
        last, since, end = None, time.time(), time.time() + limit
        while time.time() < end:
            now = {k: v['rect'] for k, v in bounds().items() if v['on']}
            if now != last:
                last, since = now, time.time()
            elif time.time() - since >= quiet:
                return True
            time.sleep(0.04)
        return False

    def check_layout(self, label):
        t, b = tree(), bounds()
        bad = []
        for mon, scr in enumerate(self.screens, start=1):
            ids = [i for i, w in t.items() if w['mon'] == mon and w['layout'] in TILED and b.get(i, {}).get('on')]
            if len(ids) > 4:
                bad.append(f'mon{mon}: {len(ids)} tiled windows')
                continue
            if not ids:
                continue
            ok = False
            detail = ''
            kinds = [self.mine.get(i, {}).get('kind', 'other') for i in ids]
            if any(k in ('wide', 'tall') for k in kinds):
                # a window that can't shrink to its tile is given the room it needs and the others the rest, so the
                # tiles aren't the plain shapes: nothing may overlap or hang off the screen
                v, rects, problems = scr['visible'], {i: b[i]['rect'] for i in ids}, []
                for i, r in rects.items():
                    if r[0] < v[0] - 1 or r[1] < v[1] - 1 or r[0] + r[2] > v[0] + v[2] + 1 or r[1] + r[3] > v[1] + v[3] + 1:
                        problems.append(f'{i} hangs off the screen at {tuple(int(x) for x in r)}')
                for n, i in enumerate(ids):
                    for j in ids[n + 1:]:
                        a, c = rects[i], rects[j]
                        ow = min(a[0] + a[2], c[0] + c[2]) - max(a[0], c[0])
                        oh = min(a[1] + a[3], c[1] + c[3]) - max(a[1], c[1])
                        if ow > 2 and oh > 2:
                            problems.append(f'{i} and {j} overlap by {int(ow)}x{int(oh)}')
                if problems:
                    bad.append(f'mon{mon} n={len(ids)} (with a window that can\'t shrink): ' + '; '.join(problems))
                continue
            for shape in tiles(scr['visible'], len(ids)):
                left, unmatched = list(shape), []
                for i in ids:
                    kind = self.mine.get(i, {}).get('kind', 'other')
                    m = next((tile for tile in left if fits(kind, b[i]['rect'], tile)), None)
                    if m is None:
                        unmatched.append(i)
                    else:
                        left.remove(m)
                if not unmatched:
                    ok = True
                    break
                detail = ', '.join(f"{i}({self.mine.get(i, {}).get('kind', t[i]['app'])}) at {tuple(int(v) for v in b[i]['rect'])}" for i in unmatched) + \
                    f" | free tiles {[tuple(int(v) for v in x) for x in left]}"
            # a screen re-arranged by hand (move left/right/up/down) keeps that arrangement while it has the same windows
            # (a tab group counts as one, whichever of its tabs is in front)
            keys = frozenset(self.mine.get(i, {}).get('group', i) for i in ids)
            if ok:
                self.manual.pop(mon, None)
            elif (label.startswith('move ') and 'monitor' not in label) or (mon in self.manual and keys <= self.manual[mon]):
                self.manual[mon] = keys
            else:
                bad.append(f'mon{mon} n={len(ids)}: {detail}')
        # one of my windows that should be visible but isn't anywhere on a screen
        for i, w in self.mine.items():
            if i in self.minimised or w.get('background'):
                continue
            r = b.get(i)
            if r is None:
                bad.append(f'{i}({w["kind"]}) gone')
            elif not r['on']:
                bad.append(f'{i}({w["kind"]}) not on screen')
            elif not any(s['frame'][0] - 50 <= r['rect'][0] + r['rect'][2] / 2 <= s['frame'][0] + s['frame'][2] + 50 and
                         s['frame'][1] - 50 <= r['rect'][1] + r['rect'][3] / 2 <= s['frame'][1] + s['frame'][3] + 50 for s in self.screens):
                bad.append(f'{i}({w["kind"]}) off every screen at {r["rect"]}')
            elif i not in t:
                bad.append(f'{i}({w["kind"]}) unknown to Window Tiler')
        for x in bad:
            self.issues['layout'] += 1
            self.log(f'  LAYOUT {label}: {x}')
        return not bad

    def analyse(self, path, t0, new_ids, label, expect_motion=True):
        rows = collections.defaultdict(list)
        for line in open(path):
            p = line.split()
            if len(p) == 7 and p[2] != 'GONE':
                rows[(int(p[1]), p[2])].append((float(p[0]),) + tuple(float(x) for x in p[3:]))
        for (wid, owner), r in rows.items():
            moves = [x for x in r if x[0] >= t0 - 5]
            if len(moves) < 2 or owner in ('Window Tiler', 'WindowTiler', 'Window Tiler'):
                continue
            series = ([r[[x[0] for x in r].index(moves[0][0]) - 1]] if r[0][0] < moves[0][0] else []) + moves
            edges = {'L': [x[1] for x in series], 'T': [x[2] for x in series], 'R': [x[1] + x[3] for x in series], 'B': [x[2] + x[4] for x in series]}
            revs, wobble, jump = 0, 0, 0
            for name, e in edges.items():
                d = [b - a for a, b in zip(e, e[1:]) if abs(b - a) >= 3]
                # a step back only counts when it's big enough to see next to the steps forward
                big = max(6, 0.25 * max((abs(x) for x in d), default=0))
                revs += sum(1 for a, b in zip(d, d[1:]) if (a > 0) != (b > 0) and min(abs(a), abs(b)) >= big)
                travel = abs(e[-1] - e[0])
                wobble = max(wobble, sum(abs(x) for x in d) - travel)
                if travel > 200 and d:
                    jump = max(jump, max(abs(x) for x in d) / travel)
            gaps = [b[0] - a[0] for a, b in zip(moves, moves[1:])]
            settle = moves[-1][0] - t0
            is_new = wid in new_ids
            self.motion.append((self.step, label, wid, owner, revs, wobble, max(gaps) if gaps else 0, settle, jump, is_new, len(moves)))
            flags = []
            if label.startswith('native full screen'):
                # macOS slides every screen to the full-screen Space and back: its animation, not Window Tiler's
                continue
            if not is_new and jump > 0.62:
                flags.append(f'JUMP {jump:.0%} of the way in one step')
            if revs > (6 if is_new else 3):
                flags.append(f'WOBBLE {revs} reversals, {wobble:.0f}px')
            if settle > 1100:
                flags.append(f'SLOW settle {settle:.0f}ms')
            for f in flags:
                self.issues[f.split()[0].lower()] += 1
                self.log(f'  MOTION {label}: {wid} {owner} {f} (updates {len(moves)}, max gap {max(gaps) if gaps else 0:.0f}ms)')

    def act(self, label, fn, track_ms=1700, new_ids_fn=None):
        self.step += 1
        path = os.path.join(self.dir, f'{self.step:03d}.trace')
        self.log(f'{self.step:03d} {label}')
        before = set(self.mine)
        with open(path, 'w') as f:
            tr = subprocess.Popen([os.path.join(BIN, 'trackall'), str(track_ms), '4'], stdout=f)
            time.sleep(0.25)
            t0 = 250.0
            try:
                fn()
            except Exception as e:  # keep the run going; the layout check will show the damage
                self.log(f'  ERROR {e!r}')
            tr.wait()
        if not self.settle():
            self.issues['unsettled'] += 1
            self.log(f'  UNSETTLED {label}: frames still changing after 3 s')
        issues_before = sum(self.issues.values())
        # a drag only stops when the button goes up: count settling from then
        self.analyse(path, t0 + (self.drag_ms if label.startswith('drag') else 0), set(self.mine) - before, label)
        self.check_layout(label)
        if sum(self.issues.values()) == issues_before:
            os.remove(path)

    # ---------- actions ----------
    def visible_mine(self):
        b = bounds()
        return [i for i in self.mine if i not in self.minimised and not self.mine[i].get('background') and b.get(i, {}).get('on')]

    def a_open(self, kind=None):
        kind = kind or self.rng.choice(list(KINDS))
        app = self.app('t' + kind) if kind != 'tabs' else self.app('ttabs')

        def go():
            shown = set(self.visible_mine()) if kind == 'tabs' else set()
            line = app.send(('open ' + KINDS[kind]).strip())
            if line.startswith('open '):
                new = int(line.split()[1])
                self.mine[new] = {'app': app, 'kind': kind}
                if kind == 'tabs':
                    # macOS opens it as a tab of the app's front window, which then goes to the back of its group
                    time.sleep(0.7)
                    b = bounds()
                    for j in shown:
                        if self.mine[j]['kind'] == 'tabs' and not b.get(j, {}).get('on'):
                            group = self.mine[j].get('group', j)
                            self.mine[j].update(group=group, background=True)
                            self.mine[new]['group'] = group
        self.act(f'open {kind}', go)

    def a_close(self):
        ids = list(self.mine)
        if not ids:
            return
        i = self.rng.choice(ids)
        w = self.mine[i]

        def go():
            w['app'].send(f'close {i}')
            self.mine.pop(i, None); self.minimised.discard(i)
            if w['kind'] == 'tabs' and not w.get('background'):  # one tab of its group comes forward: macOS picks which
                time.sleep(0.7)
                b = bounds()
                rest = [j for j, o in self.mine.items() if o.get('group') == w.get('group', i) or j == w.get('group')]
                if any(b.get(j, {}).get('on') for j in rest):
                    for j in rest:
                        self.mine[j]['background'] = not b.get(j, {}).get('on')
        self.act(f'close {i} ({w["kind"]})', go)

    def a_move_monitor(self):
        ids = self.visible_mine()
        if not ids:
            return
        i = self.rng.choice(ids)
        mon = self.rng.randint(1, len(self.screens))
        self.act(f'move {i} ({self.mine[i]["kind"]}) to monitor {mon}', lambda: tiler('move-node-to-monitor', '--window-id', str(i), str(mon)))

    def a_swap(self):
        ids = self.visible_mine()
        if not ids:
            return
        i = self.rng.choice(ids)
        d = self.rng.choice(['dfs-next', 'dfs-prev'])
        self.act(f'swap {i} {d}', lambda: tiler('swap', '--window-id', str(i), '--wrap-around', d))

    def a_move_dir(self):
        ids = self.visible_mine()
        if not ids:
            return
        i = self.rng.choice(ids)
        d = self.rng.choice(['left', 'right', 'up', 'down'])
        self.act(f'move {i} {d}', lambda: tiler('move', '--window-id', str(i), d))

    def a_focus(self):
        ids = self.visible_mine()
        if not ids:
            return
        i = self.rng.choice(ids)
        self.act(f'focus {i}', lambda: tiler('focus', '--window-id', str(i)), track_ms=900)

    def a_minimise(self):
        ids = [i for i in self.visible_mine() if self.mine[i]['kind'] != 'tabs']
        if not ids:
            return
        i = self.rng.choice(ids)

        def go():
            self.mine[i]['app'].send(f'min {i}')
            self.minimised.add(i)
        self.act(f'minimise {i} ({self.mine[i]["kind"]})', go, track_ms=2200)

    def a_unminimise(self):
        if not self.minimised:
            return
        i = self.rng.choice(sorted(self.minimised))

        def go():
            self.mine[i]['app'].send(f'unmin {i}')
            self.minimised.discard(i)
        self.act(f'unminimise {i} ({self.mine[i]["kind"]})', go, track_ms=2200)

    def a_fullscreen_roundtrip(self):
        ids = [i for i in self.visible_mine() if self.mine[i]['kind'] in ('plain', 'slow', 'grid')]
        if not ids:
            return
        i = self.rng.choice(ids)

        def go():
            self.mine[i]['app'].send(f'fs {i}')
            time.sleep(2.2)
            self.mine[i]['app'].send(f'fs {i}')
            time.sleep(1.6)
        self.act(f'native full screen and back {i}', go, track_ms=5200)

    def a_tab(self):
        hosts = [i for i in self.visible_mine() if self.mine[i]['kind'] == 'tabs']
        if not hosts:
            return self.a_open('tabs')
        h = self.rng.choice(hosts)
        app = self.mine[h]['app']

        def go():
            line = app.send(f'tab {h}')
            if line.startswith('open '):
                group = self.mine[h].get('group', h)
                self.mine[h]['group'] = group
                self.mine[h]['background'] = True
                self.mine[int(line.split()[1])] = {'app': app, 'kind': 'tabs', 'group': group}
        self.act(f'new tab in {h}', go)

    def a_tab_switch(self):
        back = [i for i in self.mine if self.mine[i].get('background')]
        if not back:
            return
        i = self.rng.choice(back)
        group = self.mine[i].get('group')

        def go():
            self.mine[i]['app'].send(f'front {i}')
            for j, o in self.mine.items():
                if o.get('group') == group:
                    o['background'] = j != i
        self.act(f'switch to tab {i}', go)

    def title_point(self, i):
        r = bounds()[i]['rect']
        return r[0] + r[2] / 2, r[1] + 14

    def a_drag_to_window(self):
        ids = self.visible_mine()
        b = bounds()
        t = tree()
        targets = [i for i, w in t.items() if w['layout'] in TILED and b.get(i, {}).get('on')]
        if not ids or len(targets) < 2:
            return
        i = self.rng.choice(ids)
        j = self.rng.choice([x for x in targets if x != i])
        x1, y1 = self.title_point(i)
        r = b[j]['rect']
        x2, y2 = r[0] + r[2] / 2, r[1] + r[3] / 2
        self.drag_ms = 950
        self.act(f'drag {i} onto {j} (mon {t[j]["mon"]})', lambda: sh(os.path.join(BIN, 'drag'), str(x1), str(y1), str(x2), str(y2), '450', '150'), track_ms=2600)

    def a_drag_and_drop_back(self):
        ids = self.visible_mine()
        if not ids:
            return
        i = self.rng.choice(ids)
        x1, y1 = self.title_point(i)
        self.drag_ms = 700
        self.act(f'drag {i} a little and drop', lambda: sh(os.path.join(BIN, 'drag'), str(x1), str(y1), str(x1 + 60), str(y1 + 50), '250', '100'), track_ms=2200)

    def a_hide_unhide(self):
        apps = [a for a in self.apps.values()]
        if not apps:
            return
        a = self.rng.choice(apps)

        def go():
            a.send('hide'); time.sleep(0.9); a.send('unhide')
        self.act(f'hide and unhide {a.name}', go, track_ms=2600)

    # ---------- the walk ----------
    def run(self):
        weights = {
            'open': 16, 'close': 12, 'move_monitor': 10, 'swap': 8, 'move_dir': 6, 'focus': 4, 'minimise': 5, 'unminimise': 7,
            'tab': 4, 'tab_switch': 4, 'drag_to_window': 8, 'drag_and_drop_back': 4, 'hide_unhide': 2, 'fullscreen_roundtrip': 1,
        }
        if self.args.only:
            weights = {k: v for k, v in weights.items() if k in self.args.only.split(',')}
            weights.setdefault('open', 6)
        names, w = list(weights), list(weights.values())
        self.log(f'seed {self.args.seed}, screens {[(s["visible"], s["hz"]) for s in self.screens]}')
        try:
            for _ in range(self.args.steps):
                n = len(self.mine)
                name = 'open' if n < 2 else 'close' if n >= self.args.max_windows else self.rng.choices(names, w)[0]
                getattr(self, 'a_' + name)()
        finally:
            self.finish()

    def finish(self):
        if not self.args.keep:
            for a in self.apps.values():
                a.quit()
            time.sleep(1.0)
        self.log('')
        by = collections.defaultdict(list)
        for m in self.motion:
            by[m[1].split()[0]].append(m)
        self.log('motion by action (existing windows): n, median updates, median/max reversals, max gap ms p50/p95, settle ms p50/p95')
        for k, v in sorted(by.items()):
            old = [m for m in v if not m[9]]
            if not old:
                continue

            def pct(xs, p):
                xs = sorted(xs); return xs[min(len(xs) - 1, int(len(xs) * p))]
            self.log(f'  {k:14s} n={len(old):3d} upd={pct([m[10] for m in old], .5):3d} rev={pct([m[4] for m in old], .5)}/{max(m[4] for m in old)} '
                     f'gap={pct([m[6] for m in old], .5):.0f}/{pct([m[6] for m in old], .95):.0f} settle={pct([m[7] for m in old], .5):.0f}/{pct([m[7] for m in old], .95):.0f}')
        self.log(f'steps {self.step}, issues {dict(self.issues) or "none"}')
        print(f'{self.dir}: steps {self.step}, issues {dict(self.issues) or "none"}')


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--steps', type=int, default=40)
    ap.add_argument('--max-windows', type=int, default=7)
    ap.add_argument('--only', default='')
    ap.add_argument('--keep', action='store_true')
    ap.add_argument('--verbose', '-v', action='store_true')
    Run(ap.parse_args()).run()
