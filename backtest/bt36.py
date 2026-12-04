#!/usr/bin/env python3
"""(bt36) Candle5 for BITCOIN with everything in it: the v6 entries plus SMC (order block, CHoCH, IDM), MMC (Asian range
sweep), VSA (no demand/no supply, stopping volume, upthrust/spring, test) and Raja Banks' Malaysian SnR, on ~6 months of
BTCUSDT 1-minute candles (Binance). Each strategy x m5/m15 x trend filter on/off x London+NY hours on/off x 9 exits
(stop 1.0/1.5/2.0 ATR, target 1/1.5/2 x stop). Cost 0.04% of price per trade. $ per 0.01 BTC. One trade at a time per
setup, max hold 24 h (as in Candle5). Inside a 1-minute candle the path is open-low-high-close (green) or open-high-low-close (red).
Survivor rule (fixed before looking): every third (P1, P2, P3) has >= 10 trades and is in profit, 4+ of 6 months in profit,
60+ trades. Luck check: every setup again with coin-flip directions.
Bot pick (walk-forward): for each strategy, the best setup chosen on P1+P2 only, then its P3 (2 unseen months)."""
import os, sys, time, json, random, gzip
from datetime import datetime, timezone
import numpy as np
import backtest as B, bt2
import smc as SM
from vsa import VSA
from msnr import MSNR

DAYS = 186
U = lambda t: datetime.fromtimestamp(t, timezone.utc)

