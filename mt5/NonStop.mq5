//+------------------------------------------------------------------+
//| NonStop.mq5 - MT5 Expert Advisor                                 |
//| Bitcoin 24/7 (+ gold if you add gold setups).                    |
//| Default setups: the 10 that held up in a 6-month test of 1,872   |
//| setups (13 strategies x 4 timeframes x filters x exits) on real  |
//| 1-minute prices, Jun-Nov 2026. All 13 strategies are built in;   |
//| the extra ones are OFF by default because they are UNTESTED.     |
//| Each signal opens a stack of identical trades and books profit   |
//| in stages. No bot is guaranteed to make money. Demo first.       |
//+------------------------------------------------------------------+
#property copyright "NonStop"
#property version   "1.00"
#property description "Runs the tested setups 24/7, stacks trades per signal and books profit in stages."
#property description "Needs a HEDGING account and 'Algo Trading' switched on. Test on demo first."

#include <Trade\Trade.mqh>

enum ENUM_BOOK
  {
   BOOK_FIXED      = 0, // Fixed stop and target (as tested)
   BOOK_BE         = 1, // Stop to break-even at the first target
   BOOK_HALF       = 2, // Close half at the first target, rest to break-even
   BOOK_HALF_TRAIL = 3, // Close half at the first target, trail the rest
   BOOK_THIRDS     = 4  // 1/3 at 1R, 1/3 at 2R, trail the last 1/3
  };

enum ENUM_EXTRA
  {
   EXTRA_NONE = 0, // None (only the tested setups)
   EXTRA_BTC  = 1, // All 13 strategies on Bitcoin m15 (UNTESTED)
   EXTRA_GOLD = 2, // All 13 strategies on gold m5 (UNTESTED)
   EXTRA_BOTH = 3  // Both (UNTESTED)
  };

input group "Markets"
input string     InpBtcSymbol    = "BTCUSD";  // Bitcoin symbol (Exness: BTCUSDm, cent: BTCUSDc)
input string     InpGoldSymbol   = "XAUUSD";  // Gold symbol (Exness: XAUUSDm, cent: XAUUSDc)
input bool       InpUseBtc       = true;      // Trade Bitcoin
input bool       InpUseGold      = true;      // Trade gold (when gold setups are on)

input group "Strategies"
input bool       InpUseTested    = true;      // Use the 10 tested Bitcoin setups
input ENUM_EXTRA InpExtraPreset  = EXTRA_NONE;// Add more strategies
input string     InpExtra        = "";        // Your own setups: market,minutes,strategy,trend,LNhours,stopATR,target;...

input group "Size"
input double     InpBtcLots      = 0.01;      // Bitcoin lots per trade
input double     InpGoldLots     = 0.01;      // Gold lots per trade
input int        InpStack        = 8;         // Trades per signal (stack)
input int        InpMaxSignals   = 10;        // Max open signals (all setups)

input group "Profit booking"
input ENUM_BOOK  InpBook         = BOOK_FIXED;// How to book profit
input double     InpFirstR       = 1.0;       // First target, in R (R = stop distance)
input double     InpTrailAtr     = 1.0;       // Trailing distance, in ATR

input group "Safety"
input int        InpMaxHoldMin   = 240;       // Close a signal after (minutes)
input double     InpMaxSpreadPct = 35.0;      // Skip if spread is above this % of the stop
input double     InpDailyLossPct = 10.0;      // Daily loss limit, % of balance (0 = off)
input long       InpMagic        = 261200;    // Magic number base (setup n uses base + n)

// market,minutes,strategy,trend filter(1/0),London+NY hours only(1/0),stop x ATR,target x stop
string TestedList()
  {
   return "btc,15,snr,0,1,2.0,2.0;btc,15,pullback,1,0,2.0,2.0;btc,15,bb,0,0,2.0,2.0;btc,15,pullback,0,0,2.0,2.0;" +
          "btc,15,snr,0,1,2.0,1.5;btc,15,pinbar,1,0,2.0,1.0;btc,15,sweep,1,0,1.5,1.5;btc,15,sweep,1,0,2.0,1.0;" +
          "btc,15,sweep,1,0,2.0,2.0;btc,15,sweep,1,0,2.0,1.5";
  }
string STRATS[13] = {"pullback","sweep","pinbar","engulf","bb","cross","snr","fvg","retest","macd","stoch","volclimax","volbreak"};

