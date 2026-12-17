//+------------------------------------------------------------------+
//| GoldSniper v1.0  -  MT5 Expert Advisor for gold (XAUUSD)         |
//| Pin-point 1-minute entries, at most ONE trade per 5-minute candle |
//| (it may enter in any minute of the 5), small stop, 1:2 target.   |
//| Analysis before every trade: the 1-minute trigger must agree with|
//| the 15m + 1h EMA 50 trend and (default) London / New York hours. |
//| Lots come from the risk % and the small stop -> bigger lots.     |
//| Test (6 months of gold, 528 versions): no version held up; the   |
//| default (volume breakout) was the best: +9.7R, lost in the last  |
//| 2 months. Gold's spread (~$0.30) is large next to a ~$2 stop.    |
//| Demo first.                                                      |
//+------------------------------------------------------------------+
#property copyright "GoldSniper"
#property version   "1.00"
#property description "Gold: 1-minute pin-point entries with trend + session analysis, one trade per 5-minute candle, small stop, 1:2 target, lots from risk %."
#property description "Tested: best of 528 versions; not proven. Demo first."

#include <Trade\Trade.mqh>

input group "Triggers (1-minute candles)"
input bool   InpVolBreak  = true;    // Volume breakout (best in the test)
input bool   InpEngulf    = false;   // Engulfing candle
input bool   InpPinbar    = false;   // Pin bar (rejection wick)
input bool   InpSweep     = false;   // Liquidity sweep of a recent high / low
input bool   InpFvg       = false;   // Fair value gap
input bool   InpChoch     = false;   // SMC change of character
input bool   InpVsaSv     = false;   // VSA stopping volume
input bool   InpConfl     = false;   // Confluence: 2 or more triggers agree on the same candle

input group "Analysis filters"
input bool   InpTrend     = true;    // Only with the 15m + 1h EMA 50 trend
input bool   InpLondonNy  = true;    // Only 07:00-17:00 UTC (12:00-22:00 Pakistan)

input group "Exit"
input double InpStopAtr   = 1.5;     // Stop = this x ATR of 1-minute candles (small stop)
input double InpRR        = 2.0;     // Target = this x stop (1:2)
input int    InpMaxHoldMin = 10;     // Close the trade after this many minutes

input group "Lots"
input double InpRiskPct   = 2.0;     // Risk % of balance per trade (small stop -> bigger lot)
input double InpFixedLot  = 0.0;     // Fixed lot instead (0 = use risk %)
input double InpMaxLot    = 1.0;     // Never more than this

input group "Safety"
input double InpMaxSpread = 0.60;    // Skip if the spread is wider than this (price)
input double InpDailyLossPct = 0.0;  // No new trades today after losing this % (0 = off)
input long   InpMagic     = 919191;  // Magic number

// ---- engine feed (used by the strategy functions below)
double   O[], H[], L[], C[], V[], E9[], E21[], E50[], R7[], R14[], BBU[], BBL[], MAC[], SIG[], KK[], DD[];
datetime TT[];
bool     g_smcReady = false;
int      g_sOb = 0, g_sChoch = 0, g_sIdm = 0, g_sMmc = 0;
int      I = 0;
double   ATRV = 0;
datetime FeedClose = 0;

CTrade   trade;
datetime lastM1 = 0, used5 = 0;
string   g_status = "starting", lastAct = "-";
int      g_day = -1;
double   g_dayStart = 0;
int      wins = 0, losses = 0;
double   net = 0;

string CONF[20] = {"pullback","sweep","pinbar","engulf","bb","cross","snr","fvg","retest","macd","stoch","volclimax","volbreak",
                   "smc_ob","smc_choch","smc_idm","vsa_ndns","vsa_sv","vsa_utsp","vsa_test"};

int OnInit()
  {
   if(StringFind(_Symbol, "XAU") < 0 && StringFind(_Symbol, "GOLD") < 0)
      Alert("GoldSniper: this chart is ", _Symbol, ". It was tested on gold (XAUUSD).");
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(30);
   lastM1 = iTime(_Symbol, PERIOD_M1, 0);
   EventSetTimer(1);
   Print("GoldSniper started on ", _Symbol, ": stop ", InpStopAtr, " ATR(1m), target ", InpRR, "x, risk ", InpRiskPct, "%, max hold ", InpMaxHoldMin, " min");
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason) { EventKillTimer(); Comment(""); }

bool HasTrade(ulong &ticket, datetime &opened)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      ticket = t; opened = (datetime)PositionGetInteger(POSITION_TIME); return true;
     }
   return false;
  }

int StepDigits(double step) { int d = 0; while(d < 8 && MathAbs(step * MathPow(10, d) - MathRound(step * MathPow(10, d))) > 1e-7) d++; return d; }

