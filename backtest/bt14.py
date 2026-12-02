#!/usr/bin/env python3
"""GoldMasterBot and GoldWickBot (the user's cBots, as fixed and compiled) on ~6 months of real 1-minute XAUUSD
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

DAYS = 186; COST = 0.30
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

t_start = time.time()
day0 = int(time.time()) // 86400 * 86400 - DAYS * 86400
ts = [day0 + k * 86400 for k in range(DAYS + 1)]
with ThreadPoolExecutor(8) as ex: days = list(ex.map(duka_day, ts))
for rnd in range(3):
    miss = [k for k, x in enumerate(days) if x is None]
    if not miss or time.time() - t_start > 900: break
    time.sleep(10)
    for k in miss:
        days[k] = duka_day(ts[k], tries=3); time.sleep(0.5)
weekdays = [k for k in range(len(ts)) if U(ts[k]).weekday() < 5]
print("gold days: %d weekdays, %d downloaded with data, %d failed (%.0f s)" % (
    len(weekdays), sum(1 for k in weekdays if days[k]), sum(1 for x in days if x is None), time.time() - t_start))
m1 = sorted({b[0]: b for x in days if x for b in x if B.gold_open(b[0])}.values())
print("1-minute candles: %d, %s -> %s, price %.0f -> %.0f" % (len(m1), U(m1[0][0]).date(), U(m1[-1][0]).date(), m1[0][4], m1[-1][4]))
sys.stdout.flush()

MASTER = dict(name="GoldMasterBot", risk=2.5, rr=1.6, be=0.8, trail_start=1.1, trail=25, maxday=20, h0=6, h1=21,
              body=1.55, other=1.25, frac=0.44, closef=0.45, vn=12, vk=1.22, off_in=1, off_sl=3, minrisk=8, mincount=40)
WICK = dict(name="GoldWickBot", risk=1.0, rr=2.0, be=0, trail_start=0, trail=0, maxday=10 ** 9, h0=7, h1=20,
            body=2.3, other=2.0, frac=0.60, closef=0.55, vn=20, vk=1.6, off_in=2, off_sl=5, minrisk=15, mincount=30)

def wick(cfg, b, up):
    o, h, l, c = b[1], b[2], b[3], b[4]; body = abs(c - o); rng = h - l
    lw = min(o, c) - l; uw = h - max(o, c)
    if rng == 0 or body == 0: return False
    if up: return lw > body * cfg["body"] and lw > uw * cfg["other"] and lw / rng > cfg["frac"] and c > l + rng * cfg["closef"]
    return uw > body * cfg["body"] and uw > lw * cfg["other"] and uw / rng > cfg["frac"] and c < h - rng * cfg["closef"]

def run(cfg, tf, pip, start=1000.0):
    bal = start; pend = []; pos = []; closed = []
    last_bucket = None; tf_bars = []; cur = None
    day = None; today = 0; placed = rejected = 0; peak = bal; mdd = 0.0; max_open = 0; prev_t = prev_c = None

    def close(p, price, t, why):
        nonlocal bal, peak, mdd
        pnl = p["u"] * p["d"] * (price - p["e"]) - COST * p["u"]
        bal += pnl; closed.append((p["t"], t, pnl, why, pnl / max(1e-9, p["u"] * p["r"])))
        peak = max(peak, bal); mdd = max(mdd, (peak - bal) / peak)

    def manage(p, a, b, t):
        """continuous move a -> b for one position; returns True if it closed"""
        d = p["d"]
        if d * (b - a) < 0 or a == b:                      # against (or flat): stop
            if d * (b - p["sl"]) <= 0:
                close(p, p["sl"] if d * (a - p["sl"]) > 0 else a, t, "stop" if not p["moved"] else "trail/BE"); return True
            return False
        if d * (b - p["tp"]) >= 0:
            close(p, p["tp"] if d * (a - p["tp"]) < 0 else a, t, "target"); return True
        prof = d * (b - p["e"]); R = p["r"]
        if cfg["be"] > 0 and prof >= R * cfg["be"]:
            be = p["e"] + d * 2 * pip
            if d * (p["sl"] - be) < 0: p["sl"] = be; p["moved"] = True
        if cfg["trail_start"] > 0 and prof >= R * cfg["trail_start"]:
            ns = b - d * cfg["trail"] * pip
            if d * (ns - p["sl"]) > 0: p["sl"] = ns; p["moved"] = True
        return False

    def segment(a, b, t):
        for p in list(pos):
            if manage(p, a, b, t): pos.remove(p)
        for o in list(pend):                               # stop orders triggered in this move
            d = o["d"]
            if d * (b - a) > 0 and d * (b - o["e"]) >= 0:
                fill = o["e"] if d * (a - o["e"]) < 0 else a
                p = dict(d=d, e=fill, sl=o["sl"], tp=o["tp"], u=o["u"], r=abs(o["tp"] - fill) / cfg["rr"], t=t, moved=False)
                pend.remove(o)
                if not manage(p, fill, b, t): pos.append(p)

    for (t, o, h, l, c, v) in m1:
        bucket = t - t % (tf * 60)
        if bucket != last_bucket:
            if cur: tf_bars.append(cur)
            cur = [bucket, o, h, l, c, v]; last_bucket = bucket
            # ---- OnBar: the candle that just closed is tf_bars[-1]
            dd = t // 86400
            if dd != day: day = dd; today = 0
            hour = U(t).hour
            if len(tf_bars) >= cfg["mincount"] and today < cfg["maxday"] and cfg["h0"] <= hour <= cfg["h1"]:
                i = len(tf_bars) - 1; bb = tf_bars[i]
                avg = sum(x[5] for x in tf_bars[i - cfg["vn"]:i]) / cfg["vn"]
                hv = bb[5] > avg * cfg["vk"]
                for d in (1, -1):
                    if not (hv and wick(cfg, bb, d > 0)): continue
                    pend[:] = [x for x in pend if x["d"] != d]                 # cancel old orders this way
                    e = bb[2] + d * cfg["off_in"] * pip if d > 0 else bb[3] - cfg["off_in"] * pip
                    sl = bb[3] - cfg["off_sl"] * pip if d > 0 else bb[2] + cfg["off_sl"] * pip
                    rp = abs(e - sl) / pip
                    if rp < cfg["minrisk"]: continue
                    units = math.floor(bal * cfg["risk"] / 100 / abs(e - sl))   # oz; 1 oz = 0.01 lot = minimum
                    if units < 1: continue
                    if d * (o - e) >= 0: rejected += 1; continue                # price already past the stop level
                    pend.append(dict(d=d, e=e, sl=sl, tp=e + d * rp * cfg["rr"] * pip, u=units))
                    today += 1; placed += 1
        else:
            cur[2] = max(cur[2], h); cur[3] = min(cur[3], l); cur[4] = c; cur[5] += v
        if prev_c is not None:
            if t - prev_t > 180:                               # market was closed (weekend / daily break): jump to the open
                for p in list(pos):
                    if p["d"] * (o - p["sl"]) <= 0 or p["d"] * (o - p["tp"]) >= 0: close(p, o, t, "gap"); pos.remove(p)
                for x in list(pend):
                    if x["d"] * (o - x["e"]) >= 0:
                        pend.remove(x); pos.append(dict(d=x["d"], e=o, sl=x["sl"], tp=x["tp"], u=x["u"], r=abs(x["tp"] - o) / cfg["rr"], t=t, moved=False))
            else:
                segment(prev_c, o, t)
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a, b2 in zip(path, path[1:]): segment(a, b2, t)
        max_open = max(max_open, len(pos))
        prev_t, prev_c = t, c
    for p in pos: close(p, m1[-1][4], m1[-1][0], "open at end")
    return bal, closed, placed, rejected, mdd, max_open

print()
for cfg, tfs in ((MASTER, (5,)), (WICK, (5, 15))):
    for tf in tfs:
        for pip in (0.01, 0.10):
            bal, cl, placed, rej, mdd, mo = run(cfg, tf, pip)
            n = len(cl); w = sum(1 for x in cl if x[2] > 0)
            mon = {}
            for x in cl:
                k = U(x[0]).strftime("%Y-%m"); mon[k] = mon.get(k, 0.0) + x[2]
            why = {}
            for x in cl: why[x[3]] = why.get(x[3], 0) + 1
            avg_r = sum(x[4] for x in cl) / n if n else 0
            print("%s m%d, pip $%.2f: $1000 -> $%.0f (%+.0f%%) | orders %d, filled %d (%.1f/day), won %d%% | avg %+.2fR per trade | max drawdown %.0f%% | most open at once %d"
                  % (cfg["name"], tf, pip, bal, (bal / 1000 - 1) * 100, placed, n, n / (DAYS * 5 / 7), round(100 * w / n) if n else 0, avg_r, 100 * mdd, mo))
            print("   exits: %s" % ", ".join("%s %d" % kv for kv in sorted(why.items(), key=lambda kv: -kv[1])))
            print("   by month ($): " + "  ".join("%s %+.0f" % kv for kv in sorted(mon.items())))
            sys.stdout.flush()
