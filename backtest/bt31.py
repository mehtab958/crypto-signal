#!/usr/bin/env python3
"""(bt31 = SMC + VSA confirmation on 6 months of gold) Big strategy search: 13 strategies x 4 timeframes (1/3/5/15 min) x trend filter on/off x London+NY hours
on/off x 9 exits (stop 1.0/1.5/2.0 ATR, target 1/1.5/2 x stop) = 1,872 setups, on ~6 months of 1-minute data.
SYM=gold: real XAUUSD (Dukascopy), cost $0.30 per 0.01 lot.  SYM=btc: BTCUSDT (Binance), cost 0.04% of price.
Results are $ per 0.01 lot. One trade at a time per setup, max hold 4 h. Inside a 1-minute candle the path is
open-low-high-close (green) or open-high-low-close (red).
Survivor rule (fixed before looking): every third of the test (P1, P2, P3) has >= 10 trades and is in profit,
4+ of the 6 months are in profit, 60+ trades in total.
Luck check: the same 1,872 setups with each trade's direction replaced by a coin flip; how many of those
'survive' shows how many survivors luck alone produces."""
import os, sys, time, json, lzma, struct, random, urllib.request
from datetime import datetime, timezone
from concurrent.futures import ThreadPoolExecutor
import numpy as np
import backtest as B, bt2
from smc import SMC_VSA

SYM = os.environ.get("SYM", "gold"); GOLD = SYM == "gold"; DAYS = 186
U = lambda t: datetime.fromtimestamp(t, timezone.utc)

def duka_day(t):
    d = U(t)
    url = "https://datafeed.dukascopy.com/datafeed/XAUUSD/%04d/%02d/%02d/BID_candles_min_1.bi5" % (d.year, d.month - 1, d.day)
    for a in range(8):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"}), timeout=40) as r:
                data = r.read()
            break
        except Exception as e:
            if "404" in str(e): return []
            time.sleep(3 * (a + 1))
    else:
        return None
    if not data: return []
    raw = lzma.decompress(data, format=lzma.FORMAT_ALONE); out = []
    for k in range(0, len(raw) - 23, 24):
        sec, o, c, l, h, v = struct.unpack(">IIIIIf", raw[k:k + 24])
        if v > 0: out.append((t + sec, o / 1000, h / 1000, l / 1000, c / 1000, v))
    return out

def fetch_gold():
    day0 = int(time.time()) // 86400 * 86400 - DAYS * 86400
    ts = [day0 + k * 86400 for k in range(DAYS + 1)]
    with ThreadPoolExecutor(3) as ex: days = list(ex.map(duka_day, ts))
    for rnd in range(3):
        miss = [k for k, x in enumerate(days) if x is None]
        if not miss: break
        time.sleep(20)
        for k in miss: days[k] = duka_day(ts[k])
    print("gold days: %d ok, %d failed" % (sum(x is not None for x in days), sum(x is None for x in days)))
    return [b for x in days if x for b in x]