double Lots(double sd)
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   double v;
   if(InpFixedLot > 0) v = InpFixedLot;
   else
     {
      double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
      double vpp = ts > 0 ? tv / ts : 0;
      v = (vpp > 0 && sd > 0) ? AccountInfoDouble(ACCOUNT_BALANCE) * InpRiskPct / 100.0 / (sd * vpp) : mn;
     }
   v = MathFloor(v / step + 1e-9) * step;
   v = MathMax(v, mn); v = MathMin(v, InpMaxLot); if(mx > 0) v = MathMin(v, mx);
   return NormalizeDouble(v, StepDigits(step));
  }

// which trigger fires on the last closed 1-minute candle (0 = none)
int Trigger(string &name)
  {
   if(InpVolBreak) { int s = Signal("volbreak");  if(s != 0) { name = "volume breakout"; return s; } }
   if(InpEngulf)   { int s = Signal("engulf");    if(s != 0) { name = "engulfing"; return s; } }
   if(InpPinbar)   { int s = Signal("pinbar");    if(s != 0) { name = "pin bar"; return s; } }
   if(InpSweep)    { int s = Signal("sweep");     if(s != 0) { name = "liquidity sweep"; return s; } }
   if(InpFvg)      { int s = Signal("fvg");       if(s != 0) { name = "fair value gap"; return s; } }
   if(InpChoch)    { int s = Signal("smc_choch"); if(s != 0) { name = "SMC CHoCH"; return s; } }
   if(InpVsaSv)    { int s = Signal("vsa_sv");    if(s != 0) { name = "VSA stopping volume"; return s; } }
   if(InpConfl)
     {
      int up = 0, dn = 0;
      for(int k = 0; k < 20; k++) { int s = Signal(CONF[k]); if(s > 0) up++; if(s < 0) dn++; }
      if(up >= 2 && dn == 0) { name = StringFormat("confluence %d", up); return 1; }
      if(dn >= 2 && up == 0) { name = StringFormat("confluence %d", dn); return -1; }
     }
   return 0;
  }

void OnTimer()
  {
   int d = (int)(TimeGMT() / 86400);
   if(d != g_day) { g_day = d; g_dayStart = AccountInfoDouble(ACCOUNT_BALANCE); }
   ulong tk; datetime opened;
   bool open = HasTrade(tk, opened);
   if(open && InpMaxHoldMin > 0 && TimeCurrent() - opened >= InpMaxHoldMin * 60)
     { trade.PositionClose(tk); lastAct = TimeToString(TimeCurrent(), TIME_MINUTES) + " closed: max hold time"; open = false; }

   datetime t1 = iTime(_Symbol, PERIOD_M1, 0);
   if(t1 != 0 && t1 != lastM1)
     {
      lastM1 = t1;
      datetime t5 = iTime(_Symbol, PERIOD_M5, 0);
      if(open) g_status = "trade open";
      else if(t5 == used5) g_status = "already traded this 5-minute candle";
      else if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED)) g_status = "NOT TRADING: Algo Trading is off";
      else if(InpDailyLossPct > 0 && AccountInfoDouble(ACCOUNT_EQUITY) <= g_dayStart * (1 - InpDailyLossPct / 100.0)) g_status = "daily loss limit reached";
      else if(BuildFeed(_Symbol, PERIOD_M1))
        {
         int off = (int)MathRound((double)(TimeCurrent() - TimeGMT()) / 1800.0) * 1800;
         MqlDateTime u; TimeToStruct(FeedClose - off, u);
         string name = "";
         int dir = Trigger(name);
         if(dir == 0) g_status = "analysing: no trigger on this minute";
         else if(InpLondonNy && !(u.hour >= 7 && u.hour < 17)) g_status = name + " ignored: outside London / New York hours";
         else if(InpTrend && Trend(_Symbol, FeedClose) != dir) g_status = name + " ignored: against the 15m + 1h trend";
         else
           {
            double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            double sd = InpStopAtr * ATRV;
            if(ask - bid > InpMaxSpread) g_status = StringFormat("%s skipped: spread %.2f", name, ask - bid);
            else if(sd <= 0) g_status = "ATR not ready";
            else
              {
               int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
               double e = dir > 0 ? ask : bid;
               double sl = NormalizeDouble(e - dir * sd, digits), tp = NormalizeDouble(e + dir * InpRR * sd, digits);
               double lots = Lots(sd);
               bool ok = dir > 0 ? trade.Buy(lots, _Symbol, 0, sl, tp, "GoldSniper " + name) : trade.Sell(lots, _Symbol, 0, sl, tp, "GoldSniper " + name);
               uint rc = trade.ResultRetcode();
               if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED || rc == TRADE_RETCODE_DONE_PARTIAL))
                 {
                  used5 = t5;
                  lastAct = StringFormat("%s %s %s %.2f lots at %.2f, stop %.2f, target %.2f", TimeToString(TimeCurrent(), TIME_MINUTES), dir > 0 ? "BUY" : "SELL", name, lots, e, sl, tp);
                  Print("GoldSniper: ", lastAct);
                  g_status = "trade open";
                 }
               else { lastAct = StringFormat("order REFUSED: %s (%d)", trade.ResultRetcodeDescription(), rc); Print("GoldSniper: ", lastAct); }
              }
           }
        }
     }
   // results of closed trades (last 7 days)
   static datetime lastStats = 0;
   if(TimeCurrent() - lastStats >= 10)
     {
      lastStats = TimeCurrent(); wins = 0; losses = 0; net = 0;
      if(HistorySelect(TimeCurrent() - 7 * 86400, TimeCurrent() + 60))
         for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
           {
            ulong dl = HistoryDealGetTicket(i);
            if(dl == 0 || HistoryDealGetInteger(dl, DEAL_MAGIC) != InpMagic || HistoryDealGetInteger(dl, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
            double m = HistoryDealGetDouble(dl, DEAL_PROFIT) + HistoryDealGetDouble(dl, DEAL_SWAP) + HistoryDealGetDouble(dl, DEAL_COMMISSION);
            net += m; if(m > 0) wins++; else losses++;
           }
     }
   Comment("GoldSniper  ", _Symbol, "   1-minute entries, one trade per 5-minute candle, 1:", DoubleToString(InpRR, 1), ", risk ", DoubleToString(InpRiskPct, 1), "%\n",
           "Status: ", g_status, "   spread ", DoubleToString(SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID), 2), "\n",
           "Last: ", lastAct, "\n",
           "Last 7 days: ", wins, " won, ", losses, " lost, net ", DoubleToString(net, 2));
  }

