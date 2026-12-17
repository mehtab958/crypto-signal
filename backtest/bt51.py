#!/usr/bin/env python3
"""(bt51) The 28 MetaQuotes candle-pattern EAs (7 patterns x 4 oscillators) on 6 months of real gold (1m path).
Patterns (MetaQuotes code, bar 1 = last closed, AvgBody = mean body of bars 1..12, MA = SMA5 close at bar 2):
  BC  3 Black Crows / 3 White Soldiers      EN  Bearish / Bullish Engulfing      HA  Bearish / Bullish Harami
  ML  Meeting Lines                         DC  Dark Cloud / Piercing (fixed)    HM  Hanging Man / Hammer
  ME  Evening / Morning Star + Doji
Confirm on bar 1: CCI37 buy<-50 sell>50 | MFI37 buy<40 sell>60 | RSI37 buy<40 sell>60 | Stoch(47,9,13) signal buy<30 sell>70
Exits as in the EAs: SL/TP, oscillator close signal (CCI 80/-80, MFI/RSI 70/30, Stoch 80/20 crosses), close after 10 bars.
One position per direction per EA. Cost $0.30/oz per trade. Luck check: same entries, coin-flip direction (10 seeds).
Exit sets: $2/$2 (200 points on 2-digit gold), $0.20/$0.20 (200 points on 3-digit gold, e.g. Exness),
ATR 1/1, ATR 1.5/1.5, ATR 1/2."""
import json, gzip, sys, random, ctypes, subprocess, bisect
from datetime import datetime, timezone
import numpy as np
import backtest as B, bt2

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
m1.sort(); n1 = len(m1)
T = [b[0] for b in m1]
O = np.array([b[1] for b in m1]); H = np.array([b[2] for b in m1]); L = np.array([b[3] for b in m1]); C = np.array([b[4] for b in m1])
t0, t1 = T[0], T[-1]; edges = [t0 + (t1 - t0) * q // 3 for q in range(4)]
period = lambda t: 0 if t < edges[1] else (1 if t < edges[2] else 2)
print("gold %s -> %s, %d 1m bars" % (U(t0).date(), U(t1).date(), n1)); sys.stdout.flush()
COST = 0.30

open("walk.c", "w").write(r"""
void walk(int n, const double*O, const double*H, const double*L, const double*C, int m,
          const int*K, const int*S, const double*SD, const double*TD, const int*E, double*P, int*X, int*W){
  for(int t=0;t<m;t++){
    int k=K[t], s=S[t], end=E[t]; double e=O[k], sl=e-s*SD[t], tp=TD[t]>0? e+s*TD[t] : (s>0?1e18:-1e18);
    int done=0;
    for(int j=k;j<end && !done;j++){
      double pth[4]; pth[0]=O[j]; if(C[j]>=O[j]){pth[1]=L[j];pth[2]=H[j];} else {pth[1]=H[j];pth[2]=L[j];} pth[3]=C[j];
      for(int q=0;q<3 && !done;q++){
        double p=pth[q], b=pth[q+1];
        if(s>0){
          if(q==0 && p<=sl){P[t]=p-e;X[t]=j;W[t]=1;done=1;break;}
          if(q==0 && p>=tp){P[t]=p-e;X[t]=j;W[t]=2;done=1;break;}
          if(b<p && b<=sl){P[t]=sl-e;X[t]=j;W[t]=1;done=1;break;}
          if(b>p && b>=tp){P[t]=tp-e;X[t]=j;W[t]=2;done=1;break;}
        } else {
          if(q==0 && p>=sl){P[t]=e-p;X[t]=j;W[t]=1;done=1;break;}
          if(q==0 && p<=tp){P[t]=e-p;X[t]=j;W[t]=2;done=1;break;}
          if(b>p && b>=sl){P[t]=e-sl;X[t]=j;W[t]=1;done=1;break;}
          if(b<p && b<=tp){P[t]=e-tp;X[t]=j;W[t]=2;done=1;break;}
        }
      }
    }
    if(!done){ double x = end<n? O[end] : C[n-1]; P[t]=(x-e)*s; X[t]=end<n? end : n-1; W[t]=3; }
  }
}
""")
subprocess.check_call(["gcc", "-O2", "-shared", "-fPIC", "walk.c", "-o", "walk.so"])
lib = ctypes.CDLL("./walk.so")
dp = lambda a: a.ctypes.data_as(ctypes.POINTER(ctypes.c_double))
ip = lambda a: a.ctypes.data_as(ctypes.POINTER(ctypes.c_int))

def walk_batch(K, S, SD, TD, E):
    m = len(K)
    K = np.ascontiguousarray(K, np.int32); S = np.ascontiguousarray(S, np.int32); E = np.ascontiguousarray(E, np.int32)
    SD = np.ascontiguousarray(SD, np.float64); TD = np.ascontiguousarray(TD, np.float64)
    P = np.zeros(m); X = np.zeros(m, np.int32); W = np.zeros(m, np.int32)
    lib.walk(n1, dp(O), dp(H), dp(L), dp(C), m, ip(K), ip(S), dp(SD), dp(TD), ip(E), dp(P), ip(X), ip(W))
    return P, X, W

# ---------------- indicators (MT5 formulas)
def sma(x, n):
    out = np.full(len(x), np.nan); cs = np.cumsum(np.insert(x, 0, 0.0)); out[n - 1:] = (cs[n:] - cs[:-n]) / n; return out
def cci(c, n=37):
    out = np.full(len(c), np.nan); m = sma(c, n)
    for i in range(n - 1, len(c)):
        d = np.mean(np.abs(c[i - n + 1:i + 1] - m[i]))
        out[i] = (c[i] - m[i]) / (0.015 * d) if d > 0 else 0.0
    return out
def rsi(c, n=37):
    out = np.full(len(c), np.nan); d = np.diff(c, prepend=c[0]); up = np.maximum(d, 0); dn = np.maximum(-d, 0)
    ap = up[1:n + 1].mean(); an = dn[1:n + 1].mean()
    for i in range(n, len(c)):
        if i > n: ap = (ap * (n - 1) + up[i]) / n; an = (an * (n - 1) + dn[i]) / n
        out[i] = 100.0 if an == 0 else 100 - 100 / (1 + ap / an)
    return out
def mfi(h, l, c, v, n=37):
    tp = (h + l + c) / 3; out = np.full(len(c), np.nan)
    pf = np.where(np.diff(tp, prepend=tp[0]) > 0, tp * v, 0.0); nf = np.where(np.diff(tp, prepend=tp[0]) < 0, tp * v, 0.0)
    cp = np.cumsum(np.insert(pf, 0, 0)); cn = np.cumsum(np.insert(nf, 0, 0))
    for i in range(n, len(c)):
        p = cp[i + 1] - cp[i + 1 - n]; q = cn[i + 1] - cn[i + 1 - n]
        out[i] = 100.0 if q == 0 else 100 - 100 / (1 + p / q)
    return out
def stoch_signal(h, l, c, K=47, D=9, S=13):
    nb = len(c); ll = np.full(nb, np.nan); hh = np.full(nb, np.nan)
    for i in range(K - 1, nb): ll[i] = l[i - K + 1:i + 1].min(); hh[i] = h[i - K + 1:i + 1].max()
    num = c - ll; den = hh - ll; main = np.full(nb, np.nan)
    for i in range(K - 1 + S - 1, nb):
        a = num[i - S + 1:i + 1].sum(); b = den[i - S + 1:i + 1].sum(); main[i] = 100.0 if b == 0 else 100 * a / b
    return sma(np.nan_to_num(main, nan=50.0), D)

def sh(x, k):                     # value k bars back
    out = np.full(len(x), np.nan); out[k:] = x[:-k] if k else x; return out

def patterns(o, h, l, c):
    """+1 buy / -1 sell per closed bar i (bar1=i, bar2=i-1, bar3=i-2). Same order of checks as the EAs."""
    nb = len(c); body = np.abs(o - c); avg = sh(sma(body, 12), 0)       # mean body of bars i-11..i
    ma2 = sh(sma(c, 5), 1)
    O1, O2, O3 = o, sh(o, 1), sh(o, 2); C1, C2, C3 = c, sh(c, 1), sh(c, 2)
    H1, H2 = h, sh(h, 1); L1, L2 = l, sh(l, 1)
    M1, M2, M3 = (H1 + L1) / 2, (H2 + L2) / 2, (sh(h, 2) + sh(l, 2)) / 2
    MOC2, MOC3 = (O2 + C2) / 2, (O3 + C3) / 2
    P = {}
    def pick(*pairs):
        out = np.zeros(nb, np.int8); done = np.zeros(nb, bool)
        for cond, s in pairs:
            cond = np.nan_to_num(cond, nan=0).astype(bool) & ~done; out[cond] = s; done |= cond
        return out
    with np.errstate(invalid="ignore"):
        P["BC"] = pick(((O3 - C3 > avg) & (O2 - C2 > avg) & (O1 - C1 > avg) & (M2 < M3) & (M1 < M2), -1),
                       ((C3 - O3 > avg) & (C2 - O2 > avg) & (C1 - O1 > avg) & (M2 > M3) & (M1 > M2), 1))
        P["EN"] = pick(((O2 < C2) & (O1 - C1 > avg) & (C1 < O2) & (MOC2 > ma2) & (O1 > C2), -1),
                       ((O2 > C2) & (C1 - O1 > avg) & (C1 > O2) & (MOC2 < ma2) & (O1 < C2), 1))
        P["HA"] = pick(((C1 < O1) & (C2 - O2 > avg) & (C1 > O2) & (O1 < C2) & (M2 > ma2), -1),
                       ((C1 > O1) & (O2 - C2 > avg) & (C1 < O2) & (O1 > C2) & (M2 < ma2), 1))
        P["ML"] = pick(((C2 - O2 > avg) & (O1 - C1 > avg) & (np.abs(C1 - C2) < 0.1 * avg), -1),
                       ((O2 - C2 > avg) & (C1 - O1 > avg) & (np.abs(C1 - C2) < 0.1 * avg), 1))
        P["DC"] = pick(((C2 - O2 > avg) & (C1 < C2) & (C1 > O2) & (MOC2 > ma2) & (O1 > H2), -1),
                       ((C1 - O1 > avg) & (O2 - C2 > avg) & (C1 > C2) & (C1 < O2) & (MOC2 < ma2) & (O1 < L2), 1))
        # DC as uploaded: a stray "return(true);" makes every bar that is not a Dark Cloud a BUY (piercing never trades)
        dcs = (C2 - O2 > avg) & (C1 < C2) & (C1 > O2) & (MOC2 > ma2) & (O1 > H2)
        pierce = (C1 - O1 > avg) & (O2 - C2 > avg) & (C1 > C2) & (C1 < O2) & (MOC2 < ma2) & (O1 < L2)
        P["DCbug"] = pick((dcs, -1), (~np.nan_to_num(pierce, nan=0).astype(bool) & ~np.isnan(avg) & ~np.isnan(ma2), 1))
        up3 = np.minimum(O1, C1) > (H1 - (H1 - L1) / 3)
        P["HM"] = pick(((M1 > ma2) & up3 & (C1 > C2) & (O1 > O2), -1),
                       ((M1 < ma2) & up3 & (C1 < C2) & (O1 < O2), 1))
        P["ME"] = pick(((C3 - O3 > avg) & (np.abs(C2 - O2) < avg * 0.1) & (C2 > C3) & (O2 > O3) & (O1 < C2) & (C1 < C2), -1),
                       ((C3 - O3 > avg) & (np.abs(C2 - O2) < avg * 0.5) & (C2 > C3) & (O2 > O3) & (C1 < MOC3), -1),
                       ((O3 - C3 > avg) & (np.abs(C2 - O2) < avg * 0.1) & (C2 < C3) & (O2 < O3) & (O1 > C2) & (C1 > C2), 1),
                       ((O3 - C3 > avg) & (np.abs(C2 - O2) < avg * 0.5) & (C2 < C3) & (O2 < O3) & (C1 > MOC3), 1))
    return P

OSC = {"CCI": (-50, 50, 80, -80), "MFI": (40, 60, 70, 30), "RSI": (40, 60, 70, 30), "STO": (30, 70, 80, 20)}
def osc_rules(x, name):
    buy_lt, sell_gt, hi, lo = OSC[name]; p = sh(x, 1)
    with np.errstate(invalid="ignore"):
        conf_b = x < buy_lt; conf_s = x > sell_gt
        cl_long = ((x < hi) & (p > hi)) | ((x < lo) & (p > lo))
        cl_short = ((x > lo) & (p < lo)) | ((x > hi) & (p < hi))
    return conf_b, conf_s, cl_long, cl_short

PATS = ["BC", "EN", "HA", "ML", "DC", "HM", "ME"]
EXITS = [("$2/$2", "usd", 2.0, 2.0), ("$0.20/$0.20", "usd", 0.20, 0.20), ("ATR 1/1", "atr", 1.0, 1.0),
         ("ATR 1.5/1.5", "atr", 1.5, 1.5), ("ATR 1/2", "atr", 1.0, 2.0)]
DUR = 10
rng = random.Random(51)
results = []        # (tf, exit, combo, stats dict)
portfolio = {}      # (tf, exit) -> list of (t_exit, pnl$ per oz, t_entry)

def nxt_true(a):
    """index of the first True at or after i (len if none)"""
    nb = len(a); out = np.full(nb + 1, nb, np.int64)
    for i in range(nb - 1, -1, -1): out[i] = i if a[i] else out[i + 1]
    return out

def run_trades(cands, sd_of, td_of, ends_of, flip=None):
    """cands: list of (i, k, s). Returns accepted trades [(k, s, pnl, x, sd, why)] with one position per direction."""
    if not cands: return []
    S = [s if flip is None else flip[q] for q, (i, k, s) in enumerate(cands)]
    K = [k for i, k, s in cands]; SD = [sd_of[i] for i, k, s in cands]; TD = [td_of[i] for i, k, s in cands]
    E = [ends_of(i, s) for (i, k, _), s in zip(cands, S)]
    P, X, W = walk_batch(K, S, SD, TD, E)
    busy = {1: -1, -1: -1}; out = []
    for q, k in enumerate(K):
        s = S[q]
        if k <= busy[s]: continue
        busy[s] = X[q]; out.append((k, s, P[q] - COST, X[q], SD[q], W[q]))
    return out

def summarize(tr):
    n = len(tr)
    if n == 0: return None
    R = [p / sd for k, s, p, x, sd, w in tr]; usd = sum(p for k, s, p, x, sd, w in tr)
    th = [[0, 0.0], [0, 0.0], [0, 0.0]]; mo = {}
    for (k, s, p, x, sd, w), r in zip(tr, R):
        q = period(T[k]); th[q][0] += 1; th[q][1] += r
        m_ = U(T[k]).strftime("%m"); mo[m_] = mo.get(m_, 0.0) + r
    wins = sum(1 for r in R if r > 0)
    return dict(n=n, R=sum(R), usd=usd, win=100.0 * wins / n, th=th,
                mpos=sum(1 for v in mo.values() if v > 0), mn=len(mo))

for tf in (5, 15, 30, 60):
    bars = B.agg(m1, tf); nb = len(bars)
    o = np.array([b[1] for b in bars]); h = np.array([b[2] for b in bars]); l = np.array([b[3] for b in bars])
    c = np.array([b[4] for b in bars]); v = np.array([float(b[5]) for b in bars]); st = [b[0] for b in bars]
    atr = np.array(bt2.atr(bars))
    k_at_close = np.array([bisect.bisect_left(T, b[0] + tf * 60) for b in bars])      # entry 1m index after bar i closes
    k_at_start = np.array([bisect.bisect_left(T, b[0]) for b in bars] + [n1])
    P = patterns(o, h, l, c)
    oscv = {"CCI": cci(c), "MFI": mfi(h, l, c, v), "RSI": rsi(c), "STO": stoch_signal(h, l, c)}
    rules = {k: osc_rules(x, k) for k, x in oscv.items()}
    print("\n==== M%d: %d bars | pattern bars (any direction): %s" % (tf, nb, " ".join("%s %d" % (p, int((P[p] != 0).sum())) for p in PATS + ["DCbug"])))
    sys.stdout.flush()
    for ename, kind, a, b in EXITS:
        sd_of = (np.full(nb, a) if kind == "usd" else a * atr); td_of = (np.full(nb, b) if kind == "usd" else b * atr)
        pf = []
        for pn in PATS + ["DCbug"]:
            sig = P[pn]
            for on in ("CCI", "MFI", "RSI", "STO"):
                cb, cs, cl, csh = rules[on]
                conf = np.where(sig > 0, cb, np.where(sig < 0, cs, False)) & (np.arange(nb) >= 60)
                opened = conf & (sig != 0)
                cL = cl & ~opened; cS = csh & ~opened & True
                cL = cL & ~cS                                  # EA: the short-close check overwrites the long one
                nL = nxt_true(np.nan_to_num(cL).astype(bool)); nS = nxt_true(np.nan_to_num(cS).astype(bool))
                def ends_of(i, s, nL=nL, nS=nS):
                    j = (nL if s > 0 else nS)[i + 1] if i + 1 < nb else nb
                    e_sig = k_at_close[j] if j < nb else n1 - 1
                    e_time = k_at_start[i + 1 + DUR] if i + 1 + DUR < nb else n1 - 1
                    return int(min(e_sig, e_time, n1 - 1))
                cands = [(i, int(k_at_close[i]), int(sig[i])) for i in np.nonzero(opened)[0]
                         if k_at_close[i] < n1 - 1 and atr[i] > 0]
                tr = run_trades(cands, sd_of, td_of, ends_of)
                sm = summarize(tr)
                if sm is None: continue
                coin = []
                for seed in range(10):
                    fl = [rng.choice((1, -1)) for _ in cands]
                    ct = run_trades(cands, sd_of, td_of, ends_of, flip=fl); coin.append(sum(p / sd for k, s, p, x, sd, w in ct))
                coin.sort(); sm["coin_mean"] = sum(coin) / len(coin); sm["coin90"] = coin[8]
                sm["beat"] = sum(1 for x in coin if sm["R"] > x)
                results.append((tf, ename, pn + "-" + on, sm))
                if pn != "DCbug":
                    pf += [(T[x], p, T[k]) for k, s, p, x, sd, w in tr]
        portfolio[(tf, ename)] = pf

    # ---- combined: one bot, all 7 patterns, needs >= m oscillators agreeing, one position per direction, SL/TP + 10-bar exit
    for ename, kind, a, b in EXITS[2:]:
        sd_of = a * atr; td_of = b * atr
        for mreq in (0, 1, 2, 3, 4):
            cands = []
            for i in range(60, nb):
                if k_at_close[i] >= n1 - 1 or atr[i] <= 0: continue
                for pn in PATS:
                    s = int(P[pn][i])
                    if not s: continue
                    votes = sum(1 for on in rules if (rules[on][0][i] if s > 0 else rules[on][1][i]))
                    if votes >= mreq: cands.append((i, int(k_at_close[i]), s)); break
            def ends_time(i, s):
                return int(k_at_start[i + 1 + DUR]) if i + 1 + DUR < nb else n1 - 1
            tr = run_trades(cands, sd_of, td_of, ends_time); sm = summarize(tr)
            if sm is None: continue
            coin = []
            for seed in range(10):
                fl = [rng.choice((1, -1)) for _ in cands]
                ct = run_trades(cands, sd_of, td_of, ends_time, flip=fl); coin.append(sum(p / sd for k, s, p, x, sd, w in ct))
            coin.sort(); sm["coin_mean"] = sum(coin) / 10; sm["coin90"] = coin[8]; sm["beat"] = sum(1 for x in coin if sm["R"] > x)
            results.append((tf, ename, "ALL7 vote>=%d" % mreq, sm))

def line(tf, en, name, s):
    th = s["th"]
    surv = s["n"] >= 60 and all(x[0] >= 10 and x[1] > 0 for x in th) and s["mpos"] >= 4
    return "M%-2d %-11s %-16s n=%4d win %4.1f%% %+7.1fR $%+8.1f/oz | thirds %+6.1f %+6.1f %+6.1f | months+ %d/%d | coin avg %+6.1fR, beat %2d/10 %s" % (
        tf, en, name, s["n"], s["win"], s["R"], s["usd"], th[0][1], th[1][1], th[2][1], s["mpos"], s["mn"], s["coin_mean"], s["beat"],
        "SURVIVOR" if surv and s["beat"] >= 9 else "")

print("\n================ EVERY EA AS MetaQuotes WROTE IT (its own exits), per timeframe and stop setting ================")
for tf in (5, 15, 30, 60):
    for en, *_ in EXITS:
        rs = [r for r in results if r[0] == tf and r[1] == en and not r[2].startswith("ALL7")]
        if not rs: continue
        tot = sum(r[3]["R"] for r in rs if not r[2].startswith("DCbug")); usd = sum(r[3]["usd"] for r in rs if not r[2].startswith("DCbug"))
        nt = sum(r[3]["n"] for r in rs if not r[2].startswith("DCbug")); pos = sum(1 for r in rs if r[3]["R"] > 0 and not r[2].startswith("DCbug"))
        print("\n-- M%d %s: 28 EAs together %d trades, %+.1fR, $%+.0f per 0.01 lot each; %d of 28 EAs positive" % (tf, en, nt, tot, usd, pos))
        for r in sorted(rs, key=lambda r: -r[3]["R"]): print("  " + line(*r))
        sys.stdout.flush()

print("\n================ ONE COMBINED BOT (all 7 patterns, oscillator votes, ATR stops, 10-bar exit) ================")
for r in results:
    if r[2].startswith("ALL7"): print("  " + line(*r))

print("\n================ SURVIVORS (all thirds positive >=10 trades each, 4+ months green, 60+ trades, beat 9/10 coin flips) ================")
sv = [r for r in results if "SURVIVOR" in line(*r)]
for r in sorted(sv, key=lambda r: -r[3]["R"]): print("  " + line(*r))
print("  %d survivors out of %d tests" % (len(sv), len(results)))

print("\n================ ALL 28 RUNNING AT ONCE (0.01 lot each): equity in $ ================")
for (tf, en), pf in sorted(portfolio.items()):
    if not pf: continue
    pf.sort(); eq = 0.0; pk = 0.0; dd = 0.0; mo = {}
    for tx, p, tk in pf:
        eq += p; pk = max(pk, eq); dd = max(dd, pk - eq); m_ = U(tx).strftime("%m"); mo[m_] = mo.get(m_, 0.0) + p
    ev = sorted([(tk, 1) for tx, p, tk in pf] + [(tx, -1) for tx, p, tk in pf]); cur = mx = 0
    for t_, d_ in ev: cur += d_; mx = max(mx, cur)
    print("  M%-2d %-11s %5d trades  total $%+8.0f  worst dip $%6.0f  most open at once %2d  months %s" % (
        tf, en, len(pf), eq, dd, mx, " ".join("%s %+.0f" % kv for kv in sorted(mo.items()))))
