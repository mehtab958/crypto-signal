#!/usr/bin/env python3
"""(bt60) Gold "layers of stop orders on both sides every candle" - tested TICK BY TICK on real Dukascopy XAUUSD ticks.
Every new candle: cancel the old pending orders, place N buy-stops above the price and N sell-stops below it
(first one at +first, then every +gap), lot 0.01 each, small take profit (0.4/0.5/0.6), stop = none or a distance.
A buy-stop fills when the ASK reaches it (at the ask: fast moves fill worse), closes at take profit when the BID reaches it.
Spread: fixed $0.20 like Exness standard (bid from Dukascopy, ask = bid + 0.20) unless said otherwise. Start balance $1000."""
import os, sys, lzma, struct, time, urllib.request, ctypes, subprocess
from datetime import datetime, timezone, timedelta
from concurrent.futures import ThreadPoolExecutor
import numpy as np

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
FN = "goldticks61.npz"
D0, D1 = datetime(2026, 11, 30, tzinfo=timezone.utc), datetime(2026, 12, 19, tzinfo=timezone.utc)

def hour_ticks(h0):
    d = U(h0)
    url = "https://datafeed.dukascopy.com/datafeed/XAUUSD/%04d/%02d/%02d/%02dh_ticks.bi5" % (d.year, d.month - 1, d.day, d.hour)
    for a in range(3):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"}), timeout=20) as r:
                data = r.read()
            break
        except Exception as e:
            if "404" in str(e): return np.zeros((0, 3))
            time.sleep(2 + 2 * a)
    else:
        return None
    if not data: return np.zeros((0, 3))
    raw = lzma.decompress(data, format=lzma.FORMAT_ALONE)
    a = np.frombuffer(raw, dtype=np.dtype([("ms", ">u4"), ("ask", ">u4"), ("bid", ">u4"), ("av", ">f4"), ("bv", ">f4")]))
    return np.column_stack([h0 * 1000 + a["ms"].astype(np.int64), a["bid"] / 1000.0, a["ask"] / 1000.0])

if os.path.exists(FN):
    z = np.load(FN); TK = z["tk"]
else:
    hours = []
    t = int(D0.timestamp())
    while t < int(D1.timestamp()):
        d = U(t)
        if d.weekday() < 5 or (d.weekday() == 6 and d.hour >= 22): hours.append(t)
        t += 3600
    print("hours to download:", len(hours)); sys.stdout.flush()
    with ThreadPoolExecutor(12) as ex: parts = list(ex.map(hour_ticks, hours))
    bad = sum(1 for p in parts if p is None)
    TK = np.concatenate([p for p in parts if p is not None and len(p)])
    np.savez_compressed(FN, tk=TK)
    print("downloaded %d hour files (%d failed)" % (len(hours), bad)); sys.stdout.flush()