void OnTick() {}

//+------------------------------------------------------------------+
//| trend: last closed m15 and h1 candles vs their EMA 50            |
//+------------------------------------------------------------------+
int Side(string sym, ENUM_TIMEFRAMES tf, int mins, datetime t)
  {
   MqlRates r[];
   int got = CopyRates(sym, tf, 0, 470, r);
   if(got < 70) return 0;
   int idx = got - 1;
   while(idx >= 0 && r[idx].time + mins * 60 > t) idx--;
   if(idx < 60) return 0;
   int st = MathMax(0, idx - 400);
   double k = 2.0 / 51.0, e = r[st].close;
   for(int j = st + 1; j <= idx; j++) e = r[j].close * k + e * (1 - k);
   return r[idx].close > e ? 1 : -1;
  }

int Trend(string sym, datetime t)
  {
   int a = Side(sym, PERIOD_M15, 15, t), b = Side(sym, PERIOD_H1, 60, t);
   if(a == 1 && b == 1) return 1;
   if(a == -1 && b == -1) return -1;
   return 0;
  }

//+------------------------------------------------------------------+
//| indicators on the last 400 closed candles (same formulas as the test)
//+------------------------------------------------------------------+
void EmaArr(const double &v[], int n, double &o[])
  {
   int len = ArraySize(v); ArrayResize(o, len);
   double k = 2.0 / (n + 1), e = v[0];
   for(int x = 0; x < len; x++) { e = (x == 0) ? v[0] : v[x] * k + e * (1 - k); o[x] = e; }
  }

void SmaArr(const double &v[], int n, double &o[])
  {
   int len = ArraySize(v); ArrayResize(o, len);
   double s = 0;
   for(int x = 0; x < len; x++) { s += v[x]; if(x >= n) s -= v[x - n]; o[x] = s / MathMin(x + 1, n); }
  }

void RsiArr(const double &v[], int n, double &o[])
  {
   int len = ArraySize(v); ArrayResize(o, len);
   o[0] = 50; double g = 0, l = 0;
   for(int x = 1; x < len; x++)
     {
      double d = v[x] - v[x - 1], up = MathMax(d, 0), dn = MathMax(-d, 0);
      if(x <= n) { g += up / n; l += dn / n; }
      else { g = (g * (n - 1) + up) / n; l = (l * (n - 1) + dn) / n; }
      o[x] = x < n ? 50 : (l == 0 ? 100 : 100 - 100 / (1 + g / l));
     }
  }