CTrade trade;

// setups
int      nS = 0;
string   sMkt[], sSym[], sStrat[], sId[];
int      sTf[], sPair[];
bool     sTrend[], sHours[], sTested[];
double   sStop[], sTgt[];
// symbol + timeframe pairs, for new-candle detection
int      nP = 0;
string   pSym[];
int      pTf[];
datetime pLast[];
// feed of the last closed candles
double   O[], H[], L[], C[], V[], E9[], E21[], E50[], R7[], R14[], BBU[], BBL[], MAC[], SIG[], KK[], DD[];
int      I = 0;
double   ATRV = 0;
datetime FeedClose = 0;
// day
int      g_day = -1;
double   g_dayStart = 0;
datetime g_lastStatus = 0;

//+------------------------------------------------------------------+
ENUM_TIMEFRAMES Tf(int m)
  {
   if(m == 1) return PERIOD_M1;
   if(m == 3) return PERIOD_M3;
   if(m == 5) return PERIOD_M5;
   return PERIOD_M15;
  }

string GV(int s, string k) { return "NS" + IntegerToString(InpMagic) + "_" + IntegerToString(s) + "_" + k; }

void AddSetups(string list, bool tested)
  {
   string parts[];
   int n = StringSplit(list, ';', parts);
   for(int i = 0; i < n; i++)
     {
      string p = parts[i];
      StringTrimLeft(p); StringTrimRight(p);
      if(StringLen(p) == 0) continue;
      string f[];
      if(StringSplit(p, ',', f) != 7) { Print("NonStop: bad setup '", p, "' (needs 7 fields)"); continue; }
      string mkt = f[0];
      StringToLower(mkt);
      string sym = (mkt == "btc") ? InpBtcSymbol : (mkt == "gold" ? InpGoldSymbol : "");
      if(sym == "") { Print("NonStop: unknown market in '", p, "' (use btc or gold)"); continue; }
      if((mkt == "btc" && !InpUseBtc) || (mkt == "gold" && !InpUseGold)) continue;
      if(!SymbolSelect(sym, true)) { Print("NonStop: symbol ", sym, " not found. Check the symbol name in the inputs. Setup off: ", p); continue; }
      bool known = false;
      for(int k = 0; k < 13; k++) if(STRATS[k] == f[2]) known = true;
      if(!known) { Print("NonStop: unknown strategy in '", p, "'"); continue; }
      int m = (int)StringToInteger(f[1]);
      if(m != 1 && m != 3 && m != 5 && m != 15) { Print("NonStop: minutes must be 1, 3, 5 or 15 in '", p, "'"); continue; }
      ArrayResize(sMkt, nS + 1); ArrayResize(sSym, nS + 1); ArrayResize(sStrat, nS + 1); ArrayResize(sId, nS + 1);
      ArrayResize(sTf, nS + 1); ArrayResize(sPair, nS + 1); ArrayResize(sTrend, nS + 1); ArrayResize(sHours, nS + 1);
      ArrayResize(sTested, nS + 1); ArrayResize(sStop, nS + 1); ArrayResize(sTgt, nS + 1);
      sMkt[nS] = mkt; sSym[nS] = sym; sStrat[nS] = f[2]; sTf[nS] = m;
      sTrend[nS] = (f[3] == "1"); sHours[nS] = (f[4] == "1");
      sStop[nS] = StringToDouble(f[5]); sTgt[nS] = StringToDouble(f[6]); sTested[nS] = tested;
      sId[nS] = StringFormat("NS%d %s m%d %s%s%s", nS, mkt, m, f[2], sTrend[nS] ? " T" : "", sHours[nS] ? " LN" : "");
      // pair
      int pi = -1;
      for(int k = 0; k < nP; k++) if(pSym[k] == sym && pTf[k] == m) pi = k;
      if(pi < 0)
        {
         ArrayResize(pSym, nP + 1); ArrayResize(pTf, nP + 1); ArrayResize(pLast, nP + 1);
         pSym[nP] = sym; pTf[nP] = m; pLast[nP] = 0; pi = nP; nP++;
        }
      sPair[nS] = pi;
      nS++;
     }
  }

