#!/usr/bin/env python3
"""(bt58) "$1 every 5 minutes" on real gold (Dukascopy 1m, 1 Jun - 3 Dec 2026).
Each 5-minute window (aligned to M5 candles) tries to make $1:
  - open a trade (0.01 lot = $1 per $1 move); take profit = what is still missing for the window's target
  - stop = $SL price move; after a loss it tries again in the same window (up to N tries)
  - once the window has made its target it waits for the next window; anything open at the window end is closed
Modes:  fixed   = same lot always, a missed window is just missed
        carry   = a missed window's shortfall is added to the next window's target (stay on the $1/5min schedule, capped)
        recover = after a losing trade the lot is doubled until a win (martingale), capped; start balance $500
Spread is paid on every trade (a trade starts at -spread). Inside a 1-minute candle the path is O-L-H-C or O-H-L-C."""
import json, gzip, sys, random, ctypes, subprocess
from datetime import datetime, timezone
import numpy as np
import backtest as B

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
m1.sort(); n1 = len(m1)
T = np.array([b[0] for b in m1], dtype=np.int64)
O = np.array([b[1] for b in m1]); H = np.array([b[2] for b in m1]); L = np.array([b[3] for b in m1]); C = np.array([b[4] for b in m1])
rng1 = H - L
print("gold %s -> %s  price %.0f -> %.0f | %d minutes | average 1m range $%.2f, average 5m range $%.2f" % (
    U(T[0]).date(), U(T[-1]).date(), O[0], C[-1], n1, rng1.mean(), np.mean([max(H[i:i+5]) - min(L[i:i+5]) for i in range(0, n1 - 5, 5)])))
sys.stdout.flush()

# ---------------- direction rules (known at the moment of entry)
def trend_of(tf, n=50):
    bars = B.agg(m1, tf); e = B.ema([b[4] for b in bars], n); out = np.zeros(n1, np.int8); j = -1; st = [b[0] for b in bars]
    for k, t in enumerate(T):
        while j + 1 < len(bars) and st[j + 1] + tf * 60 <= t: j += 1
        if j >= n: out[k] = 1 if bars[j][4] > e[j] else -1
    return out
tr15 = trend_of(15); tr15[tr15 == 0] = 1
last1 = np.ones(n1, np.int8); last1[1:] = np.where(C[:-1] >= O[:-1], 1, -1)
b5 = B.agg(m1, 5); last5 = np.ones(n1, np.int8); j = -1; st5 = [b[0] for b in b5]
for k, t in enumerate(T):
    while j + 1 < len(b5) and st5[j + 1] + 300 <= t: j += 1
    if j >= 0: last5[k] = 1 if b5[j][4] >= b5[j][1] else -1
