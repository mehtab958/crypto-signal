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

def run(per_candle=5, tf=1, tgt=1.0, stop=10.0, spread=0.20, cap=25, mode="last"):
    """Candle5 basket rules, 0.01 lot per trade (1 oz: $1 per $1 move). Bid prices; every trade pays the spread.
    Total open profit at bid price p:  sum n*d*(p - e) - spread*n  (linear in p), checked continuously."""
    st = []; won = lost = trades = 0; net = 0.0; peak = 0.0; dd = 0.0; last_bucket = None; cur = None; prev = None
    days_net = {}; worst = 0.0; open_max = 0
    def total(p): return sum(n * d * (p - e) - spread * n for d, e, n in st)
    def settle(a, b):
        nonlocal won, lost, net, peak, dd, worst
        if not st: return
        A = sum(n * d for d, e, n in st); Pa, Pb = total(a), total(b)
        for lvl, is_t in ((tgt, True), (-stop, False)):
            if is_t and Pa >= lvl: hit, px = True, a
            elif (not is_t) and Pa <= lvl: hit, px = True, a
            elif is_t and Pb >= lvl > Pa: hit, px = True, (a + (lvl - Pa) / A if A else a)
            elif (not is_t) and Pb <= lvl < Pa: hit, px = True, (a + (lvl - Pa) / A if A else a)
            else: hit = False
            if hit:
                res = total(px); net += res; worst = min(worst, res)
                if res > 0: won += 1
                else: lost += 1
                st.clear(); peak = max(peak, net); dd = max(dd, peak - net); return
    for (t, o, h, l, c, v) in m1:
        b = t - t % (tf * 60)
        if b != last_bucket:
            if cur: prev = cur
            cur = [o, c]; last_bucket = b
            if prev:
                d = 1 if prev[1] > prev[0] else (-1 if prev[1] < prev[0] else 0)
                if mode == "both": d = 1 if (b // (tf * 60)) % 2 else -1
                room = cap - sum(s[2] for s in st)
                if d and room > 0:
                    k = min(per_candle, room); st.append([d, o, k]); trades += k
                    open_max = max(open_max, sum(s[2] for s in st))
        else:
            cur[1] = c
        before = net
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a2, b2 in zip(path, path[1:]): settle(a2, b2)
        key = U(t).strftime("%m-%d"); days_net[key] = days_net.get(key, 0.0) + (net - before)
    return trades, won, lost, net, dd, days_net, worst

for args in (dict(), dict(spread=0.30), dict(stop=5.0), dict(stop=20.0), dict(mode="both"), dict(tf=5)):
    tr, w, ls, net, dd, dn, worst = run(**args)
    td = len(dn)
    print("%-22s trades %6d | baskets won %5d, stopped %4d (%.1f%% won) | net %+8.0f $ | %+6.1f $/day | worst dip %5.0f $ | days up %d/%d" % (
        ", ".join("%s=%s" % kv for kv in args.items()) or "as built", tr, w, ls, 100 * w / max(1, w + ls), net, net / max(1, td), dd,
        sum(1 for x in dn.values() if x > 0), td))
