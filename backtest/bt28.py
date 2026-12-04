#!/usr/bin/env python3
"""One trade (0.01 lot = 1 oz) every 5-minute candle, +$3 target / -$10 stop, 6 months of real gold. Start $10,000."""
import json, gzip
from datetime import datetime, timezone
import backtest as B
U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
n1 = len(m1)
print("gold 1m candles %d, %s -> %s" % (n1, U(m1[0][0]).date(), U(m1[-1][0]).date()))
def first_touch(k, s, sl, tp, hold=1440):
    """walk the 1-minute path from candle k; return (exit_price, exit_index)"""
    for j in range(k, min(n1, k + hold)):
        _, o, h, l, c, _v = m1[j]
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a, b in zip(path, path[1:]):
            if s > 0:
                if b < a and b <= sl: return (sl if a > sl else a), j
                if b > a and b >= tp: return (tp if a < tp else a), j
            else:
                if b > a and b >= sl: return (sl if a < sl else a), j
                if b < a and b <= tp: return (tp if a > tp else a), j
    j = min(n1, k + hold) - 1
    return m1[j][4], j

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


def each(tgt=3.0, stop=10.0, cost=0.20, one_at_a_time=False, mode="last", start=10000.0):
    """a trade on every new 5-min candle (direction of the last 5-min candle), each with its own +tgt / -stop"""
    bal = start; low = start; n = w = 0; busy = -1; last_b = None; cur = None; prev = None; ema = 0.0
    opens = []                                    # (exit index, pnl) of open trades, to track equity roughly
    for k, (t, o, h, l, c, v) in enumerate(m1):
        b = t - t % 300
        if b == last_b: cur[1] = c; continue
        if cur: prev = cur; ema = prev[1] * (2 / 51) + ema * (1 - 2 / 51) if ema else prev[1]
        cur = [o, c]; last_b = b
        if not prev or (one_at_a_time and k <= busy): continue
        d = 1 if prev[1] > prev[0] else (-1 if prev[1] < prev[0] else 0)
        if mode == "trend": d = 1 if prev[1] > ema else -1
        if not d: continue
        e = o
        tp = e + d * (tgt + cost); sl = e - d * (stop - cost)          # $ per 0.01 lot = price move
        px, j = first_touch(k, d, sl, tp, hold=100000)
        pnl = d * (px - e) - cost
        bal += pnl; n += 1; w += pnl > 0; busy = j; low = min(low, bal)
        if bal <= 0: return dict(n=n, w=w, net=bal - start, low=low, gone=U(t).strftime("%b %d"))
    return dict(n=n, w=w, net=bal - start, low=low, gone=None)

print("Break-even needs %d%% wins (10 / (3 + 10))." % round(100 * 10 / 13))
for name, args in (("each trade on its own, +$3/-$10", {}),
                   ("only one trade open at a time", dict(one_at_a_time=True)),
                   ("each trade, trend direction (EMA 50)", dict(mode="trend")),
                   ("each trade, spread 0.30", dict(cost=0.30))):
    r = each(**args)
    print("%-40s trades %6d | won %4.1f%% | net %+8.0f $ | lowest balance %7.0f $ %s" % (
        name, r["n"], 100 * r["w"] / max(1, r["n"]), r["net"], r["low"], ("(gone %s)" % r["gone"]) if r["gone"] else ""))
r = run(per=1, cap=25, tgt=3.0, stop=10.0, step=0)
print("%-40s trades %6d | baskets won %d, stopped %d (%.1f%% won) | net %+8.0f $ | lowest balance %7.0f $ %s" % (
    "all open trades close together +3/-10", r["trades"], r["won"], r["lost"], 100 * r["won"] / max(1, r["won"] + r["lost"]), r["net"], r["low"],
    ("(gone %s)" % r["blown"]) if r["blown"] else ""))