int OnInit()
  {
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("NonStop WARNING: this is not a hedging account. Stacked trades will merge into one position; use a hedging account.");
   if(InpUseTested) AddSetups(TestedList(), true);
   string extra = "";
   for(int k = 0; k < 13; k++)
     {
      if(InpExtraPreset == EXTRA_BTC || InpExtraPreset == EXTRA_BOTH) extra += "btc,15," + STRATS[k] + ",1,0,2.0,1.5;";
      if(InpExtraPreset == EXTRA_GOLD || InpExtraPreset == EXTRA_BOTH) extra += "gold,5," + STRATS[k] + ",1,1,1.5,1.5;";
     }
   if(extra != "") AddSetups(extra, false);
   if(InpExtra != "") AddSetups(InpExtra, false);
   if(nS == 0) { Print("NonStop: no setups are on. Check the inputs."); return INIT_PARAMETERS_INCORRECT; }
   for(int s = 0; s < nS; s++)
      Print("NonStop setup ", sId[s], sTested[s] ? "" : "  (UNTESTED)", " stop ", DoubleToString(sStop[s], 1), " ATR, target ",
            DoubleToString(sTgt[s], 1), "x");
   Print("NonStop started: ", nS, " setups, stack ", InpStack, " trades per signal, booking mode ", EnumToString(InpBook),
         ", account ", (AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL ? "REAL" : "demo"));
   EventSetTimer(1);
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason) { EventKillTimer(); Comment(""); }

void OnTick() { }

//+------------------------------------------------------------------+
void OnTimer()
  {
   // new UTC day
   int d = (int)(TimeGMT() / 86400);
   if(d != g_day) { g_day = d; g_dayStart = AccountInfoDouble(ACCOUNT_BALANCE); }
   // new candles
   for(int p = 0; p < nP; p++)
     {
      datetime t0 = iTime(pSym[p], Tf(pTf[p]), 0);
      if(t0 == 0) continue;
      if(pLast[p] == 0) { pLast[p] = t0; continue; }   // don't trade the candle that was already closed at start
      if(t0 == pLast[p]) continue;
      if(!BuildFeed(pSym[p], Tf(pTf[p]))) continue;      // history not ready yet: try again next second
      pLast[p] = t0;
      int trend = Trend(pSym[p], FeedClose);
      int off = (int)MathRound((double)(TimeCurrent() - TimeGMT()) / 1800.0) * 1800;
      MqlDateTime u; TimeToStruct(FeedClose - off, u);
      for(int s = 0; s < nS; s++)
        {
         if(sPair[s] != p) continue;
         int dir = Signal(sStrat[s]);
         if(dir == 0) continue;
         if(sTrend[s] && trend != dir) continue;
         if(sHours[s] && !(u.hour >= 7 && u.hour < 17)) continue;
         OpenStack(s, dir);
        }
     }
   for(int s = 0; s < nS; s++) Manage(s);
   if(TimeCurrent() - g_lastStatus >= 5) { g_lastStatus = TimeCurrent(); Status(); }
  }

//+------------------------------------------------------------------+
//| orders                                                           |
//+------------------------------------------------------------------+
int Tickets(int s, ulong &tk[])
  {
   ArrayResize(tk, 0);
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic + s) continue;
      ArrayResize(tk, n + 1); tk[n++] = t;
     }
   return n;
  }

int OpenSignals()
  {
   int c = 0;
   ulong tk[];
   for(int s = 0; s < nS; s++) if(Tickets(s, tk) > 0) c++;
   return c;
  }

bool DailyBlocked()
  {
   if(InpDailyLossPct <= 0 || g_dayStart <= 0) return false;
   return AccountInfoDouble(ACCOUNT_EQUITY) <= g_dayStart * (1.0 - InpDailyLossPct / 100.0);
  }

double NormLots(string sym, double lots)
  {
   double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   double v = MathFloor(lots / step + 1e-9) * step;
   if(v < mn) v = mn;
   if(v > mx) v = mx;
   return NormalizeDouble(v, 2);
  }

