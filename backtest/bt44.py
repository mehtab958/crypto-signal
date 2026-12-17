#!/usr/bin/env python3
"""(bt44) GoldPro + HOLD-TO-BLUE recovery: when a trade reaches its stop (-1R) it is NOT closed; optionally one
recovery trade of the same size is added there; everything closes as soon as the total is >= 0 (blue), or at an
emergency stop of E x R total, or after 24 h. Compared with the normal trailing stop.
(bt43:) GoldPro parts on 6 months of real gold (1m path).
Entries: the 5 Candle5 v6 setups (m15 pullback / engulf / fvg / smc_choch, m5 cross), one trade group at a time.
Exit styles (all start with the setup's ATR stop):
  fixed      : the setup's tested target
  trail k    : no near target (cap 6R); at +1R stop -> break-even; then the stop trails k x ATR behind the best price
  trail+half : as trail 1.5, but half the position is closed at +1R
  trail+adds : as trail 1.5, plus one extra trade at +1R and another at +2R (same size), all share the trailing stop
Self-learning: a setup is paused while its last 20 trades (real or paper) add up below 0R; it keeps paper-trading
and comes back when its last 20 are positive again.
Growth: compounding from $100 with 1% / 2% risk per trade group (needs a cent account to size that small).
Cost $0.30 per oz per trade. Luck check: same entries with coin-flip direction."""
import json, gzip, sys, random
from datetime import datetime, timezone
import backtest as B, bt2
import smc as SM

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
m1.sort(); n1 = len(m1)
T = [b[0] for b in m1]; O = [b[1] for b in m1]; H = [b[2] for b in m1]; L = [b[3] for b in m1]; C = [b[4] for b in m1]
idx = {t: k for k, t in enumerate(T)}
t0, t1 = T[0], T[-1]; edges = [t0 + (t1 - t0) * q // 3 for q in range(4)]
period = lambda t: 0 if t < edges[1] else (1 if t < edges[2] else 2)
print("gold %s -> %s" % (U(t0).date(), U(t1).date())); sys.stdout.flush()
fns = dict(B.STRATS); fns.update(dict(SM.SMC)); fns.update(dict(SM.SMC_VSA))
V6 = [(15, 'pullback', 0, 1, 2.0, 2.0), (15, 'engulf', 0, 1, 2.0, 1.0), (15, 'fvg', 1, 0, 2.0, 1.0), (5, 'cross', 0, 0, 2.0, 2.0), (15, 'smc_choch', 1, 0, 2.0, 2.0)]
cache = {}
def signals(tf, name, trend, sess):
    if tf not in cache:
        bars = B.agg(m1, tf); ct = [b[0] + tf * 60 for b in bars]
        d = B.Ind(bars); d.T = [b[0] for b in bars]
        cache[tf] = (bars, d, bt2.atr(bars), ct, B.htf_trend(B.agg(m1, 15), ct), B.htf_trend(B.agg(m1, 60), ct))
    bars, d, a, ct, m15, h1 = cache[tf]; out = []
    for i in range(110, len(bars) - 1):
        t = ct[i]
        if t not in idx: continue
        s = fns[name](d, i)
        if not s or a[i] <= 0: continue
        if trend and not (m15[i] == s and h1[i] == s): continue
        if sess and not (7 <= U(t).hour < 17): continue
        out.append((t, idx[t], s, a[i]))
    return out

COST = 0.30
def trade(k, s, atr, stopk, tgtk, mode, tk=1.5):
    r, j = _trade(k, s, atr, stopk, tgtk, mode, tk)
    return r, j, stopk * atr

def _trade(k, s, atr, stopk, tgtk, mode, tk=1.5):
    """returns (R, exit index). Sizes in 'units' of the first trade; R = pnl / first trade's risk."""
    e = O[k]; sd = stopk * atr; sl = e - s * sd
    fixed = mode == "fixed"
    tp = e + s * (tgtk * sd if fixed else 6 * sd)
    legs = [[e, 1.0]]                       # [entry, size]
    best = e; be = False; half_done = False; add_lv = [1, 2] if mode == "adds" else []
    realized = 0.0
    end = min(n1, k + 1440)
    if mode.startswith("blue"):
        return _blue(k, s, atr, stopk, mode, tk, e, sd, end)
    for j in range(k, end):
        path = (O[j], L[j], H[j], C[j]) if C[j] >= O[j] else (O[j], H[j], L[j], C[j])
        for q, (a, b) in enumerate(zip(path, path[1:])):
            if q == 0 and ((s > 0 and a <= sl) or (s < 0 and a >= sl)):
                return (realized + sum(z * ((a - x) * s - COST) for x, z in legs)) / sd, j
            adverse = (b < a) if s > 0 else (b > a)
            if adverse:
                if (s > 0 and b <= sl) or (s < 0 and b >= sl):
                    return (realized + sum(z * ((sl - x) * s - COST) for x, z in legs)) / sd, j
                continue
            # favourable move to b
            if (s > 0 and b >= tp) or (s < 0 and b <= tp):
                return (realized + sum(z * ((tp - x) * s - COST) for x, z in legs)) / sd, j
            if fixed: continue
            best = max(best, b) if s > 0 else min(best, b)
            gain = (best - e) * s
            if gain >= sd and not be:
                be = True; sl = e + s * 0.05 * sd if s > 0 else e - 0.05 * sd
                if s < 0: sl = e - 0.05 * sd
                else: sl = e + 0.05 * sd
            if mode == "half" and gain >= sd and not half_done:
                half_done = True; x, z = legs[0]; realized += 0.5 * ((e + s * sd - x) * s - COST); legs[0][1] = 0.5
            while add_lv and gain >= add_lv[0] * sd:
                lv = add_lv.pop(0); legs.append([e + s * lv * sd, 1.0])
            if be:
                ts = best - s * tk * atr
                sl = max(sl, ts) if s > 0 else min(sl, ts)
    return (realized + sum(z * ((C[end - 1] - x) * s - COST) for x, z in legs)) / sd, end - 1

def _blue(k, s, atr, stopk, mode, tk, e, sd, end):
    E = float(mode.split(":")[1]); avg = mode.split(":")[2] == "avg"
    legs = [[e, 1.0]]; sl = e - s * sd; best = e; be = False; rec = False
    def tot(p): return sum(z * ((p - x) * s - COST) for x, z in legs)
    for j in range(k, end):
        path = (O[j], L[j], H[j], C[j]) if C[j] >= O[j] else (O[j], H[j], L[j], C[j])
        for q, (a, b) in enumerate(zip(path, path[1:])):
            if not rec:
                if (s > 0 and b <= sl and b < a) or (s < 0 and b >= sl and b > a) or (q == 0 and ((s > 0 and a <= sl) or (s < 0 and a >= sl))):
                    if be:                                  # trailing stop after break-even: a normal exit
                        px = a if q == 0 and ((s > 0 and a <= sl) or (s < 0 and a >= sl)) else sl
                        return tot(px) / sd, j
                    rec = True                              # stop reached in a loss: switch to recovery
                    if avg: legs.append([sl, 1.0])
                    continue
                if (b > a and s > 0) or (b < a and s < 0):
                    best = max(best, b) if s > 0 else min(best, b)
                    if (best - e) * s >= sd and not be: be = True; sl = e + s * 0.05 * sd
                    if be:
                        ts = best - s * tk * atr; sl = max(sl, ts) if s > 0 else min(sl, ts)
                continue
            Z = sum(z for _, z in legs); X = sum(z * x for x, z in legs)
            p0 = (X + s * Z * COST) / Z                      # total = 0 (blue)
            pe = X / Z + s * (Z * COST - E * sd) / Z          # total = -E R
            if (s > 0 and b >= p0 and b > a) or (s < 0 and b <= p0 and b < a): return 0.0, j
            if (s > 0 and b <= pe and b < a) or (s < 0 and b >= pe and b > a): return -E, j
    return tot(C[end - 1]) / sd, end - 1

MODES = [("trail 1.5", "trail", 1.5), ("blue E3 avg", "blue:3:avg", 1.5), ("blue E6 avg", "blue:6:avg", 1.5), ("blue E3 hold", "blue:3:hold", 1.5), ("blue E10 avg", "blue:10:avg", 1.5)]
allsig = []
for si, st in enumerate(V6):
    for t, k, s, a in signals(*st[:4]): allsig.append((t, k, s, a, si))
allsig.sort()
print("%d signals from 5 setups" % len(allsig)); sys.stdout.flush()

def portfolio(outs, learn):
    hist = {si: [] for si in range(5)}; busy = -1; seq = []
    for (t, k, s, a, si), (r, j, sd) in zip(allsig, outs):
        paused = learn and len(hist[si]) >= 20 and sum(hist[si][-20:]) < 0
        hist[si].append(r)                       # every signal feeds the learning (paper or real)
        if paused or k <= busy: continue
        busy = j; seq.append((t, r, sd))
    return seq

def grow(seq, risk):
    bal = 100.0; pk = 100.0; dd = 0.0
    for t, r, sd in seq:
        bal *= max(0.0, 1 + risk * r); pk = max(pk, bal); dd = max(dd, (pk - bal) / pk)
    return bal, dd

def stepup(seq, start, per_bal):
    """standard account, user's rule: 0.01 lot, +0.01 for every per_bal of balance."""
    bal = start; pk = start; dd = 0.0; ddusd = 0.0; maxoz = 1
    for t, r, sd in seq:
        oz = max(1, int(bal // per_bal)); maxoz = max(maxoz, oz)
        bal += oz * r * sd; pk = max(pk, bal); dd = max(dd, (pk - bal) / pk); ddusd = max(ddusd, pk - bal)
        if bal <= 0: return 0.0, 1.0, ddusd, maxoz
    return bal, dd, ddusd, maxoz

def standard(seq, start, risk, maxrisk):
    """standard account: 0.01 lot = 1 oz, lots in 0.01 steps; skip a trade if even 0.01 lot risks more than maxrisk."""
    bal = start; pk = start; dd = 0.0; skipped = 0
    for t, r, sd in seq:
        oz = int(bal * risk / sd)
        if oz < 1:
            if sd > bal * maxrisk: skipped += 1; continue
            oz = 1
        bal += oz * r * sd; pk = max(pk, bal); dd = max(dd, (pk - bal) / pk)
        if bal <= 0: return 0.0, 1.0, skipped
    return bal, dd, skipped

rng = random.Random(4); coins = [rng.choice((1, -1)) for _ in allsig]
for label, mode, tk in MODES:
    outs = [trade(k, s, a, V6[si][4], V6[si][5], mode, tk) for t, k, s, a, si in allsig]
    couts = [trade(k, c, a, V6[si][4], V6[si][5], mode, tk) for (t, k, s, a, si), c in zip(allsig, coins)]
    for learn in (0,):
        seq = portfolio(outs, learn); cseq = portfolio(couts, learn)
        per = [0.0, 0.0, 0.0]
        for t, r, sd in seq: per[period(t)] += r
        n = len(seq); w = sum(1 for _, r, _ in seq if r > 0); R = sum(r for _, r, _ in seq)
        b1, d1 = grow(seq, 0.01); b2, d2 = grow(seq, 0.02)
        print("%-11s learn %-3s: %4d trades won %2d%% total %+6.1fR | P1 %+5.1f P2 %+5.1f P3 %+5.1f | $100 -> 1%%: $%6.0f (dip %2.0f%%)  2%%: $%6.0f (dip %2.0f%%) | coin %+6.1fR" % (
            label, "on" if learn else "off", n, round(100 * w / max(1, n)), R, per[0], per[1], per[2], b1, 100 * d1, b2, 100 * d2, sum(r for _, r, _ in cseq)))
        if True:
            sds = sorted(x[2] for x in seq)
            line = "      STANDARD account (0.01 lot = 1 oz), 2%% risk, skip if 0.01 lot risks > 5%%: stop per oz median $%.1f |" % sds[len(sds) // 2]
            for st in (200, 500, 1000):
                b, d, sk = standard(seq, st, 0.02, 0.05)
                line += "  $%d -> $%.0f (dip %d%%, %d skipped)" % (st, b, round(100 * d), sk)
            print(line)
            line = "      STANDARD, 0.01 lot and +0.01 per $ of balance:"
            for st in (100, 200, 500):
                for per in (500, 1000):
                    b, d, du, mo = stepup(seq, st, per)
                    line += "  $%d (+0.01/$%d) -> %s (worst dip $%.0f = %d%%, max lot %.2f)" % (st, per, "BLOWN" if b <= 0 else "$%.0f" % b, du, round(100 * d), mo / 100)
            print(line)
        sys.stdout.flush()