bool BuildFeed(string sym, ENUM_TIMEFRAMES tf)
  {
   MqlRates r[];
   int got = CopyRates(sym, tf, 1, 400, r);      // closed candles, oldest first
   if(got < 130) return false;
   ArrayResize(O, got); ArrayResize(H, got); ArrayResize(L, got); ArrayResize(C, got); ArrayResize(V, got);
   ArrayResize(TT, got);
   for(int x = 0; x < got; x++) { O[x] = r[x].open; H[x] = r[x].high; L[x] = r[x].low; C[x] = r[x].close; V[x] = (double)r[x].tick_volume; TT[x] = r[x].time; }
   g_smcReady = false;
   I = got - 1;
   FeedClose = r[I].time + PeriodSeconds(tf);
   EmaArr(C, 9, E9); EmaArr(C, 21, E21); EmaArr(C, 50, E50);
   RsiArr(C, 7, R7); RsiArr(C, 14, R14);
   double mid[]; SmaArr(C, 20, mid);
   ArrayResize(BBU, got); ArrayResize(BBL, got);
   for(int x = 0; x < got; x++)
     {
      int s0 = MathMax(0, x - 19); double m = 0;
      for(int y = s0; y <= x; y++) m += C[y];
      m /= (x - s0 + 1);
      double v = 0;
      for(int y = s0; y <= x; y++) v += (C[y] - m) * (C[y] - m);
      double sd = MathSqrt(v / (x - s0 + 1));
      BBU[x] = mid[x] + 2 * sd; BBL[x] = mid[x] - 2 * sd;
     }
   double e12[], e26[];
   EmaArr(C, 12, e12); EmaArr(C, 26, e26);
   ArrayResize(MAC, got);
   for(int x = 0; x < got; x++) MAC[x] = e12[x] - e26[x];
   EmaArr(MAC, 9, SIG);
   double kraw[]; ArrayResize(kraw, got);
   for(int x = 0; x < got; x++)
     {
      int s0 = MathMax(0, x - 13); double hh = -DBL_MAX, ll = DBL_MAX;
      for(int y = s0; y <= x; y++) { hh = MathMax(hh, H[y]); ll = MathMin(ll, L[y]); }
      kraw[x] = (hh == ll) ? 50 : (C[x] - ll) / (hh - ll) * 100;
     }
   SmaArr(kraw, 3, KK); SmaArr(KK, 3, DD);
   double sum = 0; int cnt = 0;                     // ATR 14: simple average of true range
   for(int x = MathMax(1, I - 13); x <= I; x++)
     {
      double pc = C[x - 1];
      sum += MathMax(H[x] - L[x], MathMax(MathAbs(H[x] - pc), MathAbs(L[x] - pc))); cnt++;
     }
   ATRV = cnt > 0 ? sum / cnt : 0;
   return true;
  }

double Hh(int end, int n) { double m = -DBL_MAX; for(int x = end - n; x < end; x++) m = MathMax(m, H[x]); return m; }
double Ll(int end, int n) { double m = DBL_MAX;  for(int x = end - n; x < end; x++) m = MathMin(m, L[x]); return m; }
double Av(int end, int n) { double s = 0; for(int x = end - n; x < end; x++) s += V[x]; return s / n; }


//+------------------------------------------------------------------+
//| all strategies                                                   |
//+------------------------------------------------------------------+
int SmcPick(int which)
  {
   if(!g_smcReady) { SmcCompute(); g_smcReady = true; }
   if(which == 0) return g_sOb;
   if(which == 1) return g_sChoch;
   if(which == 2) return g_sIdm;
   if(which == 3) return g_sMmc;
   if(g_sIdm != 0) return g_sIdm;                    // "all": idm, choch, mmc, ob (same order as the test)
   if(g_sChoch != 0) return g_sChoch;
   if(g_sMmc != 0) return g_sMmc;
   return g_sOb;
  }

int Signal(string name)
  {
   if(name == "pullback")  return Pullback();
   if(name == "sweep")     return Sweep();
   if(name == "pinbar")    return Pinbar();
   if(name == "engulf")    return Engulf();
   if(name == "bb")        return Boll();
   if(name == "cross")     return Cross();
   if(name == "snr")       return Snr();
   if(name == "fvg")       return Fvg();
   if(name == "retest")    return Retest();
   if(name == "macd")      return Macd();
   if(name == "stoch")     return Stoch();
   if(name == "volclimax") return VolClimax();
   if(name == "volbreak")  return VolBreak();
   if(name == "vsa_ndns")  return VsaNdns(I);
   if(name == "vsa_sv")    return VsaSv(I);
   if(name == "vsa_utsp")  return VsaUtsp(I);
   if(name == "vsa_test")  return VsaTest(I);
   if(name == "msnr_rej")  return MsnrRej(1);
   if(name == "msnr_rej2") return MsnrRej(2);
   if(name == "msnr_rbs")  return MsnrRbs();
   if(name == "smc_ob")    return SmcPick(0);
   if(name == "smc_choch") return SmcPick(1);
   if(name == "smc_idm")   return SmcPick(2);
   if(name == "mmc_asia")  return SmcPick(3);
   int sg = 0;
   if(name == "ob+vsa" || name == "ob+lowvol" || name == "ob+highvol") sg = SmcPick(0);
   else if(name == "choch+vsa") sg = SmcPick(1);
   else if(name == "mmc+vsa")   sg = SmcPick(3);
   else if(name == "all+vsa")   sg = SmcPick(4);
   else return 0;
   if(sg == 0) return 0;
   if(name == "ob+lowvol")  return V[I] < Av(I, 20) ? sg : 0;
   if(name == "ob+highvol") return V[I] > 1.5 * Av(I, 20) ? sg : 0;
   return VsaAny(sg) ? sg : 0;
  }