void OpenStack(int s, int dir)
  {
   ulong tk[];
   if(Tickets(s, tk) > 0) return;                                   // one stack per setup at a time
   int open = OpenSignals();
   if(open >= InpMaxSignals) { Print(sId[s], ": skipped, ", open, " signals already open"); return; }
   if(DailyBlocked()) { Print(sId[s], ": skipped, daily loss limit reached"); return; }
   string sym = sSym[s];
   double stopDist = sStop[s] * ATRV;
   if(stopDist <= 0) return;
   double ask = SymbolInfoDouble(sym, SYMBOL_ASK), bid = SymbolInfoDouble(sym, SYMBOL_BID);
   if(ask <= 0 || bid <= 0) return;
   if(ask - bid > stopDist * InpMaxSpreadPct / 100.0)
     { Print(sId[s], ": skipped, spread ", DoubleToString(ask - bid, 2), " too wide for a stop of ", DoubleToString(stopDist, 2)); return; }
   int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double point = SymbolInfoDouble(sym, SYMBOL_POINT);
   long lvl = SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL);
   if(stopDist < lvl * point) { Print(sId[s], ": skipped, stop closer than the broker allows"); return; }
   double lots = NormLots(sym, sMkt[s] == "btc" ? InpBtcLots : InpGoldLots);
   double price = dir > 0 ? ask : bid;
   double sl = NormalizeDouble(price - dir * stopDist, digits);
   double tp = (InpBook == BOOK_THIRDS) ? 0.0 : NormalizeDouble(price + dir * stopDist * sTgt[s], digits);
   trade.SetExpertMagicNumber(InpMagic + s);
   trade.SetTypeFillingBySymbol(sym);
   trade.SetDeviationInPoints(50);
   int ok = 0;
   for(int k = 0; k < InpStack; k++)
     {
      bool r = dir > 0 ? trade.Buy(lots, sym, 0, sl, tp, sId[s]) : trade.Sell(lots, sym, 0, sl, tp, sId[s]);
      uint rc = trade.ResultRetcode();
      if(r && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED)) ok++;
      else { Print(sId[s], ": order ", k + 1, " of ", InpStack, " failed: ", rc, " ", trade.ResultRetcodeDescription()); break; }
     }
   if(ok > 0)
     {
      GlobalVariableSet(GV(s, "R"), stopDist);
      GlobalVariableSet(GV(s, "A"), ATRV);
      GlobalVariableSet(GV(s, "S"), 0);
      Print(sId[s], ": ", ok, " x ", dir > 0 ? "BUY " : "SELL ", DoubleToString(lots, 2), " lots (total ", DoubleToString(ok * lots, 2),
            "), stop ", DoubleToString(stopDist, 2), " away, target ", tp == 0 ? "none (trailing)" : DoubleToString(stopDist * sTgt[s], 2) + " away",
            sTested[s] ? "" : "  UNTESTED setup");
     }
  }

void MoveStops(int s, ulong &tk[], int n, double newSl, int dir, double minStep)
  {
   string sym = sSym[s];
   int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   newSl = NormalizeDouble(newSl, digits);
   for(int i = 0; i < n; i++)
     {
      if(!PositionSelectByTicket(tk[i])) continue;
      double cur = PositionGetDouble(POSITION_SL), tp = PositionGetDouble(POSITION_TP);
      if(cur != 0 && dir * (newSl - cur) <= minStep) continue;
      trade.SetExpertMagicNumber(InpMagic + s);
      trade.PositionModify(tk[i], newSl, tp);
     }
  }

void CloseFraction(int s, ulong &tk[], int n, double f)
  {
   if(n >= 2)
     {
      int m = (int)MathRound(n * f);
      if(m < 1) m = 1;
      if(m >= n) m = n - 1;
      for(int i = 0; i < m; i++) trade.PositionClose(tk[i]);
      Print(sId[s], ": booked profit on ", m, " of ", n, " trades");
      return;
     }
   if(n == 1 && PositionSelectByTicket(tk[0]))
     {
      string sym = sSym[s];
      double vol = PositionGetDouble(POSITION_VOLUME);
      double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
      if(step <= 0) step = 0.01;
      double part = MathFloor(vol * f / step + 1e-9) * step;
      if(part >= mn && vol - part >= mn - 1e-9)
        {
         trade.PositionClosePartial(tk[0], NormalizeDouble(part, 2));
         Print(sId[s], ": booked profit on ", DoubleToString(part, 2), " of ", DoubleToString(vol, 2), " lots");
        }
     }
  }