rr = np.random.default_rng(58); coin = np.where(rr.random(n1) < 0.5, 1, -1).astype(np.int8)
DIRS = {"15m trend": tr15, "follow last 1m": last1, "fade last 1m": (-last1).astype(np.int8), "last 5m candle": last5, "coin flip": coin}
hour = np.array([(t // 3600) % 24 for t in T], dtype=np.int32)
print("direction rules ready"); sys.stdout.flush()

open("win58.c", "w").write(r"""
#include <math.h>
typedef struct { double target, sl, lot, spread, mult, maxlot, maxcarry, startbal; int win, tries, carry, recover, h0, h1; } P;
/* returns number of windows; per window: out[w*6+..] = {start, target, realized, hit, trades, bal} ; bust time in *bust */
int sim(int n, const long long*T, const double*O, const double*H, const double*L, const double*C, const signed char*D, const int*HR,
        P p, double*out, long long*bust){
  int i=0, nw=0, chain=0; double bal=p.startbal, carry=0; *bust=0;
  while(i<n){
    long long ws=T[i]-T[i]%(p.win*60), we=ws+p.win*60; int k=i; while(k<n && T[k]<we) k++;
    int hr=HR[i]; int active = (p.h0<0) || (p.h0<=p.h1 ? (hr>=p.h0 && hr<p.h1) : (hr>=p.h0 || hr<p.h1));
    if(!active){ i=k; continue; }
    double target=p.target+(p.carry?carry:0), realized=0; int tries=0, done=0, open=0, s=0; double e=0, lot=0, tpm=0, slm=0;
    for(int j=i;j<k && !(*bust);j++){
      double pth[4]; pth[0]=O[j]; if(C[j]>=O[j]){pth[1]=L[j];pth[2]=H[j];} else {pth[1]=H[j];pth[2]=L[j];} pth[3]=C[j];
      if(!open && !done && tries<p.tries){
        s=D[j]; e=O[j]; lot=p.lot; if(p.recover){ lot=p.lot*pow(p.mult,chain); if(lot>p.maxlot+1e-9){ chain=0; lot=p.lot; } }
        tpm=(target-realized)/(lot*100.0)+p.spread; slm=p.sl-p.spread; open=1; tries++;
      }
      for(int q=0;q<3 && open;q++){
        double a=pth[q], b=pth[q+1], x=a;
        while(open){
          /* move from x towards b; check stop / target in bid terms */
          double m0=(x-e)*s, m1=(b-e)*s, hit=0; int ev=0;
          if(m0>=tpm){hit=m0;ev=1;} else if(m0<=-slm){hit=m0;ev=-1;}
          else if(m1>=tpm){hit=tpm;ev=1;} else if(m1<=-slm){hit=-slm;ev=-1;}
          if(!ev) break;
          double px=e+s*hit, pnl=(hit-p.spread)*lot*100.0;
          realized+=pnl; bal+=pnl; open=0;
          if(pnl<0) chain++; else if(realized>=target-1e-9) chain=0;
          if(bal<=0){ *bust=T[j]; break; }
          if(realized>=target-1e-9){ done=1; break; }
          if(tries<p.tries){ s=D[j]; e=px; lot=p.lot; if(p.recover){ lot=p.lot*pow(p.mult,chain); if(lot>p.maxlot+1e-9){ chain=0; lot=p.lot; } }
            tpm=(target-realized)/(lot*100.0)+p.spread; slm=p.sl-p.spread; open=1; tries++; x=px; }
        }
      }
    }
    if(open && !(*bust)){ double pnl=((C[k-1]-e)*s-p.spread)*lot*100.0; realized+=pnl; bal+=pnl; if(pnl<0) chain++; if(bal<=0) *bust=T[k-1]; }
    double* o=out+nw*6; o[0]=(double)ws; o[1]=target; o[2]=realized; o[3]=(realized>=target-1e-9)?1:0; o[4]=tries; o[5]=bal; nw++;
    carry = p.carry ? fmin(p.maxcarry, fmax(0, target-realized)) : 0;
    if(*bust) break;
    i=k;
  }
  return nw;
}
""")
subprocess.check_call(["gcc", "-O2", "-shared", "-fPIC", "win58.c", "-o", "win58.so", "-lm"])
lib = ctypes.CDLL("./win58.so")
class Pc(ctypes.Structure):
    _fields_ = [(nm, ctypes.c_double) for nm in ("target", "sl", "lot", "spread", "mult", "maxlot", "maxcarry", "startbal")] + \
               [(nm, ctypes.c_int) for nm in ("win", "tries", "carry", "recover", "h0", "h1")]
lib.sim.restype = ctypes.c_int
Tl = T.astype(np.int64); HR = hour.astype(np.int32)
dp = lambda a: a.ctypes.data_as(ctypes.POINTER(ctypes.c_double))
buf = np.zeros(n1 * 6 // 2 + 100)
def run(dirk, sl=2.0, tries=3, spread=0.25, mode="fixed", maxlot=0.08, maxcarry=5.0, lot=0.01, h=(-1, -1), start=500.0, target=1.0, win=5):
    p = Pc(target, sl, lot, spread, 2.0, maxlot, maxcarry, start, win, tries, 1 if mode == "carry" else 0, 1 if mode == "recover" else 0, h[0], h[1])
    bust = ctypes.c_longlong(0); D = DIRS[dirk]
    nw = lib.sim(n1, Tl.ctypes.data_as(ctypes.POINTER(ctypes.c_longlong)), dp(O), dp(H), dp(L), dp(C), D.ctypes.data_as(ctypes.POINTER(ctypes.c_byte)),
                 HR.ctypes.data_as(ctypes.POINTER(ctypes.c_int)), p, dp(buf), ctypes.byref(bust))
    w = buf[:nw * 6].reshape(nw, 6).copy()
    return w, bust.value

def report(label, w, bust, start=500.0):
    if not len(w): print("  %-52s no windows" % label); return None
    nw = len(w); hit = w[:, 3].sum(); tot = w[:, 2].sum(); days = {}
    for ws, tg, re_, h_, tr, bl in w: d = U(ws).date(); days[d] = days.get(d, 0) + re_
    dv = np.array(list(days.values())); eq = np.cumsum(w[:, 2]); dd = np.max(np.maximum.accumulate(eq) - eq)
    miss = 0; mx = 0
    for h_ in w[:, 3]:
        miss = miss + 1 if h_ == 0 else 0; mx = max(mx, miss)
    per_day_goal = 1.0 * nw / len(days)
    print("  %-52s windows %5d | hit $1 %5.1f%% | trades/window %.1f | total $%+8.0f ($%+6.0f/day, goal $%+.0f/day) | green days %3d/%3d | worst day $%6.0f | worst dip $%5.0f | missed in a row %3d%s" % (
        label, nw, 100.0 * hit / nw, w[:, 4].mean(), tot, tot / len(days), per_day_goal, (dv > 0).sum(), len(dv), dv.min(), dd, mx,
        (" | $%.0f -> BUST %s" % (start, U(bust).strftime("%m-%d %H:%M"))) if bust else (" | $%.0f -> $%.0f" % (start, start + tot))))
    sys.stdout.flush()
    return tot


print("\n==== 9. Whole 6 months, unlimited balance (no bust), month by month, 0.01 lot ====")
def monthly(label, w):
    mo = {}; days = {}
    for ws, tg, re_, h_, tr, bl in w:
        m = U(ws).strftime("%b"); mo[m] = mo.get(m, 0) + re_; d = U(ws).date(); days[d] = days.get(d, 0) + re_
    dv = np.array(list(days.values()))
    print("  %-46s hit $1 %4.1f%% | total $%+7.0f | $%+5.0f/day | green days %3d/%3d | best day $%+4.0f | worst day $%+5.0f | months: %s" % (
        label, 100 * w[:, 3].mean(), w[:, 2].sum(), w[:, 2].sum() / len(days), (dv > 0).sum(), len(dv), dv.max(), dv.min(),
        " ".join("%s %+.0f" % (k, v) for k, v in mo.items())))
    sys.stdout.flush()
BIG = 1e9
for label, kw in [("15m trend, stop $3, 3 tries, spread $0.25", dict(dirk="15m trend", sl=3.0, tries=3)),
                  ("15m trend, stop $5, 1 try,   spread $0.25", dict(dirk="15m trend", sl=5.0, tries=1)),
                  ("15m trend, stop $2, 3 tries, spread $0.25", dict(dirk="15m trend", sl=2.0, tries=3)),
                  ("15m trend, stop $3, 3 tries, spread $0.10", dict(dirk="15m trend", sl=3.0, tries=3, spread=0.10)),
                  ("15m trend, stop $3, 3 tries, 07-20 UTC", dict(dirk="15m trend", sl=3.0, tries=3, h=(7, 20))),
                  ("coin flip, stop $3, 3 tries, spread $0.25", dict(dirk="coin flip", sl=3.0, tries=3)),
                  ("fade 1m,   stop $3, 3 tries, spread $0.25", dict(dirk="fade last 1m", sl=3.0, tries=3)),
                  ("RECOVER max lot 0.32, stop $2, 10 tries", dict(dirk="15m trend", sl=2.0, tries=10, mode="recover", maxlot=0.32)),
                  ("RECOVER max lot 0.08, stop $5, 3 tries", dict(dirk="15m trend", sl=5.0, tries=3, mode="recover", maxlot=0.08))]:
    w, b = run(start=BIG, **kw); monthly(label, w)