//+------------------------------------------------------------------+
//| Raja Banks Malaysian SnR on the closing-price line               |
//| A-level = a close higher than the closes around it (resistance), |
//| V-level = lower (support). Fresh = no wick touched it since.     |
//+------------------------------------------------------------------+
int    lvJ[];
double lvP[];
bool   lvA[];

int Levels(int i, int look, int k)
  {
   int n = 0;
   ArrayResize(lvJ, 0); ArrayResize(lvP, 0); ArrayResize(lvA, 0);
   int lo = MathMax(k, i - look);
   for(int j = i - 2; j > lo; j--)
     {
      double c = C[j];
      bool left = true, right = true;
      for(int m = 1; m <= k; m++) { if(!(c > C[j - m])) left = false; if(j + m < i && !(c > C[j + m])) right = false; }
      bool isA = left && right, isV = false;
      if(!isA)
        {
         left = true; right = true;
         for(int m = 1; m <= k; m++) { if(!(c < C[j - m])) left = false; if(j + m < i && !(c < C[j + m])) right = false; }
         isV = left && right;
        }
      if(isA || isV)
        {
         ArrayResize(lvJ, n + 1); ArrayResize(lvP, n + 1); ArrayResize(lvA, n + 1);
         lvJ[n] = j; lvP[n] = c; lvA[n] = isA; n++;
        }
     }
   return n;
  }

bool Fresh(int j, int i, double lv, bool isA)
  {
   for(int m = j + 1; m < i; m++)
     {
      if(isA && H[m] >= lv) return false;
      if(!isA && L[m] <= lv) return false;
     }
   return true;
  }

int MsnrRej(int k)
  {
   int i = I, n = Levels(i, 100, k);
   for(int q = 0; q < n; q++)
     {
      double lv = lvP[q];
      if(lvA[q] && H[i] >= lv && C[i] < lv && C[i] < O[i] && Fresh(lvJ[q], i, lv, true)) return -1;
      if(!lvA[q] && L[i] <= lv && C[i] > lv && C[i] > O[i] && Fresh(lvJ[q], i, lv, false)) return 1;
     }
   return 0;
  }

int MsnrRbs()
  {
   int i = I, n = Levels(i, 100, 1);
   for(int q = 0; q < n; q++)
     {
      int j = lvJ[q]; double lv = lvP[q]; bool isA = lvA[q];
      int brk = -1;
      for(int m = j + 2; m < i; m++)
        {
         if(isA && C[m] > lv) { brk = m; break; }
         if(!isA && C[m] < lv) { brk = m; break; }
        }
      if(brk < 0 || i - brk > 30 || i - brk < 2) continue;
      bool clean = true;
      if(isA)
        {
         for(int m = brk + 1; m < i; m++) if(!(L[m] > lv)) { clean = false; break; }
         if(clean && L[i] <= lv && C[i] > lv && C[i] > O[i]) return 1;
        }
      else
        {
         for(int m = brk + 1; m < i; m++) if(!(H[m] < lv)) { clean = false; break; }
         if(clean && H[i] >= lv && C[i] < lv && C[i] < O[i]) return -1;
        }
     }
   return 0;
  }


int Pullback()
  {
   int i = I;
   double lo = MathMin(R7[i - 1], MathMin(R7[i - 2], R7[i - 3])), hi = MathMax(R7[i - 1], MathMax(R7[i - 2], R7[i - 3]));
   bool up = C[i] > E50[i] && E21[i] > E50[i], dn = C[i] < E50[i] && E21[i] < E50[i];
   if(up && lo < 35 && C[i] > O[i] && C[i] > E9[i] && R7[i] > R7[i - 1]) return 1;
   if(dn && hi > 65 && C[i] < O[i] && C[i] < E9[i] && R7[i] < R7[i - 1]) return -1;
   return 0;
  }

int Sweep()
  {
   int i = I; double hi = Hh(i, 20), lo = Ll(i, 20);
   if(L[i] < lo && C[i] > lo && C[i] > O[i]) return 1;
   if(H[i] > hi && C[i] < hi && C[i] < O[i]) return -1;
   return 0;
  }

