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

import json, gzip
json.dump(m1, gzip.open("gold_m1.json.gz", "wt"))

def run(per=5, tgt=1.0, stop=15.0, rstep=5.0, rmax=2, rfac=2.0, double=True, maxd=4, spread=0.20, cap=25, start=10000.0, confirm=True, maxboost=2):
    """Candle5 v2: 5 x 0.01 lot every 1-minute candle (same way as the last candle); close all at +1 (+ debt being
    recovered) or at -15 x lot multiplier; a recovery trade (net open lots x 2, against the losing side) each time the
    loss grows by another 5 x multiplier (max 2); after a stopped basket the lots double (max 4 times, then reset).
    oz = lots x 100 ($ per $1 move); every trade pays the spread."""
    pos = []                          # [d, e, oz]
    lvl = 0; debt = 0.0; rec = 0; cand = 0; streak = 0; bboost = 1; maxoz = 0
    won = lost = gaveup = trades = 0; net = 0.0; peak = 0.0; dd = 0.0; maxlvl = 0; worst = 0.0; low_bal = start
    last_bucket = None; cur = None; prev = None; days_net = {}; blown_day = None
    def P(p): return sum(oz * d * (p - e) - spread * oz for d, e, oz in pos)
    def A(): return sum(oz * d for d, e, oz in pos)
    def close(px, t):
        nonlocal net, won, lost, gaveup, lvl, debt, rec, cand, peak, dd, worst, low_bal, blown_day, streak, bboost
        res = P(px); net += res; worst = min(worst, res)
        if res > 0: won += 1; debt = 0.0; lvl = 0
        else:
            lost += 1
            if double:
                debt += -res
                lvl += 1
                if lvl > maxd: lvl = 0; debt = 0.0; gaveup += 1
        pos.clear(); rec = 0; cand = 0; streak = 0; bboost = 1
        peak = max(peak, net); dd = max(dd, peak - net); low_bal = min(low_bal, start + net)
        if start + net <= 0 and blown_day is None: blown_day = U(t).strftime("%b %d")
    def mult(): return 2 ** lvl if double else 1
    def segment(a, b, t):
        nonlocal rec, trades
        while pos:
            Pa = P(a); m = mult(); T = (tgt + debt) * bboost; S = stop * m
            Rl = -(rec + 1) * rstep * m if rec < rmax else None
            if Pa >= T or Pa <= -S: close(a, t); return
            if Rl is not None and Pa <= Rl:
                netoz = A()
                if netoz != 0:
                    d = -1 if netoz > 0 else 1; oz = max(1, round(abs(netoz) * rfac))
                    pos.append([d, a, oz]); trades += 1
                rec += 1; continue
            slope = A()
            if slope == 0 or a == b: return
            best = None
            for L in [T, -S] + ([Rl] if Rl is not None else []):
                px = a + (L - Pa) / slope
                if (px - a) * (b - a) > 0 and abs(px - a) <= abs(b - a) + 1e-12:
                    if best is None or abs(px - a) < abs(best - a): best = px
            if best is None: return
            a = best
    for (t, o, h, l, c, v) in m1:
        bkt = t - t % 60
        if bkt != last_bucket:
            if cur: prev = cur
            cur = [o, c]; last_bucket = bkt
            if prev and (blown_day is None):
                d = 1 if prev[1] > prev[0] else (-1 if prev[1] < prev[0] else 0)
                if d and cand < cap:
                    nonlocal_boost = 1
                    if confirm and pos and P(o) > 0 and d == (1 if A() > 0 else -1):
                        streak = min(streak + 1, maxboost)
                    else:
                        streak = 0
                    boost = 2 ** streak; bboost = max(bboost, boost)
                    k = min(per, cap - cand); oz = mult() * boost; maxoz = max(maxoz, oz)
                    for _ in range(k): pos.append([d, o, oz])
                    cand += k; trades += k
        else:
            cur[1] = c
        before = net
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a2, b2 in zip(path, path[1:]): segment(a2, b2, t)
        maxlvl = max(maxlvl, lvl)
        key = U(t).strftime("%m-%d"); days_net[key] = days_net.get(key, 0.0) + (net - before)
    return dict(maxoz=maxoz, trades=trades, won=won, lost=lost, gaveup=gaveup, net=net, dd=dd, maxlvl=maxlvl, worst=worst,
                low=low_bal, blown=blown_day, up=sum(1 for x in days_net.values() if x > 0), days=len(days_net))

print("Start $10,000. 0.01 lot = 1 oz. Spread $0.20 per 0.01 lot per trade unless noted.")
for name, args in (("as asked (all of it)", {}),
                   ("without bigger lots on confirmed trades", dict(confirm=False)),
                   ("without doubling after a loss", dict(double=False)),
                   ("without recovery trades", dict(rmax=0)),
                   ("as asked, spread 0.30", dict(spread=0.30)),
                   ("previous Candle5 (stop 10, nothing else)", dict(stop=10.0, rmax=0, double=False, confirm=False))):
    r = run(**args)
    print("%-42s trades %6d | baskets won %5d, stopped %4d (%.0f%% won), gave up after 4 doublings %3d | net %+8.0f $ | lowest balance %7.0f $ %s| biggest basket loss %6.0f $ | max lots per trade %.2f | days up %d/%d" % (
        name, r["trades"], r["won"], r["lost"], 100 * r["won"] / max(1, r["won"] + r["lost"]), r["gaveup"], r["net"], r["low"],
        ("(account gone %s) " % r["blown"]) if r["blown"] else "", -r["worst"], 0.01 * r["maxoz"], r["up"], r["days"]))
