#!/usr/bin/env python3
"""(bt54) 13 crypto strategies with 1:3 stop/target on real BTCUSDT (Binance 1m path), long and short (futures).
One position at a time per strategy. Costs 0.08% of price per trade (futures fees); also shown before fees
(TradingView Paper Trading charges nothing by default). Luck check: same entries and stops, coin-flip direction."""
import json, gzip, sys, random, ctypes, subprocess
from datetime import datetime, timezone
import numpy as np
import backtest as B

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("btc186.json.gz", "rt"))]
m1.sort(); n1 = len(m1)
T = [b[0] for b in m1]
O = np.array([b[1] for b in m1]); H = np.array([b[2] for b in m1]); L = np.array([b[3] for b in m1]); C = np.array([b[4] for b in m1])
print("BTCUSDT %s -> %s  open %.0f close %.0f" % (U(T[0]).date(), U(T[-1]).date(), O[0], C[-1])); sys.stdout.flush()

open("walk1.c", "w").write(r"""
int walk1(int n, const double*O, const double*H, const double*L, const double*C, int k, int s, double dsl, double dtp, double*pnl){
  double e=O[k], sl=e-s*dsl, tp=e+s*dtp;
  for(int j=k;j<n;j++){
    double pth[4]; pth[0]=O[j]; if(C[j]>=O[j]){pth[1]=L[j];pth[2]=H[j];} else {pth[1]=H[j];pth[2]=L[j];} pth[3]=C[j];
    for(int q=0;q<3;q++){
      double p=pth[q], b=pth[q+1];
      if(s>0){
        if(q==0 && p<=sl){*pnl=p-e;return j;} if(q==0 && p>=tp){*pnl=p-e;return j;}
        if(b<p && b<=sl){*pnl=sl-e;return j;} if(b>p && b>=tp){*pnl=tp-e;return j;}
      } else {
        if(q==0 && p>=sl){*pnl=e-p;return j;} if(q==0 && p<=tp){*pnl=e-p;return j;}
        if(b>p && b>=sl){*pnl=e-sl;return j;} if(b<p && b<=tp){*pnl=e-tp;return j;}
      }
    }
  }
  *pnl=(C[n-1]-e)*s; return n;
}
""")
subprocess.check_call(["gcc", "-O2", "-shared", "-fPIC", "walk1.c", "-o", "walk1.so"])
lib = ctypes.CDLL("./walk1.so"); lib.walk1.restype = ctypes.c_int
dp = lambda a: a.ctypes.data_as(ctypes.POINTER(ctypes.c_double))
pO, pH, pL, pC = dp(O), dp(H), dp(L), dp(C)
def walk(k, s, dsl, dtp):
    p = ctypes.c_double(0); j = lib.walk1(n1, pO, pH, pL, pC, k, s, ctypes.c_double(dsl), ctypes.c_double(dtp), ctypes.byref(p)); return p.value, j