int Pinbar()
  {
   int i = I; double o = O[i], h = H[i], l = L[i], c = C[i], body = MathAbs(c - o), full = h - l;
   if(full <= 0) return 0;
   double lw = MathMin(o, c) - l, uw = h - MathMax(o, c), hi = Hh(i, 20), lo = Ll(i, 20), near = (hi - lo) * 0.15;
   if(lw >= 2 * body && lw >= 0.6 * full && l <= lo + near) return 1;
   if(uw >= 2 * body && uw >= 0.6 * full && h >= hi - near) return -1;
   return 0;
  }

int Engulf()
  {
   int i = I, p = i - 1;
   if(C[p] < O[p] && C[i] > O[i] && C[i] >= O[p] && O[i] <= C[p] && C[i] > E50[i]) return 1;
   if(C[p] > O[p] && C[i] < O[i] && C[i] <= O[p] && O[i] >= C[p] && C[i] < E50[i]) return -1;
   return 0;
  }

int Boll()
  {
   int i = I;
   if(C[i - 1] < BBL[i - 1] && C[i] > BBL[i] && R14[i - 1] < 30) return 1;
   if(C[i - 1] > BBU[i - 1] && C[i] < BBU[i] && R14[i - 1] > 70) return -1;
   return 0;
  }

int Cross()
  {
   int i = I; double was = E9[i - 1] - E21[i - 1], now = E9[i] - E21[i];
   if(was <= 0 && now > 0 && C[i] > E50[i]) return 1;
   if(was >= 0 && now < 0 && C[i] < E50[i]) return -1;
   return 0;
  }

int Snr()
  {
   int i = I;
   for(int j = i - 4; j > i - 101; j--)
     {
      double lv = C[j];
      if(lv > C[j - 1] && lv > C[j - 2] && lv > C[j + 1] && lv > C[j + 2])
        {
         if(!(H[i] >= lv && C[i] < lv && C[i] < O[i])) continue;
         bool fresh = true;
         for(int m = j + 2; m < i; m++) if(!(H[m] < lv)) { fresh = false; break; }
         if(fresh) return -1;
        }
      else if(lv < C[j - 1] && lv < C[j - 2] && lv < C[j + 1] && lv < C[j + 2])
        {
         if(!(L[i] <= lv && C[i] > lv && C[i] > O[i])) continue;
         bool fresh = true;
         for(int m = j + 2; m < i; m++) if(!(L[m] > lv)) { fresh = false; break; }
         if(fresh) return 1;
        }
     }
   return 0;
  }

int Fvg()
  {
   int i = I;
   for(int a = i - 1; a > i - 13; a--)
     {
      if(L[a] > H[a - 2])
        {
         double top = L[a], bot = H[a - 2]; bool ok = true;
         for(int m = a + 1; m < i; m++) if(!(L[m] > top)) { ok = false; break; }
         if(ok && L[i] <= top && C[i] > bot && C[i] > O[i]) return 1;
        }
      else if(H[a] < L[a - 2])
        {
         double bot = H[a], top = L[a - 2]; bool ok = true;
         for(int m = a + 1; m < i; m++) if(!(H[m] < bot)) { ok = false; break; }
         if(ok && H[i] >= bot && C[i] < top && C[i] < O[i]) return -1;
        }
     }
   return 0;
  }

int Retest()
  {
   int i = I; double hi = Hh(i - 5, 20), lo = Ll(i - 5, 20);
   bool bu = false, bd = false;
   for(int j = i - 5; j < i; j++) { if(C[j] > hi) bu = true; if(C[j] < lo) bd = true; }
   if(bu && !bd && L[i] <= hi && C[i] > hi && C[i] > O[i]) return 1;
   if(bd && !bu && H[i] >= lo && C[i] < lo && C[i] < O[i]) return -1;
   return 0;
  }

int Macd()
  {
   int i = I; double was = MAC[i - 1] - SIG[i - 1], now = MAC[i] - SIG[i];
   if(was <= 0 && now > 0 && C[i] > E50[i]) return 1;
   if(was >= 0 && now < 0 && C[i] < E50[i]) return -1;
   return 0;
  }

int Stoch()
  {
   int i = I; double was = KK[i - 1] - DD[i - 1], now = KK[i] - DD[i];
   if(was <= 0 && now > 0 && KK[i - 1] < 20) return 1;
   if(was >= 0 && now < 0 && KK[i - 1] > 80) return -1;
   return 0;
  }