TK = TK[np.argsort(TK[:, 0], kind="stable")]
tms = TK[:, 0].astype(np.int64); bid = TK[:, 1].copy(); askd = TK[:, 2].copy()
spr = askd - bid
print("ticks %d | %s -> %s | gold %.2f -> %.2f | Dukascopy spread median $%.3f, mean $%.3f, 95%% $%.3f | ticks per minute ~%.0f" % (
    len(tms), U(tms[0] // 1000), U(tms[-1] // 1000), bid[0], bid[-1], np.median(spr), spr.mean(), np.percentile(spr, 95), len(tms) / ((tms[-1] - tms[0]) / 60000.0) * 7 / 5))
# how far gold moves inside one minute, tick by tick (the part 1-minute candles hide)
mi = tms // 60000; brk = np.nonzero(np.diff(mi))[0] + 1; st = np.r_[0, brk]; en = np.r_[brk, len(mi)]
path = np.array([np.abs(np.diff(bid[a:b])).sum() for a, b in zip(st[:5000], en[:5000])])
print("average distance travelled by the price inside one minute (up and down added): $%.2f" % path.mean())
sys.stdout.flush()

open("grid60.c", "w").write(r"""
#include <math.h>
#include <string.h>
typedef struct { double first, gap, tpa, tpb, tpc, sl, lot, spread, maxfloat, startbal, comm; int layers, per, tfsec, maxopen, usefixed, trendonly; } P;
typedef struct { double bal, mineq, worstfloat, gross_tp, gross_sl, gross_forced, eqend; long long bust; int fills, tps, sls, forced, maxopen_seen, wkcl, placed; } R;
#define MAXP 4000
static int ps[MAXP]; static double pe[MAXP], ptp[MAXP], psl[MAXP], pl[MAXP]; static int np_;
void sim(long long n, const long long*T, const double*B, const double*A, const signed char*TR, P p, R*r, double*day, int*nd){
  double bal=p.startbal; np_=0; memset(r,0,sizeof(R)); r->mineq=bal;
  double bstop[64], sstop[64], btp[64], stp[64]; int nb=0, ns=0; long long cur=-1; int week_off=0; long long lastday=-1; double daypl=0; *nd=0;
  double tps[3]={p.tpa,p.tpb,p.tpc};
  for(long long i=0;i<n;i++){
    double b=B[i], a=p.usefixed? b+p.spread : A[i]; long long t=T[i]/1000;
    long long dd=t/86400; if(dd!=lastday){ if(lastday>=0){ day[*nd]=daypl; (*nd)++; } lastday=dd; daypl=0; }
    long long wd=((t/86400)+3)%7; long long hm=(t%86400)/60;   /* wd: 0=Mon */
    /* weekend: close everything Friday 20:50 UTC, nothing new until the new week */
    if(wd==4 && hm>=20*60+50){
      if(!week_off){ for(int k=0;k<np_;k++){ double px=ps[k]>0? b : a; double pnl=(px-pe[k])*ps[k]*pl[k]*100.0-p.comm*pl[k]; bal+=pnl; daypl+=pnl; r->gross_forced+=pnl; r->wkcl++; } np_=0; nb=ns=0; week_off=1; }
      continue;
    }
    week_off=0;
    /* new candle: cancel old pending orders, place fresh layers */
    long long cnd=t/p.tfsec;
    if(cnd!=cur){ cur=cnd; nb=ns=0;
      if(np_ < p.maxopen){
        for(int k=0;k<p.layers;k++){
          if(!(p.trendonly && TR[i]<0)){ bstop[nb]=a+p.first+k*p.gap; btp[nb]=tps[k%3]; nb++; }
          if(!(p.trendonly && TR[i]>0)){ sstop[ns]=b-p.first-k*p.gap; stp[ns]=tps[k%3]; ns++; }
        }
        r->placed+=nb+ns;
      }
    }
    /* fills */
    for(int k=0;k<nb;k++) if(a>=bstop[k]){ for(int c=0;c<p.per && np_<MAXP && np_<p.maxopen;c++){ ps[np_]=1; pe[np_]=a; ptp[np_]=a+btp[k]; psl[np_]=p.sl>0? a-p.sl : -1e18; pl[np_]=p.lot; np_++; r->fills++; } bstop[k]=bstop[nb-1]; btp[k]=btp[nb-1]; nb--; k--; }
    for(int k=0;k<ns;k++) if(b<=sstop[k]){ for(int c=0;c<p.per && np_<MAXP && np_<p.maxopen;c++){ ps[np_]=-1; pe[np_]=b; ptp[np_]=b-stp[k]; psl[np_]=p.sl>0? b+p.sl : 1e18; pl[np_]=p.lot; np_++; r->fills++; } sstop[k]=sstop[ns-1]; stp[k]=stp[ns-1]; ns--; k--; }
    if(np_>r->maxopen_seen) r->maxopen_seen=np_;
    /* exits */
    double fl=0;
    for(int k=0;k<np_;k++){
      int s=ps[k]; double px=s>0? b : a; int ex=0;
      if(s>0){ if(b>=ptp[k]) ex=1; else if(b<=psl[k]) ex=-1; } else { if(a<=ptp[k]) ex=1; else if(a>=psl[k]) ex=-1; }
      if(ex){ double pnl=(px-pe[k])*s*pl[k]*100.0-p.comm*pl[k]; bal+=pnl; daypl+=pnl; if(ex>0){ r->tps++; r->gross_tp+=pnl; } else { r->sls++; r->gross_sl+=pnl; }
              ps[k]=ps[np_-1]; pe[k]=pe[np_-1]; ptp[k]=ptp[np_-1]; psl[k]=psl[np_-1]; pl[k]=pl[np_-1]; np_--; k--; continue; }
      fl+=(px-pe[k])*s*pl[k]*100.0;
    }
    if(fl<r->worstfloat) r->worstfloat=fl;
    double eq=bal+fl; if(eq<r->mineq) r->mineq=eq;
    if(p.maxfloat>0 && fl<=-p.maxfloat){ for(int k=0;k<np_;k++){ double px=ps[k]>0? b : a; double pnl=(px-pe[k])*ps[k]*pl[k]*100.0-p.comm*pl[k]; bal+=pnl; daypl+=pnl; r->gross_forced+=pnl; r->forced++; } np_=0; nb=ns=0; }
    if(eq<=0){ r->bust=t; break; }
  }
  if(lastday>=0){ day[*nd]=daypl; (*nd)++; }
  double fl=0; for(int k=0;k<np_;k++){ double b=B[n-1], a=p.usefixed? b+p.spread : A[n-1]; double px=ps[k]>0? b : a; fl+=(px-pe[k])*ps[k]*pl[k]*100.0; }
  r->bal=bal; r->eqend=bal+fl;
}
""")
subprocess.check_call(["gcc", "-O2", "-shared", "-fPIC", "grid60.c", "-o", "grid60.so", "-lm"])
lib = ctypes.CDLL("./grid60.so")
class Pc(ctypes.Structure):
    _fields_ = [(nm, ctypes.c_double) for nm in ("first", "gap", "tpa", "tpb", "tpc", "sl", "lot", "spread", "maxfloat", "startbal", "comm")] + \
               [(nm, ctypes.c_int) for nm in ("layers", "per", "tfsec", "maxopen", "usefixed", "trendonly")]
class Rc(ctypes.Structure):
    _fields_ = [(nm, ctypes.c_double) for nm in ("bal", "mineq", "worstfloat", "gross_tp", "gross_sl", "gross_forced", "eqend")] + [("bust", ctypes.c_longlong)] + \
               [(nm, ctypes.c_int) for nm in ("fills", "tps", "sls", "forced", "maxopen_seen", "wkcl", "placed")]
dp = lambda x: x.ctypes.data_as(ctypes.POINTER(ctypes.c_double))
# 15-minute trend (close vs EMA50 of 15m closes) for the "trend side only" variant
m15 = (tms // 900000); cl = {}
for k in range(len(m15)): cl[m15[k]] = bid[k]
keys = sorted(cl); ema = None; trmap = {}; prev = None
for kk in keys:
    c = cl[kk]; ema = c if ema is None else c * 2 / 51 + ema * 49 / 51
    trmap[kk + 1] = 1 if c > ema else -1
TR = np.array([trmap.get(x, 1) for x in m15], dtype=np.int8)
dayb = np.zeros(200)
days_total = (tms[-1] - tms[0]) / 86400000.0 * 5 / 7
def run(first=0.3, gap=0.3, tp=(0.5, 0.5, 0.5), sl=0.0, layers=3, per=1, tf=60, maxopen=30, spread=0.20, fixed=1, maxfloat=0.0, start=1000.0, comm=0.0, trend=0):
    p = Pc(first, gap, tp[0], tp[1], tp[2], sl, 0.01, spread, maxfloat, start, comm, layers, per, tf, maxopen, fixed, trend)
    r = Rc(); nd = ctypes.c_int(0)
    lib.sim(ctypes.c_longlong(len(tms)), tms.ctypes.data_as(ctypes.POINTER(ctypes.c_longlong)), dp(bid), dp(askd), TR.ctypes.data_as(ctypes.POINTER(ctypes.c_byte)), p, ctypes.byref(r), dp(dayb), ctypes.byref(nd))
    return r, dayb[:nd.value].copy()
def show(label, r, d, start=1000.0):
    closed = r.tps + r.sls
    res = ("BUST %s" % U(r.bust).strftime("%d %b %H:%M")) if r.bust else ("$%.0f -> $%.0f" % (start, r.eqend))
    dd = d[np.abs(d) > 1e-9]
    print("  %-58s %-22s | filled %6d (%4.0f/day) | take profits %6d (+$%6.0f) | stops %5d ($%7.0f) | forced/weekend closes $%7.0f | net $%+7.0f ($%+5.0f/day) | green days %2d/%2d | worst open loss $%6.0f | most open %3d" % (
        label, res, r.fills, r.fills / days_total, r.tps, r.gross_tp, r.sls, r.gross_sl, r.gross_forced, r.eqend - start, (r.eqend - start) / days_total,
        (dd > 0).sum(), len(dd), -r.worstfloat, r.maxopen_seen))
    sys.stdout.flush()

print("\n==== 1. Your design: 3+3 stop orders every 1-minute candle, first $0.30 away then every $0.30, take profit $0.40/0.50/0.60, spread $0.20 ====")
for sl in (0.0, 10.0, 5.0, 3.0, 2.0, 1.0):
    r, d = run(tp=(0.4, 0.5, 0.6), sl=sl); show("stop %s" % ("NONE" if sl == 0 else "$%.0f" % sl), r, d)
print("\n==== 2. Closer / further layers and take profits (no stop, max 30 open) ====")
for first, gap in ((0.1, 0.1), (0.3, 0.3), (1.0, 0.5)):
    for tp in ((0.4, 0.4, 0.4), (1.0, 1.0, 1.0)):
        r, d = run(first=first, gap=gap, tp=tp); show("first $%.1f gap $%.1f, TP $%.1f" % (first, gap, tp[0]), r, d)
print("\n==== 3. More layers / several orders at each level (no stop) ====")
for layers, per in ((5, 1), (3, 3), (5, 3)):
    for mo in (30, 100):
        r, d = run(tp=(0.4, 0.5, 0.6), layers=layers, per=per, maxopen=mo); show("%d layers x %d orders, max open %d" % (layers, per, mo), r, d)
print("\n==== 4. Close everything when open losses reach a limit (no stop per order) ====")
for mf in (20.0, 50.0, 100.0, 200.0):
    r, d = run(tp=(0.4, 0.5, 0.6), maxfloat=mf); show("close all at -$%.0f open loss" % mf, r, d)
print("\n==== 5. Candles: new layers every 1, 5, 15 minutes (TP 0.4/0.5/0.6, no stop) ====")
for tf in (60, 300, 900):
    r, d = run(tp=(0.4, 0.5, 0.6), tf=tf); show("every %d min" % (tf // 60), r, d)
print("\n==== 6. Spread: Dukascopy's real spread / $0.10 (raw account) / $0.20 / $0.30 ====")
r, d = run(tp=(0.4, 0.5, 0.6), fixed=0); show("Dukascopy real bid/ask", r, d)
for s in (0.10, 0.20, 0.30):
    r, d = run(tp=(0.4, 0.5, 0.6), spread=s); show("spread $%.2f" % s, r, d)
r, d = run(tp=(0.4, 0.5, 0.6), spread=0.02, comm=7.0); show("raw: spread $0.02 + $7/lot commission", r, d)
print("\n==== 7. Only the 15-minute trend side (buy-stops in up-trend, sell-stops in down-trend) ====")
for sl in (0.0, 3.0):
    r, d = run(tp=(0.4, 0.5, 0.6), sl=sl, trend=1); show("trend side only, stop %s" % ("NONE" if sl == 0 else "$%.0f" % sl), r, d)
print("\n==== 8. Start $500 / $5000 (your design, no stop) ====")
for st in (500.0,):
    r, d = run(tp=(0.4, 0.5, 0.6), start=st); show("start $%.0f" % st, r, d, st)
