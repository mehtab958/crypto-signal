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

def run(per_candle=5, tf=5, tgt=1.0, stop=2.0, spread=0.20, cap=25, mode="last"):
    """Candle5 rules, 0.01 lot per trade (1 oz: $1 per $1 move). Bid prices; buys enter at bid+spread."""
    stacks = []          # [dir, entry_bid, n]
    wins = losses = 0; net = 0.0; peak = 0.0; dd = 0.0; last_bucket = None; cur = None; prev = None; days_net = {}
    def settle(px_path):
        nonlocal wins, losses, net, peak, dd
        for a, b in zip(px_path, px_path[1:]):
            for st in list(stacks):
                d, e, n = st
                tp = e + spread + tgt if d > 0 else e - tgt - spread      # bid level that hits the target
                sl = e + spread - stop if d > 0 else e + stop - spread    # bid level that hits the stop
                if d > 0:
                    hit_tp = b >= tp and b > a; hit_sl = b <= sl and b < a
                else:
                    hit_tp = b <= tp and b < a; hit_sl = b >= sl and b > a
                if hit_tp: wins += n; net += n * tgt; stacks.remove(st)
                elif hit_sl: losses += n; net -= n * stop; stacks.remove(st)
            peak = max(peak, net); dd = max(dd, peak - net)
    for (t, o, h, l, c, v) in m1:
        b5 = t - t % (tf * 60)
        if b5 != last_bucket:
            if cur: prev = cur
            cur = [o, c]; last_bucket = b5
            if prev:
                d = 1 if prev[1] > prev[0] else (-1 if prev[1] < prev[0] else 0)
                if mode == "both": d = 1 if (b5 // (tf * 60)) % 2 else -1
                room = cap - sum(s[2] for s in stacks)
                if d and room > 0: stacks.append([d, o, min(per_candle, room)])
        else:
            cur[1] = c
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        before = net
        settle(path)
        k = U(t).strftime("%m-%d"); days_net[k] = days_net.get(k, 0.0) + (net - before)
    n = wins + losses
    return n, wins, net, dd, days_net

for args in (dict(), dict(spread=0.30), dict(tgt=1.0, stop=1.0), dict(mode="both"), dict(tf=1)):
    n, w, net, dd, dn = run(**args)
    td = len(dn)
    print("%-28s trades %6d | won %4.1f%% (break-even %d%%) | net %+9.0f $ at 0.01 lot | %+6.0f $/day | worst dip %6.0f $ | days up %d/%d" % (
        ", ".join("%s=%s" % kv for kv in args.items()) or "as built (5m, 5x, +1/-2)", n, 100 * w / max(1, n),
        round(100 * args.get("stop", 2.0) / (args.get("stop", 2.0) + args.get("tgt", 1.0))), net, net / max(1, td), dd,
        sum(1 for x in dn.values() if x > 0), td))