def fetch_btc():
    end = int(time.time() // 60 * 60 * 1000); t = end - DAYS * 86400 * 1000; out = []
    while t < end:
        rows = B.get("https://data-api.binance.vision/api/v3/klines?symbol=BTCUSDT&interval=1m&limit=1000&startTime=%d" % t)
        if not rows: break
        for k in rows: out.append((int(k[0]) // 1000, float(k[1]), float(k[2]), float(k[3]), float(k[4]), float(k[5])))
        t = rows[-1][0] + 60000
    return out

if os.path.exists("btc186.json.gz"):
    m1 = [tuple(x) for x in json.load(gzip.open("btc186.json.gz", "rt"))]
else:
    m1 = fetch_btc(); json.dump(m1, gzip.open("btc186.json.gz", "wt"))
m1.sort(); n1 = len(m1)
T1 = np.array([b[0] for b in m1]); O1 = np.array([b[1] for b in m1]); H1 = np.array([b[2] for b in m1])
L1 = np.array([b[3] for b in m1]); C1 = np.array([b[4] for b in m1])
idx = {t: k for k, t in enumerate(T1.tolist())}
t0, t1 = m1[0][0] + 5 * 86400, m1[-1][0]
edges = [t0 + (t1 - t0) * k // 3 for k in range(4)]
def period(t): return 0 if t < edges[1] else (1 if t < edges[2] else 2)
HOLD = 1440
COMBOS = [(ks, R) for ks in (1.0, 1.5, 2.0) for R in (1.0, 1.5, 2.0)]
BIG = 10 ** 9
print("BTC: %d candles %s -> %s | price %.0f -> %.0f | P1 to %s, P2 to %s, P3 to %s" % (
    n1, U(m1[0][0]).date(), U(m1[-1][0]).date(), m1[0][4], m1[-1][4], U(edges[1]).date(), U(edges[2]).date(), U(edges[3]).date()))
sys.stdout.flush()

FAMILY = {}
STRATS = []
for nm, fn in B.STRATS: STRATS.append((nm, fn)); FAMILY[nm] = "classic"
for nm, fn in SM.SMC[:3]: STRATS.append((nm, fn)); FAMILY[nm] = "SMC"
STRATS.append(("mmc_asia", SM.mmc_asia)); FAMILY["mmc_asia"] = "MMC"
for nm, fn in VSA[:4]: STRATS.append((nm, fn)); FAMILY[nm] = "VSA"
for nm, fn in MSNR[:3]: STRATS.append((nm, fn)); FAMILY[nm] = "RajaBanks SnR"
for nm, fn in SM.SMC_VSA[3:]: STRATS.append((nm, fn)); FAMILY[nm] = "SMC+VSA"

def exits(k, s, av):
    e = O1[k]; end = min(n1, k + HOLD)
    h, l = H1[k:end], L1[k:end]; green = C1[k:end] >= O1[k:end]; c = 0.0004 * e; out = []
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
        out.append(((pnl - c) * 0.01, k + j))
    return out

rng = random.Random(7)
results = {}
for tf in (5, 15):
    bars = B.agg(m1, tf); d = B.Ind(bars); a = bt2.atr(bars)
    ct = [b[0] + tf * 60 for b in bars]
    m15 = B.htf_trend(B.agg(m1, 15), ct); h1 = B.htf_trend(B.agg(m1, 60), ct)
    d.T = [b[0] for b in bars]
    for name, fn in STRATS:
        sigs = []
        for i in range(110, len(bars) - 1):
            t = ct[i]
            if t < t0 or t not in idx: continue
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
                            trades.append((t, int(T1[j]), pnl))
                        results[(tf, name, htf, sess, ks, R, null)] = dict(per=per, mon=mon, trades=trades)
        print("  m%d %-11s %5d signals" % (tf, name, len(sigs))); sys.stdout.flush()

def survives(r):
    per, mon = r["per"], r["mon"]
    if any(p[0] < 10 or p[1] <= 0 for p in per): return False
    if sum(1 for v in mon.values() if v > 0) < 4: return False
    return sum(p[0] for p in per) >= 60

real = {k: v for k, v in results.items() if k[6] == 0}
null = {k: v for k, v in results.items() if k[6] == 1}
days = (t1 - t0) / 86400
def lab(k):
    tf, name, htf, sess, ks, R, _ = k
    return "m%-2d %-10s trend=%-3s hours=%-3s stop %.1fATR tgt %.1fx" % (tf, name, "on" if htf else "off", "LN" if sess else "all", ks, R)
def st(p): return "%4d tr %3d%% %+7.1f" % (p[0], round(100 * p[2] / p[0]) if p[0] else 0, p[1])

print("\n==== BTC: %d setups tested (%d strategies) ====" % (len(real), len(STRATS)))
print("Survivors by family (real vs coin flips):")
for fam in ("classic", "SMC", "MMC", "VSA", "RajaBanks SnR", "SMC+VSA"):
    sr = sum(1 for k, v in real.items() if FAMILY[k[1]] == fam and survives(v))
    sn = sum(1 for k, v in null.items() if FAMILY[k[1]] == fam and survives(v))
    tot = sum(1 for k in real if FAMILY[k[1]] == fam)
    print("  %-14s %4d setups | survivors real %3d | coin flips %3d" % (fam, tot, sr, sn))

def picks_from(grp):
    out = {}
    for k, v in grp.items():
        p = v["per"]
        if p[0][0] < 15 or p[1][0] < 15 or p[0][1] <= 0 or p[1][1] <= 0: continue
        sc = p[0][1] + p[1][1]
        if k[1] not in out or sc > out[k[1]][1]: out[k[1]] = (k, sc)
    return [x[0] for x in out.values()]

def together(keys, grp, only_p3=False):
    tr = sorted(x for k in keys for x in grp[k]["trades"] if (not only_p3 or period(x[0]) == 2))
    busy = 0; eq = pk = dd = 0.0; n = w = 0; mon = {}
    for t, te, p in tr:
        if t < busy: continue
        busy = te + 60; eq += p; n += 1; w += p > 0; pk = max(pk, eq); dd = max(dd, pk - eq)
        mk = U(t).strftime("%Y-%m"); mon[mk] = mon.get(mk, 0.0) + p
    return n, w, eq, dd, mon

rp = picks_from(real); npk = picks_from(null)
print("\nWALK-FORWARD BOT PICK: best setup per strategy chosen on P1+P2 only, then P3 = %s -> %s (unseen):" % (
    U(edges[2]).date(), U(edges[3]).date()))
rp.sort(key=lambda k: -real[k]["per"][2][1])
for k in rp:
    v = real[k]
    print("  %-13s %s | P1 %s | P2 %s | P3 %s" % (FAMILY[k[1]], lab(k), st(v["per"][0]), st(v["per"][1]), st(v["per"][2])))
for nm, keys, grp in (("real picks", rp, real), ("coin-flip picks", npk, null)):
    n, w, eq, dd, mon = together(keys, grp, only_p3=True)
    print("  %-16s together in P3, one trade at a time: %4d trades | won %2d%% | net %+7.1f $ per 0.01 BTC | dip %6.1f" % (
        nm, n, round(100 * w / max(1, n)), eq, dd))
    print("  %-16s each pick alone in P3: %d of %d made money" % (nm, sum(1 for k in keys if grp[k]["per"][2][1] > 0), len(keys)))

on = [k for k in rp if real[k]["per"][2][1] > 0]
n, w, eq, dd, mon = together(on, real)
print("\nBOT SET (picks that also made money in P3; P3 used for this choice, so this is in-sample): %d setups" % len(on))
print("  6 months, one trade at a time: %d trades (%.1f/day) | won %d%% | net %+.1f $ per 0.01 BTC | worst dip %.1f $ | by month: %s" % (
    n, n / days, round(100 * w / max(1, n)), eq, dd, "  ".join("%s %+.0f" % kv for kv in sorted(mon.items()))))
json.dump([dict(tf=k[0], strat=k[1], family=FAMILY[k[1]], trend=k[2], sess=k[3], stop=k[4], tgt=k[5], per=real[k]["per"],
                on=k in on) for k in rp], open("bt36_btc_picks.json", "w"), indent=1)
