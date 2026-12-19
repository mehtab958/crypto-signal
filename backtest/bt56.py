#!/usr/bin/env python3
"""(bt56) BTC basket bot with 0.06 lot: open trades one by one (one per minute, up to N, 0.01 lot each), close ALL when the basket
is +$2 or -$10 in total, then start the next basket at once. Real BTCUSDT 1m path, 1 Jun - 4 Dec 2026.
Spread/fees per trade: 0.02% and 0.04% of price. Compounding run: start $100, size grows with the balance."""
import json, gzip, sys, random
from datetime import datetime, timezone
import numpy as np
import backtest as B

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("btc186.json.gz", "rt"))]
m1.sort(); n1 = len(m1); T = [b[0] for b in m1]
O = [b[1] for b in m1]; H = [b[2] for b in m1]; L = [b[3] for b in m1]; C = [b[4] for b in m1]
print("BTCUSDT %s -> %s  %d minutes, price %.0f -> %.0f" % (U(T[0]).date(), U(T[-1]).date(), n1, O[0], C[-1])); sys.stdout.flush()

def trend_of(tf, n=50):
    bars = B.agg(m1, tf); e = B.ema([b[4] for b in bars], n); out = np.zeros(n1, np.int8); j = -1; st = [b[0] for b in bars]
    for k, t in enumerate(T):
        while j + 1 < len(bars) and st[j + 1] + tf * 60 <= t: j += 1
        if j >= n: out[k] = 1 if bars[j][4] > e[j] else -1
    return out
e15, e60 = trend_of(15), trend_of(60)
print("trends ready"); sys.stdout.flush()
LOT = 0.06

def run(rule, N, fee, TP=2.0, SL=10.0, seed=0, compound=False):
    rng = random.Random(seed); k = 300; baskets = []; bal = 100.0; low = bal; broke = None
    while k < n1 - 2:
        if rule == "trend":
            if e15[k] == 0 or e15[k] != e60[k]: k += 1; continue
            s = int(e15[k])
        elif rule == "c1": s = 1 if C[k - 1] >= O[k - 1] else -1
        elif rule == "coin": s = rng.choice((1, -1))
        elif rule == "buy": s = 1
        mult = max(1, int(bal // 100)) if compound else 1
        lot = LOT * mult; tp, sl = TP * mult, SL * mult
        entries = []; cost = 0.0; done = None; j = k
        while j < n1 and done is None:
            if len(entries) < N:                        # one more trade at this minute's open
                entries.append(O[j]); cost += fee * O[j] * lot
            n = len(entries); se = sum(entries)
            pnl = lambda p: s * lot * (n * p - se) - cost
            path = [O[j], L[j], H[j], C[j]] if C[j] >= O[j] else [O[j], H[j], L[j], C[j]]
            for p in path:
                v = pnl(p)
                if v >= tp: done = (tp, j); break
                if v <= -sl: done = (v if p == O[j] else -sl, j); break   # a gap at the open can be worse than -SL
            j += 1
        if done is None: break
        v, jx = done; baskets.append((T[k], T[jx], v, len(entries)))
        if compound:
            bal += v; low = min(low, bal)
            if bal < 10 and broke is None: broke = U(T[jx]).date()
            if bal < 10: break
        k = jx + 1
    return baskets, bal, low, broke

def report(name, bs, extra=""):
    n = len(bs); tot = sum(b[2] for b in bs); w = sum(1 for b in bs if b[2] > 0)
    day = {}; eq = pk = dd = 0.0
    for t0, t1, v, m in bs:
        d = U(t1).date(); day[d] = day.get(d, 0) + v; eq += v; pk = max(pk, eq); dd = max(dd, pk - eq)
    gd = sum(1 for v in day.values() if v > 0)
    print("  %-26s %5d baskets (%4.1f/day) won %5.1f%% (needs 83%%+) total $%+8.0f  worst dip $%5.0f  green days %3d/%3d  worst day $%5.0f %s" % (
        name, n, n / max(1, len(day)), 100.0 * w / max(1, n), tot, dd, gd, len(day), min(day.values()) if day else 0, extra)); sys.stdout.flush()

for fee in (0.0001, 0.0002):
    print("\nSpread+fees %.2f%% per trade (about $%.2f per 0.06 lot at $60k):" % (fee * 100, fee * 60000 * 0.06))
    for rule, label in (("trend", "15m+1h trend"), ("c1", "last 1m candle"), ("buy", "always BUY"), ("coin", "coin flip")):
        for N in (1, 3, 5):
            bs, *_ = run(rule, N, fee); report("%s, up to %d trades" % (label, N), bs)
print("\nCOMPOUNDING from $100 (0.06 lot and $2/$10 per $100 of balance), 0.02% costs:")
for rule, label in (("trend", "15m+1h trend"), ("c1", "last 1m candle"), ("coin", "coin flip")):
    for N in (3, 5):
        bs, bal, low, broke = run(rule, N, 0.0002, compound=True)
        report("%s, up to %d trades" % (label, N), bs, "| ends $%.0f, lowest $%.0f%s" % (bal, low, ", BUST on %s" % broke if broke else ""))