void Manage(int s)
  {
   ulong tk[];
   int n = Tickets(s, tk);
   if(n == 0)
     {
      if(GlobalVariableCheck(GV(s, "R"))) { GlobalVariableDel(GV(s, "R")); GlobalVariableDel(GV(s, "A")); GlobalVariableDel(GV(s, "S")); }
      return;
     }
   string sym = sSym[s];
   double sumV = 0, sumPV = 0;
   int dir = 0;
   datetime first = TimeCurrent();
   double firstSl = 0;
   for(int i = 0; i < n; i++)
     {
      if(!PositionSelectByTicket(tk[i])) continue;
      double v = PositionGetDouble(POSITION_VOLUME);
      sumV += v; sumPV += v * PositionGetDouble(POSITION_PRICE_OPEN);
      dir = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
      datetime ot = (datetime)PositionGetInteger(POSITION_TIME);
      if(ot < first) first = ot;
      firstSl = PositionGetDouble(POSITION_SL);
     }
   if(sumV <= 0) return;
   double entry = sumPV / sumV;
   // time exit
   if(TimeCurrent() - first >= InpMaxHoldMin * 60)
     {
      for(int i = 0; i < n; i++) trade.PositionClose(tk[i]);
      Print(sId[s], ": closed after ", InpMaxHoldMin, " minutes");
      return;
     }
   if(InpBook == BOOK_FIXED) return;
   double R = GlobalVariableCheck(GV(s, "R")) ? GlobalVariableGet(GV(s, "R")) : 0;
   if(R <= 0)
     {
      R = MathAbs(entry - firstSl);
      if(R <= 0) return;
      GlobalVariableSet(GV(s, "R"), R);
     }
   double atr = GlobalVariableCheck(GV(s, "A")) ? GlobalVariableGet(GV(s, "A")) : R;
   int stage = GlobalVariableCheck(GV(s, "S")) ? (int)GlobalVariableGet(GV(s, "S")) : 0;
   double price = dir > 0 ? SymbolInfoDouble(sym, SYMBOL_BID) : SymbolInfoDouble(sym, SYMBOL_ASK);
   if(price <= 0) return;
   double prof = dir * (price - entry);
   if(stage == 0 && prof >= InpFirstR * R)
     {
      if(InpBook == BOOK_HALF || InpBook == BOOK_HALF_TRAIL) CloseFraction(s, tk, n, 0.5);
      if(InpBook == BOOK_THIRDS) CloseFraction(s, tk, n, 1.0 / 3.0);
      n = Tickets(s, tk);
      MoveStops(s, tk, n, entry, dir, 0);
      stage = 1; GlobalVariableSet(GV(s, "S"), stage);
      Print(sId[s], ": first target reached, stop moved to break-even");
     }
   if(InpBook == BOOK_THIRDS && stage == 1 && prof >= 2.0 * InpFirstR * R)
     {
      n = Tickets(s, tk);
      CloseFraction(s, tk, n, 0.5);
      stage = 2; GlobalVariableSet(GV(s, "S"), stage);
     }
   if((InpBook == BOOK_HALF_TRAIL || InpBook == BOOK_THIRDS) && stage >= 1 && atr > 0)
     {
      n = Tickets(s, tk);
      MoveStops(s, tk, n, price - dir * InpTrailAtr * atr, dir, 0.05 * atr);
     }
  }

void Status()
  {
   string txt = "NonStop  |  " + IntegerToString(nS) + " setups  |  stack " + IntegerToString(InpStack) + "  |  " + EnumToString(InpBook) + "\n";
   double open = 0;
   int sig = 0, trades = 0;
   for(int s = 0; s < nS; s++)
     {
      ulong tk[];
      int n = Tickets(s, tk);
      if(n == 0) continue;
      sig++; trades += n;
      double p = 0;
      for(int i = 0; i < n; i++) if(PositionSelectByTicket(tk[i])) p += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      open += p;
      txt += sId[s] + ": " + IntegerToString(n) + " trades, " + DoubleToString(p, 2) + "\n";
     }
   txt += "Open: " + IntegerToString(sig) + " signals / " + IntegerToString(trades) + " trades, " + DoubleToString(open, 2);
   txt += "  |  today " + DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY) - g_dayStart, 2);
   if(DailyBlocked()) txt += "  |  DAILY LOSS LIMIT HIT: no new trades today";
   Comment(txt);
  }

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
   for(int x = 0; x < got; x++) { O[x] = r[x].open; H[x] = r[x].high; L[x] = r[x].low; C[x] = r[x].close; V[x] = (double)r[x].tick_volume; }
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
//| the 13 strategies, as tested                                     |
//+------------------------------------------------------------------+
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