import bisect
import bt2
FEE = 0.0008
t0, t1 = T[0], T[-1]; edges = [t0 + (t1 - t0) * q // 3 for q in range(4)]
third = lambda t: 0 if t < edges[1] else (1 if t < edges[2] else 2)

def ema(x, n):
    k = 2 / (n + 1); o = np.empty(len(x)); e = x[0]
    for i, v in enumerate(x): e = v * k + e * (1 - k) if i else v; o[i] = e
    return o
def rsi(c, n=14):
    out = np.full(len(c), 50.0); d = np.diff(c, prepend=c[0]); up = np.maximum(d, 0); dn = np.maximum(-d, 0)
    if len(c) <= n: return out
    ap = up[1:n + 1].mean(); an = dn[1:n + 1].mean()
    for i in range(n, len(c)):
        if i > n: ap = (ap * (n - 1) + up[i]) / n; an = (an * (n - 1) + dn[i]) / n
        out[i] = 100.0 if an == 0 else 100 - 100 / (1 + ap / an)
    return out
def rolling(x, n, f):
    out = np.full(len(x), np.nan)
    for i in range(n - 1, len(x)): out[i] = f(x[i - n + 1:i + 1])
    return out

STRATS = ["PULLBACK", "BREAKOUT", "ENGULF", "RSI_PB", "MACD", "SQUEEZE", "INSIDE", "PIN", "SUPERTREND", "SWEEP", "FVG", "VWAP", "SCORE"]

def signals(bars, tf):
    nb = len(bars)
    o = np.array([b[1] for b in bars]); h = np.array([b[2] for b in bars]); l = np.array([b[3] for b in bars])
    c = np.array([b[4] for b in bars]); v = np.array([float(b[5]) for b in bars]); ts = [b[0] for b in bars]
    atr = np.array(bt2.atr(bars)); e20, e50, e200 = ema(c, 20), ema(c, 50), ema(c, 200); r = rsi(c)
    up = np.zeros(nb, bool); dn = np.zeros(nb, bool)
    up[10:] = (c[10:] > e50[10:]) & (e50[10:] > e50[:-10]); dn[10:] = (c[10:] < e50[10:]) & (e50[10:] < e50[:-10])
    macd = ema(c, 12) - ema(c, 26); msig = ema(macd, 9)
    mid = rolling(c, 20, np.mean); sd20 = rolling(c, 20, np.std); ub, lb = mid + 2 * sd20, mid - 2 * sd20; bbw = (ub - lb) / mid
    hh20 = rolling(h, 20, np.max); ll20 = rolling(l, 20, np.min)
    body = np.abs(c - o); rng = h - l
    # supertrend (10, 3)
    st_dir = np.zeros(nb, int); st_line = np.zeros(nb); fu = fl = 0.0
    for i in range(nb):
        a = atr[i] or rng[i]; m = (h[i] + l[i]) / 2; bu, bl = m + 3 * a, m - 3 * a
        if i == 0: fu, fl, st_dir[i] = bu, bl, 1; continue
        fu = bu if (bu < fu or c[i - 1] > fu) else fu; fl = bl if (bl > fl or c[i - 1] < fl) else fl
        d = st_dir[i - 1]
        if d == 1 and c[i] < fl: d = -1
        elif d == -1 and c[i] > fu: d = 1
        st_dir[i] = d; st_line[i] = fl if d == 1 else fu
    # daily VWAP
    vw = np.zeros(nb); pv = vv = 0.0; day = None
    for i in range(nb):
        dd = ts[i] // 86400
        if dd != day: day, pv, vv = dd, 0.0, 0.0
        tp = (h[i] + l[i] + c[i]) / 3; pv += tp * v[i]; vv += v[i]; vw[i] = pv / vv if vv > 0 else c[i]
    # QX score + 5x trend
    sc = np.zeros(nb, int); e9, e21 = ema(c, 9), ema(c, 21)
    for i in range(6, nb):
        s_ = (1 if e9[i] > e21[i] else -1) + (1 if r[i] > 55 else (-1 if r[i] < 45 else 0))
        g3 = sum(1 if c[j] > o[j] else (-1 if c[j] < o[j] else 0) for j in (i - 2, i - 1, i))
        s_ += 1 if g3 >= 2 else (-1 if g3 <= -2 else 0); s_ += 1 if c[i] > c[i - 5] else (-1 if c[i] < c[i - 5] else 0); sc[i] = s_
    S = {k: (np.zeros(nb, int), np.zeros(nb)) for k in STRATS}
    def put(name, i, s, stop):
        a = atr[i]
        if a <= 0: return
        S[name][0][i] = s; S[name][1][i] = min(3 * a, max(0.5 * a, stop))
    fvg_up = fvg_dn = None
    for i in range(210, nb):
        a = atr[i]
        if up[i] and l[i] <= e20[i] and c[i] > e20[i] and c[i] > o[i]: put("PULLBACK", i, 1, c[i] - l[i - 2:i + 1].min() + 0.1 * a)
        if dn[i] and h[i] >= e20[i] and c[i] < e20[i] and c[i] < o[i]: put("PULLBACK", i, -1, h[i - 2:i + 1].max() - c[i] + 0.1 * a)
        if c[i] > hh20[i - 1] and c[i] > e50[i]: put("BREAKOUT", i, 1, 1.5 * a)
        if c[i] < ll20[i - 1] and c[i] < e50[i]: put("BREAKOUT", i, -1, 1.5 * a)
        if up[i] and c[i] > o[i] and c[i - 1] < o[i - 1] and c[i] >= o[i - 1] and o[i] <= c[i - 1] and body[i] > body[i - 1]: put("ENGULF", i, 1, c[i] - l[i] + 0.1 * a)
        if dn[i] and c[i] < o[i] and c[i - 1] > o[i - 1] and c[i] <= o[i - 1] and o[i] >= c[i - 1] and body[i] > body[i - 1]: put("ENGULF", i, -1, h[i] - c[i] + 0.1 * a)
        if up[i] and r[i - 1] < 40 <= r[i]: put("RSI_PB", i, 1, 1.2 * a)
        if dn[i] and r[i - 1] > 60 >= r[i]: put("RSI_PB", i, -1, 1.2 * a)
        if macd[i - 1] < msig[i - 1] and macd[i] > msig[i] and macd[i] < 0 and c[i] > e200[i]: put("MACD", i, 1, 1.5 * a)
        if macd[i - 1] > msig[i - 1] and macd[i] < msig[i] and macd[i] > 0 and c[i] < e200[i]: put("MACD", i, -1, 1.5 * a)
        if not np.isnan(bbw[i - 1]) and bbw[i - 1] <= np.nanmin(bbw[i - 50:i]) * 1.05:
            if c[i] > ub[i]: put("SQUEEZE", i, 1, c[i] - mid[i])
            elif c[i] < lb[i]: put("SQUEEZE", i, -1, mid[i] - c[i])
        if h[i - 1] < h[i - 2] and l[i - 1] > l[i - 2]:
            if up[i] and c[i] > h[i - 1]: put("INSIDE", i, 1, c[i] - l[i - 1] + 0.1 * a)
            if dn[i] and c[i] < l[i - 1]: put("INSIDE", i, -1, h[i - 1] - c[i] + 0.1 * a)
        lw, uw = min(o[i], c[i]) - l[i], h[i] - max(o[i], c[i])
        if rng[i] > 0 and up[i] and lw >= 2 * body[i] and lw >= 0.6 * rng[i] and l[i] <= e50[i] * 1.001: put("PIN", i, 1, c[i] - l[i] + 0.1 * a)
        if rng[i] > 0 and dn[i] and uw >= 2 * body[i] and uw >= 0.6 * rng[i] and h[i] >= e50[i] * 0.999: put("PIN", i, -1, h[i] - c[i] + 0.1 * a)
        if st_dir[i] != st_dir[i - 1]: put("SUPERTREND", i, int(st_dir[i]), abs(c[i] - st_line[i]))
        if l[i] < ll20[i - 1] and c[i] > ll20[i - 1] and c[i] > o[i]: put("SWEEP", i, 1, c[i] - l[i] + 0.1 * a)
        if h[i] > hh20[i - 1] and c[i] < hh20[i - 1] and c[i] < o[i]: put("SWEEP", i, -1, h[i] - c[i] + 0.1 * a)
        if l[i - 1] > h[i - 3]: fvg_up = (i - 1, h[i - 3], l[i - 1])
        if h[i - 1] < l[i - 3]: fvg_dn = (i - 1, h[i - 1], l[i - 3])
        if fvg_up and i - fvg_up[0] <= 30 and i - fvg_up[0] >= 2 and up[i] and l[i] <= fvg_up[2] and c[i] > fvg_up[1] and c[i] > o[i]:
            put("FVG", i, 1, c[i] - fvg_up[1] + 0.2 * a); fvg_up = None
        if fvg_dn and i - fvg_dn[0] <= 30 and i - fvg_dn[0] >= 2 and dn[i] and h[i] >= fvg_dn[1] and c[i] < fvg_dn[2] and c[i] < o[i]:
            put("FVG", i, -1, fvg_dn[2] - c[i] + 0.2 * a); fvg_dn = None
        if e50[i] > e50[i - 10] and c[i - 1] < vw[i - 1] and c[i] > vw[i]: put("VWAP", i, 1, 1.2 * a)
        if e50[i] < e50[i - 10] and c[i - 1] > vw[i - 1] and c[i] < vw[i]: put("VWAP", i, -1, 1.2 * a)
    # SCORE needs the 5x longer trend
    hb = B.agg(m1, tf * 5); hc = np.array([b[4] for b in hb]); he9, he21 = ema(hc, 9), ema(hc, 21); hst = [b[0] for b in hb]
    for i in range(210, nb):
        if abs(sc[i]) < 3: continue
        j = bisect.bisect_right(hst, ts[i] + tf * 60 - tf * 5 * 60) - 1
        if j < 21: continue
        ht = 1 if he9[j] > he21[j] else -1
        if ht == (1 if sc[i] > 0 else -1): put("SCORE", i, ht, atr[i])
    return S, ts

def run(sig, sd, ts, tf, flip=None, rng_=None):
    """one position at a time; entry at the next bar's first minute; TP = 3 x stop"""
    out = []; busy = -1
    for i in np.nonzero(sig)[0]:
        k = bisect.bisect_left(T, ts[i] + tf * 60)
        if k >= n1 - 1 or k <= busy: continue
        s = int(sig[i]) if flip is None else rng_.choice((1, -1))
        p, j = walk(k, s, sd[i], 3 * sd[i])
        e = O[k]; rg = p / sd[i]; rn = (p - FEE * e) / sd[i]
        out.append((T[k], rg, rn)); busy = j
    return out

def stats(tr):
    n = len(tr)
    if not n: return None
    g = sum(x[1] for x in tr); r = sum(x[2] for x in tr); w = sum(1 for x in tr if x[1] > 0)
    th = [[0, 0.0], [0, 0.0], [0, 0.0]]; mo = {}; eq = pk = dd = 0.0; streak = mx = 0
    for t, rg, rn in tr:
        q = third(t); th[q][0] += 1; th[q][1] += rn; m = U(t).strftime("%m"); mo[m] = mo.get(m, 0) + rn
        eq += rn; pk = max(pk, eq); dd = max(dd, pk - eq)
        streak = streak + 1 if rn < 0 else 0; mx = max(mx, streak)
    return dict(n=n, gross=g, net=r, win=100.0 * w / n, th=th, mpos=sum(1 for x in mo.values() if x > 0), mn=len(mo), dd=dd, streak=mx)

rng_ = random.Random(54); summary = []
for tf in (5, 15, 60):
    bars = B.agg(m1, tf); S, ts = signals(bars, tf)
    print("\n==== BTC %dm: %d bars ====" % (tf, len(bars))); sys.stdout.flush()
    allsig = np.zeros(len(bars), int); allsd = np.zeros(len(bars))
    for name in STRATS:
        sig, sd = S[name]
        for i in np.nonzero(sig)[0]:
            if allsig[i] == 0: allsig[i] = sig[i]; allsd[i] = sd[i]
        tr = run(sig, sd, ts, tf); st = stats(tr)
        if not st: print("  %-11s no trades" % name); continue
        coins = sorted(sum(x[2] for x in run(sig, sd, ts, tf, flip=True, rng_=rng_)) for _ in range(10))
        beat = sum(1 for x in coins if st["net"] > x)
        th = st["th"]
        surv = st["n"] >= 60 and all(x[0] >= 10 and x[1] > 0 for x in th) and st["mpos"] >= 4 and beat >= 9
        summary.append((tf, name, st, beat, surv))
        print("  %-11s %4d trades win %4.1f%% (need 25%%+) | before fees %+6.1fR | after fees %+6.1fR | thirds %+5.1f %+5.1f %+5.1f | months+ %d/%d | worst dip %4.1fR, max losses in a row %2d | coin flips avg %+6.1fR, beaten %2d/10 %s" % (
            name, st["n"], st["win"], st["gross"], st["net"], th[0][1], th[1][1], th[2][1], st["mpos"], st["mn"], st["dd"], st["streak"],
            sum(coins) / 10, beat, "<== SURVIVOR" if surv else ""))
        sys.stdout.flush()
    st = stats(run(allsig, allsd, ts, tf))
    if st: print("  %-11s %4d trades win %4.1f%% | before fees %+6.1fR | after fees %+6.1fR | thirds %+5.1f %+5.1f %+5.1f | months+ %d/%d | worst dip %.1fR" % (
        "ALL 13 ON", st["n"], st["win"], st["gross"], st["net"], st["th"][0][1], st["th"][1][1], st["th"][2][1], st["mpos"], st["mn"], st["dd"]))

print("\n==== SURVIVORS (after fees: all 3 periods positive with 10+ trades, 4+ green months, 60+ trades, beat 9/10 coin flips) ====")
for tf, name, st, beat, surv in summary:
    if surv: print("  BTC %dm %-11s %d trades, %+.1fR after fees, win %.1f%%" % (tf, name, st["n"], st["net"], st["win"]))
print("  %d of %d passed" % (sum(1 for x in summary if x[4]), len(summary)))
