#!/usr/bin/env python3
"""(bt57) Crypto futures with leverage: 16 USDT pairs, 13 strategies, 15m and 1h, real Binance 5m price path,
1 Jun - 19 Dec 2026, long and short. Exits:
  1:3      take profit 3x the strategy's stop (as in bt54)
  L20/200  20x leverage, take profit at +200% ROE (10% move), stop = strategy stop but never past 80% of the way to liquidation
  L50/250  50x, +250% ROE (5% move)
  L100/300 100x, +300% ROE (3% move)
Fees 0.1% of the position per trade (0.05% in + 0.05% out) = 2% / 5% / 10% of the margin at 20x / 50x / 100x.
Then a SCANNER like the bot: one trade at a time over all 16 pairs, picks the pair+strategy with the best record so far
(only trades that closed before that moment: no peeking), vs picking at random, vs coin-flip direction."""
import json, gzip, os, sys, random, ctypes, subprocess, bisect, time
from datetime import datetime, timezone
import numpy as np
import backtest as B
import bt2

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
PAIRS = ["BTCUSDT", "ETHUSDT", "SOLUSDT", "XRPUSDT", "BNBUSDT", "DOGEUSDT", "ADAUSDT", "AVAXUSDT", "LINKUSDT", "LTCUSDT",
         "DOTUSDT", "TRXUSDT", "SUIUSDT", "BCHUSDT", "NEARUSDT", "AAVEUSDT"]
T0 = int(datetime(2026, 6, 1, tzinfo=timezone.utc).timestamp()); T1 = int(datetime(2026, 12, 19, tzinfo=timezone.utc).timestamp())
FN = "multi57.json.gz"
if os.path.exists(FN):
    data = json.load(gzip.open(FN, "rt"))