int VolClimax()
  {
   int i = I; double a = Av(i, 20), full = H[i] - L[i];
   if(a <= 0 || full <= 0 || V[i] < 2 * a) return 0;
   double lw = MathMin(O[i], C[i]) - L[i], uw = H[i] - MathMax(O[i], C[i]);
   if(lw >= 0.5 * full && L[i] <= Ll(i, 10)) return 1;
   if(uw >= 0.5 * full && H[i] >= Hh(i, 10)) return -1;
   return 0;
  }

int VolBreak()
  {
   int i = I; double a = Av(i, 20);
   if(a <= 0 || V[i] < 1.5 * a) return 0;
   if(C[i] > Hh(i, 20) && C[i] > O[i]) return 1;
   if(C[i] < Ll(i, 20) && C[i] < O[i]) return -1;
   return 0;
  }
//+------------------------------------------------------------------+

//+------------------------------------------------------------------+
//| VSA (spread = candle range, volume = tick volume, vs last 20)    |
//+------------------------------------------------------------------+
double AvSpread(int i, int n = 20) { double s = 0; for(int k = i - n; k < i; k++) s += H[k] - L[k]; return s / n; }
double ClosePos(int i) { double r = H[i] - L[i]; return r > 0 ? (C[i] - L[i]) / r : 0.5; }
double HhAt(int end, int n) { double m = -DBL_MAX; for(int x = end - n; x < end; x++) m = MathMax(m, H[x]); return m; }
double LlAt(int end, int n) { double m = DBL_MAX; for(int x = end - n; x < end; x++) m = MathMin(m, L[x]); return m; }

int VsaNdns(int i)
  {
   if(!(H[i] - L[i] < 0.7 * AvSpread(i) && V[i] < V[i - 1] && V[i] < V[i - 2])) return 0;
   if(C[i] < O[i] && C[i] > E50[i] && E21[i] > E50[i]) return 1;     // No Supply in an uptrend
   if(C[i] > O[i] && C[i] < E50[i] && E21[i] < E50[i]) return -1;    // No Demand in a downtrend
   return 0;
  }
int VsaSv(int i)
  {
   if(V[i] < 2.0 * Av(i, 20) || H[i] - L[i] < 1.2 * AvSpread(i)) return 0;
   double p = ClosePos(i);
   if(L[i] <= LlAt(i, 10) && p >= 0.5) return 1;                     // stopping volume
   if(H[i] >= HhAt(i, 10) && p <= 0.5) return -1;                    // buying climax
   return 0;
  }
int VsaUtsp(int i)
  {
   if(V[i] < 1.3 * Av(i, 20)) return 0;
   double p = ClosePos(i);
   if(H[i] > HhAt(i, 20) && p <= 1.0 / 3) return -1;                 // upthrust
   if(L[i] < LlAt(i, 20) && p >= 2.0 / 3) return 1;                  // spring
   return 0;
  }
int VsaTest(int i)
  {
   double mx = 0; for(int k = i - 10; k < i; k++) mx = MathMax(mx, V[k]);
   if(!(mx > 2.0 * Av(i - 10, 20))) return 0;
   if(!(H[i] - L[i] < 0.8 * AvSpread(i) && V[i] < V[i - 1] && V[i] < V[i - 2])) return 0;
   double p = ClosePos(i);
   if(L[i] < MathMin(L[i - 1], L[i - 2]) && p >= 0.5) return 1;
   if(H[i] > MathMax(H[i - 1], H[i - 2]) && p <= 0.5) return -1;
   return 0;
  }
bool VsaAny(int s)
  {
   for(int k = I; k >= I - 1; k--)
      if(VsaSv(k) == s || VsaUtsp(k) == s || VsaTest(k) == s || VsaNdns(k) == s) return true;
   return false;
  }

//+------------------------------------------------------------------+
//| SMC / IDM / MMC on the feed (same rules as the Python test)      |
//+------------------------------------------------------------------+
struct SmcZone
  {
   int    dir;
   double lo, hi;
   int    born;
   bool   choch, hasIdm, swept, done;
   double idm;
  };

