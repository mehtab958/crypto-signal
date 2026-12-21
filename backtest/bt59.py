#!/usr/bin/env python3
"""(bt58 data) on real gold (Dukascopy 1m, 1 Jun - 3 Dec 2026).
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


open("rec59.c", "w").write(r"""
#include <math.h>
typedef struct { double target, tpmove, slmove, lot0, extra, maxlot, spread, startbal, lev; int win, tries, closeall, closerec, h0, h1; } P;
typedef struct { double bal, peak, maxlotused, maxloss, made_before_bust, capresets, marginresets; long long bust; int windows, hits, maxchain, ch5, ch7, ch9, trades, wins; } R;
static double lotfor(double need, P*p){ double l = need/(p->tpmove*100.0); l = ceil(l/0.01 - 1e-9)*0.01; return l; }
void sim(int n, const long long*T, const double*O, const double*H, const double*L, const double*C, const signed char*D, const int*HR, P p, R*r, double*day, long long*dayt, int*nd){
  double bal=p.startbal, peak=bal, losssum=0, e=0, lot=0, tpm=0, slm=0, realized=0; int open=0, s=0, tries=0, done=0, chain=0, rec=0;
  long long cw=-1; *nd=0; r->bust=0; r->maxlotused=0; r->maxloss=0; r->capresets=0; r->marginresets=0; r->windows=0; r->hits=0; r->maxchain=0; r->ch5=r->ch7=r->ch9=0; r->trades=0; r->wins=0;
  double winmade=0; int winact=0; long long curday=-1; double daypl=0;
  #define EXIT(px, pnlv) { double pnl_=(pnlv); bal+=pnl_; realized+=pnl_; daypl+=pnl_; r->trades++; open=0; \
      if(pnl_<0){ losssum+=-pnl_; chain++; if(chain>r->maxchain) r->maxchain=chain; if(chain==5) r->ch5++; if(chain==7) r->ch7++; if(chain==9) r->ch9++; } \
      else { r->wins++; losssum-=pnl_; if(losssum<=1e-9){ losssum=0; chain=0; } } \
      if(losssum>r->maxloss) r->maxloss=losssum; if(bal>peak) peak=bal; if(bal<=0 && !r->bust){ r->bust=T[j]; r->made_before_bust=peak-p.startbal; } }
  for(int j=0;j<n && !r->bust;j++){
    long long ws=T[j]-T[j]%(p.win*60);
    long long dd=T[j]/86400; if(dd!=curday){ if(curday>=0){ day[*nd]=daypl; dayt[*nd]=curday; (*nd)++; } curday=dd; daypl=0; }
    if(ws!=cw){
      if(open && j>0 && p.closeall && (!rec || p.closerec)){ double pnl=((C[j-1]-e)*s-p.spread)*lot*100.0; EXIT(C[j-1], pnl); }
      if(cw>=0 && winact){ r->windows++; if(realized>=p.target-1e-9) r->hits++; }
      cw=ws; realized=0; tries=0; done=0; winact=0;
    }
    if(r->bust) break;
    int hr=HR[j]; int active=(p.h0<0)||(p.h0<=p.h1?(hr>=p.h0&&hr<p.h1):(hr>=p.h0||hr<p.h1));
    double pth[4]; pth[0]=O[j]; if(C[j]>=O[j]){pth[1]=L[j];pth[2]=H[j];} else {pth[1]=H[j];pth[2]=L[j];} pth[3]=C[j];
    for(int q=0;q<3 && !r->bust;q++){
      double a=pth[q], b=pth[q+1], x=a;
      for(int guard=0; guard<50 && !r->bust; guard++){
        if(!open){
          if(done || !active || tries>=p.tries) break;
          /* open a trade at x */
          double need; rec = losssum>0;
          if(rec){ need=losssum+p.extra*p.target; lot=lotfor(need,&p);
                   if(p.maxlot>0 && lot>p.maxlot+1e-9){ losssum=0; chain=0; rec=0; lot=p.lot0; r->capresets+=1; } }
          if(!rec){ lot=p.lot0; need=p.target-realized; if(need<p.target*0.2) need=p.target*0.2; }
          if(lot*100.0*x/p.lev > bal){ losssum=0; chain=0; rec=0; lot=p.lot0; r->marginresets+=1; need=p.target; }
          if(lot>r->maxlotused) r->maxlotused=lot;
          s=D[j]; e=x; tpm=(rec? p.tpmove : need/(lot*100.0))+p.spread; slm=p.slmove-p.spread; open=1; tries++; winact=1;
        }
        double m0=(x-e)*s, m1=(b-e)*s, hit=0; int ev=0;
        if(m0>=tpm){hit=m0;ev=1;} else if(m0<=-slm){hit=m0;ev=-1;}
        else if(m1>=tpm){hit=tpm;ev=1;} else if(m1<=-slm){hit=-slm;ev=-1;}
        if(!ev) break;
        double px=e+s*hit; EXIT(px, (hit-p.spread)*lot*100.0);
        if(realized>=p.target-1e-9) done=1;
        x=px;
      }
    }
  }
  if(curday>=0){ day[*nd]=daypl; dayt[*nd]=curday; (*nd)++; }
  r->bal=bal; r->peak=peak; if(!r->bust) r->made_before_bust=peak-p.startbal;
}
""")
subprocess.check_call(["gcc", "-O2", "-shared", "-fPIC", "rec59.c", "-o", "rec59.so", "-lm"])
lib = ctypes.CDLL("./rec59.so")
class Pc(ctypes.Structure):
    _fields_ = [(nm, ctypes.c_double) for nm in ("target", "tpmove", "slmove", "lot0", "extra", "maxlot", "spread", "startbal", "lev")] + \
               [(nm, ctypes.c_int) for nm in ("win", "tries", "closeall", "closerec", "h0", "h1")]
class Rc(ctypes.Structure):
    _fields_ = [(nm, ctypes.c_double) for nm in ("bal", "peak", "maxlotused", "maxloss", "made_before_bust", "capresets", "marginresets")] + \
               [("bust", ctypes.c_longlong)] + [(nm, ctypes.c_int) for nm in ("windows", "hits", "maxchain", "ch5", "ch7", "ch9", "trades", "wins")]
Tl = T.astype(np.int64); HR = hour.astype(np.int32)
dp = lambda a: a.ctypes.data_as(ctypes.POINTER(ctypes.c_double))
dayb = np.zeros(400); dayt = np.zeros(400, dtype=np.int64)
def run(dirk="15m trend", sl=1.0, tries=3, spread=0.25, extra=2.0, maxlot=0.0, start=500.0, closerec=1, h=(-1, -1), lev=2000.0):
    p = Pc(1.0, 1.0, sl, 0.01, extra, maxlot, spread, start, lev, 5, tries, 1, closerec, h[0], h[1]); r = Rc(); nd = ctypes.c_int(0)
    D = DIRS[dirk]
    lib.sim(n1, Tl.ctypes.data_as(ctypes.POINTER(ctypes.c_longlong)), dp(O), dp(H), dp(L), dp(C), D.ctypes.data_as(ctypes.POINTER(ctypes.c_byte)),
            HR.ctypes.data_as(ctypes.POINTER(ctypes.c_int)), p, ctypes.byref(r), dp(dayb), dayt.ctypes.data_as(ctypes.POINTER(ctypes.c_longlong)), ctypes.byref(nd))
    return r, dayb[:nd.value].copy()

def show(label, r, days, start):
    dur = (r.bust - T[0]) / 86400.0 if r.bust else (T[-1] - T[0]) / 86400.0
    end = ("BUST on %s (after %.1f days; it was up to $%+.0f before that)" % (U(r.bust).strftime("%d %b %H:%M"), dur, r.made_before_bust)) if r.bust else ("$%.0f -> $%.0f after 6 months" % (start, r.bal))
    print("  %-44s %s | $1 made in %4.1f%% of windows | trades %6d won %3.0f%% | biggest lot %.2f | most losses in a row %2d (5+: %d, 7+: %d, 9+: %d) | biggest loss to win back $%.0f | green days %d/%d%s" % (
        label, end, 100.0 * r.hits / max(1, r.windows), r.trades, 100.0 * r.wins / max(1, r.trades), r.maxlotused, r.maxchain, r.ch5, r.ch7, r.ch9, r.maxloss,
        int((days > 0).sum()), len(days), (" | lot-cap resets %d" % r.capresets) if r.capresets else "") + (" | margin resets %d" % r.marginresets if r.marginresets else ""))
    sys.stdout.flush()

print("\n==== 1. YOUR RULE: 0.01 lot, $1 take profit ($1 move), stop $1 move; after a loss the next lot wins back ALL losses + $2; after a win back to 0.01 ====")
print("     (spread $0.25, 15m trend direction, up to 3 trades per 5-minute window, gold leverage 1:2000, no lot limit)")
for st in (500, 1000, 5000, 10000, 50000):
    r, d = run(start=st); show("start $%d" % st, r, d, st)
print("\n==== 2. Same, but only 1 trade per window / recovery trades kept open past the window end ====")
for st in (1000, 10000):
    r, d = run(start=st, tries=1); show("1 trade per window, start $%d" % st, r, d, st)
    r, d = run(start=st, closerec=0); show("recovery kept open, start $%d" % st, r, d, st)
print("\n==== 3. Wider stops (each loss bigger, wins more often) ====")
for sl in (2.0, 3.0, 5.0):
    for st in (1000, 10000):
        r, d = run(sl=sl, start=st); show("stop $%.0f move, start $%d" % (sl, st), r, d, st)
print("\n==== 4. With a lot limit: when the next lot would be bigger, accept the loss and go back to 0.01 ====")
for ml in (0.06, 0.12, 0.24, 0.48, 0.96):
    for st in (500, 1000):
        r, d = run(maxlot=ml, start=st); show("max lot %.2f, start $%d" % (ml, st), r, d, st)
print("\n==== 5. Raw/zero account (spread $0.10) and busy hours only ====")
for st in (1000, 10000):
    r, d = run(spread=0.10, start=st); show("spread $0.10, start $%d" % st, r, d, st)
    r, d = run(h=(7, 20), start=st); show("07-20 UTC only, start $%d" % st, r, d, st)
    r, d = run(spread=0.10, h=(7, 20), maxlot=0.24, start=st); show("spread $0.10 + 07-20 UTC + max lot 0.24, $%d" % st, r, d, st)
print("\n==== 6. Other directions (start $10000) ====")
for dk in DIRS:
    r, d = run(dirk=dk, start=10000); show(dk, r, d, 10000)
print("\n==== 7. Extra profit after a loss: x0 (just win back + $1 window), x1, x2 (yours), x3 (start $10000) ====")
for ex in (0.0, 1.0, 2.0, 3.0):
    r, d = run(extra=ex, start=10000); show("loss + %.0f x $1" % ex, r, d, 10000)
print("\n==== 8. Unlimited money (no bust, no margin limit): how big the lots and losses get in 6 months ====")
r, d = run(start=1e12, lev=1e12); show("your rule, unlimited money", r, d, 1e12)
r, d = run(start=1e12, lev=1e12, sl=3.0); show("your rule, stop $3, unlimited money", r, d, 1e12)
