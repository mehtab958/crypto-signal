#!/usr/bin/env python3
"""(header from bt14) GoldMasterBot and GoldWickBot (the user's cBots, as fixed and compiled) on ~6 months of real 1-minute XAUUSD
(Dukascopy). Start $1000, cost $0.30 per oz (0.01 lot) per trade, 1 oz = $1 per $1 move.
Signals on the chosen timeframe's last closed candle at each new candle; stop orders (buy above the high,
sell below the low), cancelled only by a new signal the same way; SL/TP fixed at placing.
GoldMaster: 2.5% risk, TP 1.6R, break-even (+2 pips) at 0.8R, trailing 25 pips from 1.1R, max 20 orders/day.
Inside each 1-minute candle price moves open-low-high-close (green) or open-high-low-close (red).
Both pip sizes are run because brokers define the gold pip as $0.01 or $0.10."""
import sys, time, math, lzma, struct, urllib.request
from datetime import datetime, timezone
from concurrent.futures import ThreadPoolExecutor
import backtest as B

DAYS = 45
U = lambda t: datetime.fromtimestamp(t, timezone.utc)

def duka_day(t, tries=5):
    d = U(t)
    url = "https://datafeed.dukascopy.com/datafeed/XAUUSD/%04d/%02d/%02d/BID_candles_min_1.bi5" % (d.year, d.month - 1, d.day)
    for a in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"}), timeout=25) as r:
                data = r.read()
            break
        except Exception as e:
            if "404" in str(e): return []
            time.sleep(1.5 * (a + 1))
    else:
        return None
    if not data: return []
    raw = lzma.decompress(data, format=lzma.FORMAT_ALONE); out = []
    for k in range(0, len(raw) - 23, 24):
        sec, o, c, l, h, v = struct.unpack(">IIIIIf", raw[k:k + 24])
        if v > 0: out.append((t + sec, o / 1000, h / 1000, l / 1000, c / 1000, v))
    return out


import os, json as _j, gzip as _g
if os.path.exists("gold_m1.json.gz"):
    m1 = [tuple(x) for x in _j.load(_g.open("gold_m1.json.gz", "rt"))]
    print("gold candles from the cached download")
else:
    day0 = int(time.time()) // 86400 * 86400 - DAYS * 86400
    ts = [day0 + k * 86400 for k in range(DAYS + 1)]
    with ThreadPoolExecutor(6) as ex: days = list(ex.map(duka_day, ts))
    for rnd in range(3):
        miss = [k for k, x in enumerate(days) if x is None]
        if not miss: break
        time.sleep(8)
        for k in miss: days[k] = duka_day(ts[k], tries=3); time.sleep(0.5)
    weekdays = [k for k in range(len(ts)) if U(ts[k]).weekday() < 5]
    print("gold weekdays %d, with data %d, failed %d" % (len(weekdays), sum(1 for k in weekdays if days[k]), sum(1 for x in days if x is None)))
    m1 = sorted({b[0]: b for x in days if x for b in x if B.gold_open(b[0])}.values())
print("1-minute candles %d, %s -> %s, price %.0f -> %.0f" % (len(m1), U(m1[0][0]).date(), U(m1[-1][0]).date(), m1[0][4], m1[-1][4]))


def run(per=5, base=1, step=1, maxoz=5, tgt=1.0, stop=15.0, spread=0.20, cap=25, start=10000.0):
    """Candle5 v3: every 1-minute candle (same way as the last candle) opens 5 trades. While the basket is open
    (target not hit yet) each new candle's trades are one step bigger: 0.01, 0.02, ... up to the max lot.
    Close ALL at total +1 or total -stop. 0.01 lot = 1 oz; every trade pays the spread."""
    pos = []; k = 0; cand = 0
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
            if Pa >= tgt or Pa <= -stop: close(a, t); return
            s = A()
            if s == 0 or a == b: return
            best = None
            for L in (tgt, -stop):
                px = a + (L - Pa) / s
                if (px - a) * (b - a) > 0 and abs(px - a) <= abs(b - a) + 1e-12:
                    if best is None or abs(px - a) < abs(best - a): best = px
            if best is None: return
            a = best
    for (t, o, h, l, c, v) in m1:
        bkt = t - t % 60
        if bkt != last_bucket:
            if cur: prev = cur
            cur = [o, c]; last_bucket = bkt
            if prev and blown is None:
                d = 1 if prev[1] > prev[0] else (-1 if prev[1] < prev[0] else 0)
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
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a2, b2 in zip(path, path[1:]): segment(a2, b2, t)
        key = U(t).strftime("%m-%d"); days_net[key] = days_net.get(key, 0.0) + (net - before)
    td = len(days_net)
    return dict(trades=trades, won=won, lost=lost, net=net, dd=dd, worst=worst, low=low, blown=blown, big=biggest_open,
                up=sum(1 for x in days_net.values() if x > 0), days=td)

print("Start $10,000. Spread $0.20 per 0.01 lot per trade unless noted.")
for name, args in (("v3 as asked (+0.01 per candle, max 0.05, stop 15)", {}),
                   ("no lot increase (previous Candle5, stop 15)", dict(step=0)),
                   ("v3 with stop 30", dict(stop=30.0)),
                   ("v3 with stop 50", dict(stop=50.0)),
                   ("v3 with max 0.10 per trade", dict(maxoz=10)),
                   ("v3, spread 0.30", dict(spread=0.30))):
    r = run(**args)
    print("%-50s trades %6d | baskets won %5d, stopped %4d (%.0f%% won) | net %+8.0f $ (%+.0f $/day) | lowest balance %6.0f $ %s| biggest basket loss %5.0f $ | biggest basket %.2f lots | days up %d/%d" % (
        name, r["trades"], r["won"], r["lost"], 100 * r["won"] / max(1, r["won"] + r["lost"]), r["net"], r["net"] / max(1, r["days"]),
        r["low"], ("(gone %s) " % r["blown"]) if r["blown"] else "", -r["worst"], r["big"] / 100, r["up"], r["days"]))
