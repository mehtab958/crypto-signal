#!/usr/bin/env python3
"""(bt48) SNIPER: pin-point 1-minute entries on gold, at most ONE trade per 5-minute candle, small stop, 1:2 target.
6 months of real gold 1m. Each 1-minute trigger (13 classic + SMC + VSA + "confluence" = 2 or 3 triggers agreeing on
the same candle) x 15m+1h trend filter on/off x London+NY hours on/off x stop 0.5 / 1.0 / 1.5 ATR(1m) x max hold 10 / 30 min.
Target always 2 x stop. Entry at the next 1-minute open. Cost $0.30 per oz per trade (spread) - big next to a small stop.
One trade at a time, one per 5-minute candle. Survivors (fixed before looking): every third in profit with >= 10 trades,
4+ of 6 months in profit, 60+ trades. Luck check: the same setups with coin-flip direction."""
import json, gzip, sys, random
from datetime import datetime, timezone
import numpy as np
import backtest as B, bt2
import smc as SM
from vsa import VSA

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
m1.sort(); n1 = len(m1)
T1 = np.array([b[0] for b in m1]); O1 = np.array([b[1] for b in m1]); H1 = np.array([b[2] for b in m1])
L1 = np.array([b[3] for b in m1]); C1 = np.array([b[4] for b in m1])
t0, t1 = int(T1[0]) + 2 * 86400, int(T1[-1])
edges = [t0 + (t1 - t0) * q // 3 for q in range(4)]
period = lambda t: 0 if t < edges[1] else (1 if t < edges[2] else 2)
print("gold 1m %d candles %s -> %s" % (n1, U(t0).date(), U(t1).date())); sys.stdout.flush()
BIG = 10 ** 9
STOPS = (0.5, 1.0, 1.5); HOLDS = (10, 30)

def exits(k, s, av):
    e = O1[k]; out = []
    for hold in HOLDS:
        end = min(n1, k + hold); h, l = H1[k:end], L1[k:end]; green = C1[k:end] >= O1[k:end]
        for ks in STOPS:
            sd = ks * av; td = 2 * sd
            if s > 0: st = l <= e - sd; tg = h >= e + td
            else: st = h >= e + sd; tg = l <= e - td
            js = int(st.argmax()) if st.any() else BIG; jt = int(tg.argmax()) if tg.any() else BIG
            if js == BIG and jt == BIG: j = end - 1 - k; pnl = (C1[end - 1] - e) * s
            elif js < jt: j = js; pnl = -sd
            elif jt < js: j = jt; pnl = td
            else:
                j = js; stop_first = bool(green[j]) if s > 0 else not bool(green[j]); pnl = -sd if stop_first else td
            out.append(((pnl - 0.30) / sd, pnl - 0.30, k + j))
    return out

d = B.Ind(m1); d.T = [b[0] for b in m1]; a1 = bt2.atr(m1)
ct = [b[0] + 60 for b in m1]
tr15 = B.htf_trend(B.agg(m1, 15), ct); tr60 = B.htf_trend(B.agg(m1, 60), ct)
STRATS = list(B.STRATS) + [x for x in SM.SMC[:3]] + [x for x in VSA[:4]]
names = [n for n, _ in STRATS]
# raw signals per candle
raw = {}
for name, fn in STRATS:
    v = np.zeros(n1, dtype=np.int8)
    for i in range(110, n1 - 1):
        if ct[i] < t0: continue
        s = fn(d, i)
        if s: v[i] = s
    raw[name] = v
    print("  %-11s %6d signals" % (name, int(np.count_nonzero(v)))); sys.stdout.flush()
tot = sum(raw[nm].astype(np.int32) for nm in names)
cnt = sum((raw[nm] != 0).astype(np.int32) for nm in names)
for need in (2, 3):
    v = np.zeros(n1, dtype=np.int8)
    for i in np.nonzero(cnt >= need)[0]:
        if abs(int(tot[i])) >= need: v[i] = 1 if tot[i] > 0 else -1     # at least `need` triggers, all one way
    raw["confl%d" % need] = v; names.append("confl%d" % need)
    print("  confl%d      %6d signals" % (need, int(np.count_nonzero(v)))); sys.stdout.flush()

rng = random.Random(11)
real = {}; null = {}
for name in names:
    idxs = np.nonzero(raw[name])[0]
    sigs = []
    for i in idxs:
        if i + 1 >= n1 or a1[i] <= 0: continue
        s = int(raw[name][i]); k = i + 1
        if T1[k] - T1[i] > 120: continue
        sigs.append((int(ct[i]), s, tr15[i] == s and tr60[i] == s, tr15[i] == -s and tr60[i] == -s, 7 <= U(int(ct[i])).hour < 17,
                     exits(k, s, a1[i]), exits(k, -s, a1[i]), rng.choice((1, -1))))
    for htf in (0, 1):
        for sess in (0, 1):
            for ci in range(len(STOPS) * len(HOLDS)):
                for nl in (0, 1):
                    busy = 0; used5 = set(); per = [[0, 0.0] for _ in range(3)]; mon = {}; n = w = 0; R = usd = 0.0
                    for t, s, tok, tokr, sok, ex, exr, coin in sigs:
                        if t < busy or (t // 300) in used5: continue
                        same = (coin == s) if nl else True
                        trend_ok = tok if same else tokr; e = ex if same else exr
                        if (htf and not trend_ok) or (sess and not sok): continue
                        r, pnl, j = e[ci]; busy = int(T1[j]) + 60; used5.add(t // 300)
                        n += 1; w += r > 0; R += r; usd += pnl; p = per[period(t)]; p[0] += 1; p[1] += r
                        mk = U(t).strftime("%m"); mon[mk] = mon.get(mk, 0.0) + r
                    (null if nl else real)[(name, htf, sess, ci)] = dict(n=n, w=w, R=R, usd=usd, per=per, mon=mon)

def survives(v):
    if any(p[0] < 10 or p[1] <= 0 for p in v["per"]): return False
    if sum(1 for x in v["mon"].values() if x > 0) < 4: return False
    return v["n"] >= 60
def lab(k):
    name, htf, sess, ci = k; hold = HOLDS[ci // len(STOPS)]; ks = STOPS[ci % len(STOPS)]
    return "%-10s trend=%-3s hours=%-3s stop %.1fATR(1m) hold %2dmin" % (name, "on" if htf else "off", "LN" if sess else "all", ks, hold)
sr = [k for k, v in real.items() if survives(v)]; sn = [k for k, v in null.items() if survives(v)]
print("\n%d setups | survivors: real %d, coin flips %d | in profit: real %d, coin %d" % (
    len(real), len(sr), len(sn), sum(1 for v in real.values() if v["R"] > 0), sum(1 for v in null.values() if v["R"] > 0)))
for k in sorted(sr, key=lambda k: -real[k]["R"])[:15]:
    v = real[k]; c = null[k]
    print("  %s | %4d trades won %2d%% total %+6.1fR (%+7.0f $ per 0.01 lot) | P1 %+5.1f P2 %+5.1f P3 %+5.1f | coin %+6.1fR" % (
        lab(k), v["n"], round(100 * v["w"] / v["n"]), v["R"], v["usd"], v["per"][0][1], v["per"][1][1], v["per"][2][1], c["R"]))
print("\nBest by total R (any):")
for k in sorted(real, key=lambda k: -real[k]["R"])[:8]:
    v = real[k]; c = null[k]
    print("  %s | %4d trades won %2d%% total %+6.1fR | P1 %+5.1f P2 %+5.1f P3 %+5.1f | coin %+6.1fR" % (
        lab(k), v["n"], round(100 * v["w"] / max(1, v["n"])), v["R"], v["per"][0][1], v["per"][1][1], v["per"][2][1], c["R"]))