else:
    data = {}
    for s in PAIRS:
        rows, t = [], T0 * 1000
        while t < T1 * 1000:
            r = B.get("https://data-api.binance.vision/api/v3/klines?symbol=%s&interval=5m&limit=1000&startTime=%d" % (s, t))
            if not r: break
            rows += [[int(k[0]) // 1000, float(k[1]), float(k[2]), float(k[3]), float(k[4]), float(k[5])] for k in r if int(k[0]) // 1000 < T1]
            t = int(r[-1][0]) + 300000
            if len(r) < 1000: break
        data[s] = rows
        print("%-9s %6d bars  %s -> %s  price %.4g -> %.4g (%+.0f%%)" % (s, len(rows), U(rows[0][0]).date(), U(rows[-1][0]).date(), rows[0][1], rows[-1][4], 100 * (rows[-1][4] / rows[0][1] - 1))); sys.stdout.flush()
    json.dump(data, gzip.open(FN, "wt"))
PAIRS = [p for p in PAIRS if len(data.get(p, [])) > 20000]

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
FEE = 0.001; MMR = 0.004
MODES = [("1:3", None, None), ("L20/200", 20, 200), ("L50/250", 50, 250), ("L100/300", 100, 300)]

class Pair:
    def __init__(self, sym):
        self.sym = sym; self.b = [tuple(x) for x in data[sym]]
        self.T = [x[0] for x in self.b]
        self.O = np.array([x[1] for x in self.b]); self.H = np.array([x[2] for x in self.b]); self.L = np.array([x[3] for x in self.b]); self.C = np.array([x[4] for x in self.b])
        self.p = (dp(self.O), dp(self.H), dp(self.L), dp(self.C)); self.n = len(self.b)
    def walk(self, k, s, dsl, dtp):
        r = ctypes.c_double(0); j = lib.walk1(self.n, *self.p, k, s, ctypes.c_double(dsl), ctypes.c_double(dtp), ctypes.byref(r)); return r.value, j
    def trade(self, k, s, sd, mode):
        """returns (result, exit_index); result is R for 1:3 and ROE% of margin for leverage modes"""
        e = self.O[k]; name, lev, roe = mode
        if lev is None:
            p, j = self.walk(k, s, sd, 3 * sd); return (p - FEE * e) / sd, j
        cap = 0.8 * e * (1.0 / lev - MMR); dsl = min(sd, cap); dtp = e * roe / 100.0 / lev
        p, j = self.walk(k, s, dsl, dtp); return 100.0 * lev * (p / e - FEE), j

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

def signals(bars, tf, base):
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
    hb = B.agg(base, tf * 5); hc = np.array([b[4] for b in hb]); he9, he21 = ema(hc, 9), ema(hc, 21); hst = [b[0] for b in hb]
    for i in range(210, nb):
        if abs(sc[i]) < 3: continue
        j = bisect.bisect_right(hst, ts[i] + tf * 60 - tf * 5 * 60) - 1
        if j < 21: continue
        ht = 1 if he9[j] > he21[j] else -1
        if ht == (1 if sc[i] > 0 else -1): put("SCORE", i, ht, atr[i])
    return S, ts

def run(P, sig, sd, ts, tf, mode, flip=None, rng_=None):
    out = []; busy = -1
    for i in np.nonzero(sig)[0]:
        k = bisect.bisect_left(P.T, ts[i] + tf * 60)
        if k >= P.n - 1 or k <= busy: continue
        s = int(sig[i]) if flip is None else rng_.choice((1, -1))
        r, j = P.trade(k, s, sd[i], mode)
        out.append((P.T[k], r, P.T[min(j, P.n - 1)], P.sym, k, s, sd[i])); busy = j
    return out

t_lo, t_hi = T0, T1; edges = [t_lo + (t_hi - t_lo) * q // 3 for q in range(4)]
third = lambda t: 0 if t < edges[1] else (1 if t < edges[2] else 2)
def stats(tr):
    n = len(tr)
    if not n: return None
    tot = sum(x[1] for x in tr); w = [x[1] for x in tr if x[1] > 0]; l = [x[1] for x in tr if x[1] <= 0]
    th = [0.0, 0.0, 0.0]; mo = {}; pr = {}; streak = mx = 0
    for x in sorted(tr):
        th[third(x[0])] += x[1]; m = U(x[0]).strftime("%m"); mo[m] = mo.get(m, 0) + x[1]; pr[x[3]] = pr.get(x[3], 0) + x[1]
        streak = streak + 1 if x[1] <= 0 else 0; mx = max(mx, streak)
    return dict(n=n, tot=tot, win=100.0 * len(w) / n, aw=np.mean(w) if w else 0, al=np.mean(l) if l else 0, th=th,
                mpos=sum(1 for v in mo.values() if v > 0), mn=len(mo), ppos=sum(1 for v in pr.values() if v > 0), pn=len(pr), streak=mx)

print("\nPairs: %d. Prices over the test:" % len(PAIRS))
pairs = {}
for s in PAIRS:
    P = Pair(s); pairs[s] = P
    print("  %-9s %.4g -> %.4g (%+.0f%%)" % (s, P.O[0], P.C[-1], 100 * (P.C[-1] / P.O[0] - 1)))
sys.stdout.flush()

rng_ = random.Random(57); summary = []; standalone = {}
for tf in (15, 60):
    sigs = {}
    for s, P in pairs.items():
        bars = B.agg(P.b, tf); S, ts = signals(bars, tf, P.b); sigs[s] = (S, ts)
    print("\n==== %dm candles, all %d pairs together ====" % (tf, len(pairs))); sys.stdout.flush()
    for name in STRATS:
        line = "  %-10s" % name
        for mode in MODES:
            tr = []
            for s, P in pairs.items():
                S, ts = sigs[s]; tr += run(P, S[name][0], S[name][1], ts, tf, mode)
            standalone[(tf, name, mode[0])] = tr
            st = stats(tr)
            if not st: line += " | %s none" % mode[0]; continue
            coins = []
            for c in range(10):
                ct = []
                for s, P in pairs.items():
                    S, ts = sigs[s]; ct += run(P, S[name][0], S[name][1], ts, tf, mode, flip=True, rng_=rng_)
                coins.append(sum(x[1] for x in ct))
            beat = sum(1 for x in coins if st["tot"] > x)
            surv = st["n"] >= 100 and all(x > 0 for x in st["th"]) and st["mpos"] >= 5 and st["ppos"] >= 0.6 * st["pn"] and beat >= 9
            summary.append((tf, name, mode[0], st, beat, surv))
            u = "R" if mode[1] is None else "%"
            line += " | %s %4dtr win%3.0f%% %s%+7.0f%s thirds %+.0f/%+.0f/%+.0f mo+%d/%d pairs+%2d/%d coin%2d/10%s" % (
                mode[0], st["n"], st["win"], "avgW %+.0f%% avgL %+.0f%% tot " % (st["aw"], st["al"]) if mode[1] else "tot ", st["tot"], u,
                st["th"][0], st["th"][1], st["th"][2], st["mpos"], st["mn"], st["ppos"], st["pn"], beat, " SURVIVOR" if surv else "")
        print(line); sys.stdout.flush()

print("\n==== SURVIVORS (100+ trades, all 3 periods positive, 5+ green months, 60%+ of pairs positive, beat 9/10 coin flips) ====")
for tf, name, m, st, beat, surv in summary:
    if surv: print("  %dm %-10s %-8s %d trades, win %.0f%%, total %+.0f%s" % (tf, name, m, st["n"], st["win"], st["tot"], "R" if m == "1:3" else "% of one margin"))
print("  %d of %d passed" % (sum(1 for x in summary if x[5]), len(summary)))

# ---------------- the scanner: one trade at a time over all pairs and strategies
def scanner(tf, mode, pick, flip=False, maxpos=1, look=60, seed=7):
    cand = []
    for name in STRATS:
        for x in standalone[(tf, name, mode[0])]: cand.append((x[0], name) + x[1:])      # (entry_t, strat, r, exit_t, sym, k, s, sd)
    cand.sort(key=lambda x: x[0])
    hist = sorted(((x[3], x[1], x[4], x[2]) for x in cand))                                  # (exit_t, strat, sym, r) known after exit
    hx = [h[0] for h in hist]
    out = []; open_until = []; i = 0; rr = random.Random(seed)
    while i < len(cand):
        t = cand[i][0]; group = []
        while i < len(cand) and cand[i][0] == t: group.append(cand[i]); i += 1
        open_until = [u for u in open_until if u > t]
        if len(open_until) >= maxpos: continue
        if pick == "random": ch = rr.choice(group)
        else:
            m = bisect.bisect_left(hx, t); lo = bisect.bisect_left(hx, t - look * 86400)
            score = {}
            for h in hist[lo:m]: score[(h[1], h[2])] = score.get((h[1], h[2]), 0) + h[3]
            ranked = sorted(group, key=lambda g: score.get((g[1], g[4]), 0), reverse=True)
            ch = ranked[0]
            if pick == "best+" and score.get((ch[1], ch[4]), 0) <= 0: continue
        P = pairs[ch[4]]; s = ch[6] if not flip else rr.choice((1, -1))
        r, j = P.trade(ch[5], s, ch[7], mode)
        out.append((t, r, P.T[min(j, P.n - 1)], ch[4])); open_until.append(P.T[min(j, P.n - 1)])
    return out

print("\n==== SCANNER: picks the pair itself, one trade at a time (and up to 3 at once) ====")
for tf in (15, 60):
    for mode in MODES:
        for pick, mp in (("best+", 1), ("best+", 3), ("best", 1), ("random", 1)):
            tr = scanner(tf, mode, pick, maxpos=mp); st = stats(tr)
            if not st: print("  %dm %-8s %-7s max %d: no trades" % (tf, mode[0], pick, mp)); continue
            coins = [sum(x[1] for x in scanner(tf, mode, pick, flip=True, maxpos=mp, seed=100 + c)) for c in range(5)]
            u = "R" if mode[1] is None else "%"
            print("  %dm %-8s pick=%-6s max %d open: %4d trades win %3.0f%% total %+7.0f%s (avg win %+.0f, avg loss %+.0f) thirds %+.0f/%+.0f/%+.0f months+ %d/%d losses in a row %d | coin-flip direction avg %+.0f%s" % (
                tf, mode[0], pick, mp, st["n"], st["win"], st["tot"], u, st["aw"], st["al"], st["th"][0], st["th"][1], st["th"][2], st["mpos"], st["mn"], st["streak"], np.mean(coins), u))
            sys.stdout.flush()