void SmcCompute()
  {
   g_sOb = 0; g_sChoch = 0; g_sIdm = 0; g_sMmc = 0;
   int n = I + 1;
   if(n < 30) return;
   bool sh[], sl[];
   ArrayResize(sh, n); ArrayResize(sl, n);
   for(int j = 0; j < n; j++) { sh[j] = false; sl[j] = false; }
   for(int j = 2; j < n - 2; j++)
     {
      if(H[j] > MathMax(H[j - 1], H[j - 2]) && H[j] > MathMax(H[j + 1], H[j + 2])) sh[j] = true;
      if(L[j] < MathMin(L[j - 1], L[j - 2]) && L[j] < MathMin(L[j + 1], L[j + 2])) sl[j] = true;
     }
   SmcZone z[];
   int nz = 0;
   int lastSh = -1, lastSl = -1, trend = 0;
   bool shUsed = false, slUsed = false;
   for(int i = 4; i < n; i++)
     {
      int j = i - 2;
      if(j < n - 2 && sh[j]) { lastSh = j; shUsed = false; }
      if(j < n - 2 && sl[j]) { lastSl = j; slUsed = false; }
      for(int q = 0; q < nz; q++)
        {
         if(z[q].done) continue;
         if(!z[q].hasIdm && i - z[q].born >= 3 && j < n - 2)
           {
            if(z[q].dir > 0 && sl[j] && j > z[q].born) { z[q].idm = L[j]; z[q].hasIdm = true; }
            if(z[q].dir < 0 && sh[j] && j > z[q].born) { z[q].idm = H[j]; z[q].hasIdm = true; }
           }
         if(z[q].hasIdm && !z[q].swept)
            if((z[q].dir > 0 && L[i] < z[q].idm) || (z[q].dir < 0 && H[i] > z[q].idm)) z[q].swept = true;
        }
      for(int q = 0; q < nz; q++)
        {
         if(z[q].done || i <= z[q].born) continue;
         if(i - z[q].born > 150) { z[q].done = true; continue; }
         if(z[q].dir > 0)
           {
            if(C[i] < z[q].lo) { z[q].done = true; continue; }
            if(L[i] <= z[q].hi && C[i] > z[q].lo && C[i] > O[i])
              {
               if(i == I) { g_sOb = 1; if(z[q].choch) g_sChoch = 1; if(z[q].swept) g_sIdm = 1; }
               z[q].done = true;
              }
           }
         else
           {
            if(C[i] > z[q].hi) { z[q].done = true; continue; }
            if(H[i] >= z[q].lo && C[i] < z[q].hi && C[i] < O[i])
              {
               if(i == I) { g_sOb = -1; if(z[q].choch) g_sChoch = -1; if(z[q].swept) g_sIdm = -1; }
               z[q].done = true;
              }
           }
        }
      if(lastSh >= 0 && !shUsed && C[i] > H[lastSh])
        {
         shUsed = true; bool ch = trend < 0; trend = 1;
         int start = (lastSl >= 0 && lastSl < i) ? lastSl : MathMax(0, i - 20);
         int ob = -1;
         for(int m = i - 1; m >= start; m--) if(C[m] < O[m]) { ob = m; break; }
         if(ob >= 0)
           {
            ArrayResize(z, nz + 1);
            z[nz].dir = 1; z[nz].lo = L[ob]; z[nz].hi = H[ob]; z[nz].born = i; z[nz].choch = ch;
            z[nz].hasIdm = false; z[nz].swept = false; z[nz].done = false; z[nz].idm = 0; nz++;
           }
        }
      if(lastSl >= 0 && !slUsed && C[i] < L[lastSl])
        {
         slUsed = true; bool ch = trend > 0; trend = -1;
         int start = (lastSh >= 0 && lastSh < i) ? lastSh : MathMax(0, i - 20);
         int ob = -1;
         for(int m = i - 1; m >= start; m--) if(C[m] > O[m]) { ob = m; break; }
         if(ob >= 0)
           {
            ArrayResize(z, nz + 1);
            z[nz].dir = -1; z[nz].lo = L[ob]; z[nz].hi = H[ob]; z[nz].born = i; z[nz].choch = ch;
            z[nz].hasIdm = false; z[nz].swept = false; z[nz].done = false; z[nz].idm = 0; nz++;
           }
        }
     }
   // MMC: the Asian range (00-06 UTC) of the last candle's day, swept and reclaimed between 07 and 16 UTC
   int off = (int)MathRound((double)(TimeCurrent() - TimeGMT()) / 1800.0) * 1800;
   MqlDateTime ul; TimeToStruct(TT[I] - off, ul);
   if(ul.hour >= 7 && ul.hour < 16)
     {
      double ah = -DBL_MAX, al = DBL_MAX;
      bool usedS = false, usedB = false;
      for(int i = 0; i <= I; i++)
        {
         MqlDateTime u; TimeToStruct(TT[i] - off, u);
         if(u.year != ul.year || u.day_of_year != ul.day_of_year) continue;
         if(u.hour < 6) { ah = MathMax(ah, H[i]); al = MathMin(al, L[i]); continue; }
         if(u.hour < 7 || u.hour >= 16 || ah == -DBL_MAX) continue;
         int sg = 0;
         if(H[i] > ah && C[i] < ah && !usedS) { sg = -1; usedS = true; }
         else if(L[i] < al && C[i] > al && !usedB) { sg = 1; usedB = true; }
         if(i == I) g_sMmc = sg;
        }
     }
  }
//+------------------------------------------------------------------+
