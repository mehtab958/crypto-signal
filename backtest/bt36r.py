#!/usr/bin/env python3
"""(bt36r) Candle5 BTC follow-up on the same 6 months of BTCUSDT 1m (from bt36):
1. best setup over the full 6 months for the families that had no walk-forward pick (MMC, VSA) and for SMC+VSA
2. results in R (1R = the stop) so they read as % of balance with risk-based lots: 1% risk per signal -> 1R = 1%
   for the bot set (the 5 setups that made money in P1, P2 and the unseen P3) and with every family switched on.
One basket at a time across setups, max hold 24 h, cost 0.04% of price per trade."""
import sys, json, gzip
from datetime import datetime, timezone
import numpy as np
import backtest as B, bt2
import smc as SM
from vsa import VSA
from msnr import MSNR

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("btc186.json.gz", "rt"))]
m1.sort(); n1 = len(m1)
T1 = np.array([b[0] for b in m1]); O1 = np.array([b[1] for b in m1]); H1 = np.array([b[2] for b in m1])
L1 = np.array([b[3] for b in m1]); C1 = np.array([b[4] for b in m1])
idx = {t: k for k, t in enumerate(T1.tolist())}
t0, t1 = m1[0][0] + 5 * 86400, m1[-1][0]
edges = [t0 + (t1 - t0) * k // 3 for k in range(4)]
def period(t): return 0 if t < edges[1] else (1 if t < edges[2] else 2)
HOLD = 1440; BIG = 10 ** 9
days = (t1 - t0) / 86400
FN = dict(B.STRATS); FN.update(dict(SM.SMC)); FN.update(dict(VSA)); FN.update(dict(MSNR)); FN.update(dict(SM.SMC_VSA))

def exit_r(k, s, av, ks, R):
    e = O1[k]; end = min(n1, k + HOLD)
    h, l = H1[k:end], L1[k:end]; green = C1[k:end] >= O1[k:end]; c = 0.0004 * e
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
    return (pnl - c) / sd, (pnl - c) * 0.01, k + j

feeds = {}
def feed(tf):
    if tf not in feeds:
        bars = B.agg(m1, tf); d = B.Ind(bars); d.T = [b[0] for b in bars]; a = bt2.atr(bars)
        ct = [b[0] + tf * 60 for b in bars]
        feeds[tf] = (bars, d, a, ct, B.htf_trend(B.agg(m1, 15), ct), B.htf_trend(B.agg(m1, 60), ct))
    return feeds[tf]

sigcache = {}
def raw(tf, name):
    if (tf, name) not in sigcache:
        bars, d, a, ct, m15, h1 = feed(tf); out = []
        for i in range(110, len(bars) - 1):
            t = ct[i]
            if t < t0 or t not in idx: continue
            s = FN[name](d, i)
            if not s or a[i] <= 0: continue
            out.append((t, idx[t], s, a[i], m15[i] == s and h1[i] == s, 7 <= U(t).hour < 17))
        sigcache[(tf, name)] = out
    return sigcache[(tf, name)]

def trades(setup):
    tf, name, trend, sess, ks, R = setup; out = []
    for t, k, s, av, tok, sok in raw(tf, name):
        if (trend and not tok) or (sess and not sok): continue
        r, usd, j = exit_r(k, s, av, ks, R)
        out.append((t, int(T1[j]), r, usd))
    return out

def alone(setup):
    busy = 0; per = [[0, 0.0] for _ in range(3)]; mon = {}
    for t, te, r, usd in trades(setup):
        if t < busy: continue
        busy = te + 60; p = per[period(t)]; p[0] += 1; p[1] += r
        mk = U(t).strftime("%m"); mon[mk] = mon.get(mk, 0.0) + r
    return per, mon

def together(setups, label):
    allt = sorted((t, te, r, usd, i) for i, st in enumerate(setups) for (t, te, r, usd) in trades(st))
    busy = 0; eq = pk = dd = 0.0; n = w = 0; mon = {}; per = [0.0, 0.0, 0.0]; usd_tot = 0.0
    for t, te, r, usd, i in allt:
        if t < busy: continue
        busy = te + 60; eq += r; n += 1; w += r > 0; pk = max(pk, eq); dd = max(dd, pk - eq); usd_tot += usd
        mk = U(t).strftime("%Y-%m"); mon[mk] = mon.get(mk, 0.0) + r; per[period(t)] += r
    print("%-34s %4d trades (%.1f/day) | won %2d%% | total %+6.1fR = %+5.0f%% at 1%% risk | worst dip %4.1fR | P1 %+5.1fR P2 %+5.1fR P3 %+5.1fR | %+.0f $ per 0.01 BTC" % (
        label, n, n / days, round(100 * w / max(1, n)), eq, eq, dd, per[0], per[1], per[2], usd_tot))
    print("      by month (R): " + "  ".join("%s %+.1f" % kv for kv in sorted(mon.items())))
    sys.stdout.flush()

def lab(st): return "m%-2d %-10s trend=%-3s hours=%-3s stop %.1fATR tgt %.1fx" % (st[0], st[1], "on" if st[2] else "off", "LN" if st[3] else "all", st[4], st[5])
def fmt(per): return " | ".join("P%d %3d tr %+5.1fR" % (q + 1, per[q][0], per[q][1]) for q in range(3))

print("BTC %d candles %s -> %s" % (n1, U(m1[0][0]).date(), U(m1[-1][0]).date()))
BOT = [(15, "stoch", 1, 0, 2.0, 2.0), (15, "cross", 0, 0, 2.0, 1.0), (15, "msnr_rbs", 1, 1, 1.0, 1.5),
       (15, "smc_ob", 1, 1, 2.0, 1.0), (15, "pullback", 0, 0, 2.0, 2.0)]
print("\nBot set, each alone (R):")
for st in BOT: print("  %s  %s" % (lab(st), fmt(alone(st)[0])))

print("\nBest full-6-month setup per family without a walk-forward pick (in-sample, >= 30 trades):")
best = {}
for fam, names in (("MMC", ["mmc_asia"]), ("VSA", ["vsa_ndns", "vsa_sv", "vsa_utsp", "vsa_test"]),
                   ("SMC+VSA", ["ob+vsa", "ob+lowvol", "ob+highvol", "choch+vsa", "all+vsa", "mmc+vsa"])):
    cands = []
    for tf in (5, 15):
        for name in names:
            for trend in (0, 1):
                for sess in (0, 1):
                    for ks in (1.0, 1.5, 2.0):
                        for R in (1.0, 1.5, 2.0):
                            st = (tf, name, trend, sess, ks, R); per, mon = alone(st)
                            if sum(p[0] for p in per) >= 30: cands.append((sum(p[1] for p in per), st, per))
    cands.sort(key=lambda x: -x[0])
    for tot, st, per in cands[:2]:
        print("  %-8s %s  total %+5.1fR  %s" % (fam, lab(st), tot, fmt(per)))
    best[fam] = cands[0][1] if cands else None
    print("  %-8s %d of %d setups made money over 6 months" % (fam, sum(1 for c in cands if c[0] > 0), len(cands)))

print("\nTOGETHER, one basket at a time (R = %% of balance at 1%% risk per signal):")
together(BOT, "bot set (5 setups)")
ALL = BOT + [best[f] for f in ("MMC", "VSA", "SMC+VSA") if best[f]]
together(ALL, "every family on (8 setups)")
for st in BOT:
    together([x for x in BOT if x != st], "bot set without " + st[1])
