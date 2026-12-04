#!/usr/bin/env python3
"""Every-candle basket (Candle5 v1-v3 style) with +$3 / -$15 on 5-minute candles, 6 months of real gold."""
import json, gzip
from datetime import datetime, timezone
import backtest as B
U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
print("gold 1m candles %d, %s -> %s" % (len(m1), U(m1[0][0]).date(), U(m1[-1][0]).date()))
def run(per=5, base=1, step=0, maxoz=5, tgt=3.0, stop=15.0, spread=0.20, cap=25, start=10000.0, tf=5, mode="last"):
    """Candle5 v3: every 1-minute candle (same way as the last candle) opens 5 trades. While the basket is open
    (target not hit yet) each new candle's trades are one step bigger: 0.01, 0.02, ... up to the max lot.
    Close ALL at total +1 or total -stop. 0.01 lot = 1 oz; every trade pays the spread."""
    pos = []; k = 0; cand = 0; ema = [0.0]; prev_t1 = None; prev_c1 = None
    won = lost = trades = 0; net = 0.0; peak = 0.0; dd = 0.0; worst = 0.0; low = start; blown = None
    last_bucket = None; cur = None; prev = None; days_net = {}; biggest_open = 0
    def P(p): return sum(oz * d * (p - e) - spread * oz for d, e, oz in pos)
    def A(): return sum(oz * d for d, e, oz in pos)
    def close(px, t):
        nonlocal net, won, lost, peak, dd, worst, low, blown, k, cand
        res = P(px); net += res; worst = min(worst, res)
        if res > 0: won += 1
        else: lost += 1
        pos.clear(); k = 0; cand = 0
        peak = max(peak, net); dd = max(dd, peak - net); low = min(low, start + net)
        if start + net <= 0 and blown is None: blown = U(t).strftime("%b %d")
    def segment(a, b, t):
        while pos:
            Pa = P(a)
            if Pa >= tgt - 1e-9 or Pa <= -stop + 1e-9: close(a, t); return
            s = A()
            if s == 0 or a == b: return
            best = None
            for L in (tgt, -stop):
                px = a + (L - Pa) / s
                if (px - a) * (b - a) > 0 and abs(px - a) <= abs(b - a) + 1e-12:
                    if best is None or abs(px - a) < abs(best - a): best = px
            if best is None: return
            close(best, t); return          # the basket closes exactly where the total hits the target or the stop
    for (t, o, h, l, c, v) in m1:
        bkt = t - t % (tf * 60)
        if bkt != last_bucket:
            if cur: prev = cur
            if cur: ema[0] = cur[1] * (2 / 51) + ema[0] * (1 - 2 / 51) if ema[0] else cur[1]
            cur = [o, c]; last_bucket = bkt
            if prev and blown is None:
                d = 1 if prev[1] > prev[0] else (-1 if prev[1] < prev[0] else 0)
                if mode == "trend": d = 1 if prev[1] > ema[0] else -1
                if d and cand < cap:
                    oz = min(base + step * k, maxoz) if pos else base
                    if not pos: k = 0
                    n = min(per, cap - cand)
                    for _ in range(n): pos.append([d, o, oz])
                    cand += n; trades += n; k += 1
                    biggest_open = max(biggest_open, sum(x[2] for x in pos))
        else:
            cur[1] = c
        before = net
        if prev_c1 is not None and t - prev_t1 <= 120: segment(prev_c1, o, t)
        prev_t1, prev_c1 = t, c
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a2, b2 in zip(path, path[1:]): segment(a2, b2, t)
        key = U(t).strftime("%m-%d"); days_net[key] = days_net.get(key, 0.0) + (net - before)
    td = len(days_net)
    return dict(trades=trades, won=won, lost=lost, net=net, dd=dd, worst=worst, low=low, blown=blown, big=biggest_open,
                up=sum(1 for x in days_net.values() if x > 0), days=td)

gaps = sorted(abs(m1[i][1] - m1[i - 1][4]) for i in range(1, len(m1)) if m1[i][0] - m1[i - 1][0] <= 120)
print("jump from one minute's close to the next minute's open: median $%.2f, 90%% $%.2f, 99%% $%.2f" % (
    gaps[len(gaps) // 2], gaps[int(len(gaps) * .9)], gaps[int(len(gaps) * .99)]))
print("Start $10,000. 0.01 lot = 1 oz. Spread $0.20 per 0.01 lot per trade unless noted. 6 months of real gold.")
for name, args in (("every 5-min: 8 trades, +$20/-$15, max 8 open (one basket)", dict(per=8, cap=8, tgt=20.0, stop=15.0)),
                   ("every 5-min: 8 trades, +$20/-$15, max 24 open", dict(per=8, cap=24, tgt=20.0, stop=15.0)),
                   ("every 5-min: 8 trades, +$20/-$15, max 40 open", dict(per=8, cap=40, tgt=20.0, stop=15.0)),
                   ("same, one basket, trend direction", dict(per=8, cap=8, tgt=20.0, stop=15.0, mode="trend")),
                   ("same, one basket, spread 0.30", dict(per=8, cap=8, tgt=20.0, stop=15.0, spread=0.30))):
    r = run(**args)
    print("%-58s trades %6d | baskets won %5d, stopped %4d (%.0f%% won) | net %+8.0f $ | lowest %7.0f $ %s| days up %d/%d" % (
        name, r["trades"], r["won"], r["lost"], 100 * r["won"] / max(1, r["won"] + r["lost"]), r["net"],
        r["low"], ("(gone %s) " % r["blown"]) if r["blown"] else "", r["up"], r["days"]))