def fetch_btc():
    end = int(time.time() // 60 * 60 * 1000); t = end - DAYS * 86400 * 1000; out = []
    while t < end:
        rows = B.get("https://data-api.binance.vision/api/v3/klines?symbol=BTCUSDT&interval=1m&limit=1000&startTime=%d" % t)
        if not rows: break
        for k in rows: out.append((int(k[0]) // 1000, float(k[1]), float(k[2]), float(k[3]), float(k[4]), float(k[5])))
        t = rows[-1][0] + 60000
    return out

import glob, gzip as _gz
if GOLD and (glob.glob("gold_part_*.json.gz") or os.path.exists("gold180.json.gz")):
    _d = {}
    for f in ["gold180.json.gz"] + sorted(glob.glob("gold_part_*.json.gz")):
        if os.path.exists(f):
            for x in json.load(_gz.open(f, "rt")): _d[x[0]] = tuple(x)
    m1 = [_d[k] for k in sorted(_d)]
    json.dump(m1, _gz.open("gold180.json.gz", "wt"))
    print("gold candles from the 4-part download: %d" % len(m1))
else:
    m1 = fetch_gold() if GOLD else fetch_btc()
if GOLD: m1 = [b for b in m1 if B.gold_open(b[0])]
m1.sort(); n1 = len(m1)
T1 = np.array([b[0] for b in m1]); O1 = np.array([b[1] for b in m1]); H1 = np.array([b[2] for b in m1])
L1 = np.array([b[3] for b in m1]); C1 = np.array([b[4] for b in m1])
idx = {t: k for k, t in enumerate(T1.tolist())}
t0, t1 = m1[0][0] + 5 * 86400, m1[-1][0]
edges = [t0 + (t1 - t0) * k // 3 for k in range(4)]
def period(t): return 0 if t < edges[1] else (1 if t < edges[2] else 2)
SCALE = 1.0 if GOLD else 0.01           # $ per 0.01 lot for a 1.0 price move
def cost(p): return 0.30 if GOLD else 0.0004 * p
HOLD = 240
COMBOS = [(ks, R) for ks in (1.0, 1.5, 2.0) for R in (1.0, 1.5, 2.0)]
BIG = 10 ** 9
print("%s: %d candles %s -> %s | price %.2f -> %.2f | P1 to %s, P2 to %s, P3 to %s" % (
    SYM, n1, U(m1[0][0]).date(), U(m1[-1][0]).date(), m1[0][4], m1[-1][4], U(edges[1]).date(), U(edges[2]).date(), U(edges[3]).date()))
sys.stdout.flush()

def exits(k, s, av):
    e = O1[k]; end = min(n1, k + HOLD)
    h, l = H1[k:end], L1[k:end]; green = C1[k:end] >= O1[k:end]; c = cost(e); out = []
    for ks, R in COMBOS:
        sd = ks * av; td = R * sd
        if s > 0: st = l <= e - sd; tg = h >= e + td
        else: st = h >= e + sd; tg = l <= e - td
        js = int(st.argmax()) if st.any() else BIG
        jt = int(tg.argmax()) if tg.any() else BIG
        if js == BIG and jt == BIG: j = end - 1 - k; pnl = (C1[end - 1] - e) * s
        elif js < jt: j = js; pnl = -sd
        elif jt < js: j = jt; pnl = td
        else:
            j = js; stop_first = bool(green[j]) if s > 0 else not bool(green[j])
            pnl = -sd if stop_first else td
        out.append(((pnl - c) * SCALE, k + j))
    return out

rng = random.Random(7)
results = {}       # key -> dict(per=[[n, net, wins]*3], mon={}, trades=[...])
for tf in (5, 15):
    bars = B.agg(m1, tf); d = B.Ind(bars); a = bt2.atr(bars)
    ct = [b[0] + tf * 60 for b in bars]
    m15 = B.htf_trend(B.agg(m1, 15), ct); h1 = B.htf_trend(B.agg(m1, 60), ct)
    d.T = [b[0] for b in bars]
    for name, fn in SMC_VSA:
        sigs = []
        for i in range(110, len(bars) - 1):
            t = ct[i]
            if t < t0 or t not in idx: continue
            if GOLD and not B.gold_open(t): continue
            s = fn(d, i)
            if not s or a[i] <= 0: continue
            k = idx[t]
            sigs.append((t, s, m15[i] == s and h1[i] == s, m15[i] == -s and h1[i] == -s,
                         7 <= U(t).hour < 17, exits(k, s, a[i]), exits(k, -s, a[i]), rng.choice((1, -1))))
        for htf in (0, 1):
            for sess in (0, 1):
                for ci, (ks, R) in enumerate(COMBOS):
                    for null in (0, 1):
                        per = [[0, 0.0, 0] for _ in range(3)]; mon = {}; busy = 0; trades = []
                        for t, s, tok, tokr, sok, ex, exr, r in sigs:
                            if t < busy: continue
                            if null:
                                same = r == s; trend_ok = tok if same else tokr; e = ex if same else exr
                            else:
                                trend_ok = tok; e = ex
                            if (htf and not trend_ok) or (sess and not sok): continue
                            pnl, j = e[ci]; busy = int(T1[j]) + 60
                            pnl = float(pnl); p = per[period(t)]; p[0] += 1; p[1] += pnl; p[2] += int(pnl > 0)
                            mk = U(t).strftime("%Y-%m"); mon[mk] = mon.get(mk, 0.0) + pnl
                            if not null: trades.append((t, int(T1[j]), pnl))
                        results[(tf, name, htf, sess, ks, R, null)] = dict(per=per, mon=mon, trades=trades)
    print("tf %d done (%d setups so far)" % (tf, len(results) // 2)); sys.stdout.flush()

def survives(r):
    per, mon = r["per"], r["mon"]
    if any(p[0] < 10 or p[1] <= 0 for p in per): return False
    full = [v for k, v in mon.items()]
    if sum(1 for v in full if v > 0) < 4: return False
    return sum(p[0] for p in per) >= 60

real = {k: v for k, v in results.items() if k[6] == 0}
null = {k: v for k, v in results.items() if k[6] == 1}
sr = [k for k, v in real.items() if survives(v)]
sn = [k for k, v in null.items() if survives(v)]
days = (t1 - t0) / 86400
print("\n==== %s SMC + VSA: %d setups tested ====" % (SYM.upper(), len(real)))
for nm, grp in (("real setups", real), ("coin-flip copies", null)):
    act = [v for v in grp.values() if sum(p[0] for p in v["per"]) >= 30]
    print("%-17s: %4d with 30+ trades | profitable over all 6 months: %4d (%.0f%%) | survivors: %d" % (
        nm, len(act), sum(1 for v in act if sum(p[1] for p in v["per"]) > 0),
        100 * sum(1 for v in act if sum(p[1] for p in v["per"]) > 0) / max(1, len(act)), len(sr if grp is real else sn)))

def lab(k):
    tf, name, htf, sess, ks, R, _ = k
    return "m%-2d %-9s trend=%-3s hours=%-3s stop %.1fATR tgt %.1fx" % (tf, name, "on" if htf else "off", "LN" if sess else "all", ks, R)
def st(p): return "%4d tr %3d%% %+8.1f" % (p[0], round(100 * p[2] / p[0]) if p[0] else 0, p[1])

# honest walk-forward: pick the 30 best on P1 only, look at what they did afterwards
pick = sorted([(k, v) for k, v in real.items() if v["per"][0][0] >= 30 and v["per"][0][1] > 0],
              key=lambda kv: -kv[1]["per"][0][1] / kv[1]["per"][0][0])[:30]
oos = [kv[1]["per"][1][1] + kv[1]["per"][2][1] for kv in pick]
print("\nWALK-FORWARD: the 30 best setups chosen on P1 only, then P2+P3 (4 unseen months):")
print("  %d of 30 made money afterwards | their combined P2+P3 result: %+.1f $ per 0.01 lot" % (sum(1 for x in oos if x > 0), sum(oos)))
for k, v in pick[:10]:
    print("  %s P1 %s | P2 %s | P3 %s" % (lab(k), st(v["per"][0]), st(v["per"][1]), st(v["per"][2])))

sr.sort(key=lambda k: -sum(p[1] for p in real[k]["per"]))
print("\nSURVIVORS (%d real vs %d from coin flips):" % (len(sr), len(sn)))
for k in sr[:40]:
    v = real[k]; n = sum(p[0] for p in v["per"])
    print("  %s P1 %s | P2 %s | P3 %s | %.1f tr/day | months+ %d/%d" % (lab(k), st(v["per"][0]), st(v["per"][1]), st(v["per"][2]),
          n / days, sum(1 for x in v["mon"].values() if x > 0), len(v["mon"])))

# all survivors together, 0.01 lot each
tr = sorted(x for k in sr for x in real[k]["trades"])
if tr:
    eq = 0.0; pk = 0.0; dd = 0.0; mon = {}
    for t, te, p in sorted(tr, key=lambda x: x[1]):
        eq += p; pk = max(pk, eq); dd = max(dd, pk - eq); mk = U(t).strftime("%Y-%m"); mon[mk] = mon.get(mk, 0.0) + p
    print("\nALL SURVIVORS TOGETHER (0.01 lot each): %d trades (%.1f/day) | net %+.1f $ | max drawdown %.1f $ | by month: %s" % (
        len(tr), len(tr) / days, eq, dd, "  ".join("%s %+.0f" % kv for kv in sorted(mon.items()))))
json.dump([dict(sym=SYM, tf=k[0], strat=k[1], trend=k[2], sess=k[3], stop=k[4], tgt=k[5],
                per=real[k]["per"], mon=real[k]["mon"]) for k in sr], open("smcvsa_survivors_%s.json" % SYM, "w"), indent=1)
