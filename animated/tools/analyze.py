#!/usr/bin/env python3
"""analyze.py <trackfile> [t0ms]: per-window motion summary. 'wobble' is the wasted travel per edge in px
(distance an edge moved beyond its net change: 0 for a perfectly monotonic slide), worst edge shown."""
import sys, collections
rows = collections.defaultdict(list)
for line in open(sys.argv[1]):
    p = line.split()
    if len(p) != 7 or p[2] == 'GONE': continue
    rows[(p[1], p[2])].append((float(p[0]),) + tuple(float(x) for x in p[3:]))
t0 = float(sys.argv[2]) if len(sys.argv) > 2 else 0
tot = 0
for (wid, owner), r in sorted(rows.items(), key=lambda kv: kv[1][0][0]):
    if len(r) < 2: continue
    moves = r[1:] if r[0][0] < 30 else r
    start, end = moves[0][0], moves[-1][0]
    gaps = [b[0] - a[0] for a, b in zip(moves, moves[1:])]
    edges = {'L': [x[1] for x in r], 'T': [x[2] for x in r], 'R': [x[1] + x[3] for x in r], 'B': [x[2] + x[4] for x in r]}
    worst, wname, revs = 0, '-', 0
    for name, e in edges.items():
        travel = sum(abs(b - a) for a, b in zip(e, e[1:])); waste = travel - abs(e[-1] - e[0])
        d = [b - a for a, b in zip(e, e[1:]) if abs(b - a) >= 2]
        revs += sum(1 for a, b in zip(d, d[1:]) if (a > 0) != (b > 0))
        if waste > worst: worst, wname = waste, name
    tot += worst
    f = r[-1]
    print(f"{wid:>6} {owner:<10} {start-t0:5.0f}→{end-t0:5.0f}ms ({end-start:4.0f}) upd={len(moves):3d} maxgap={max(gaps) if gaps else 0:3.0f}ms wobble={worst:5.0f}px({wname}) rev={revs:2d} final={f[1]:.0f},{f[2]:.0f} {f[3]:.0f}x{f[4]:.0f}")
print(f"   total wobble {tot:.0f}px")
