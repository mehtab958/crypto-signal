//+------------------------------------------------------------------+
//| Candle5 BTC  v7.0  - Bitcoin, real or demo, cent-account ready   |
//| Candle5 v6 for Bitcoin with all the strategy families in it:     |
//|   - Classic v6 entries (pullback, engulfing, FVG, EMA cross ...) |
//|   - SMC: order block, CHoCH, IDM (inducement sweep)              |
//|   - MMC: Asian range (00-06 UTC) sweep and reclaim               |
//|   - VSA: no supply/demand, stopping volume, upthrust/spring, test|
//|   - Raja Banks Malaysian SnR: fresh A/V level rejection, RBS/SBR |
//|   - SMC + VSA confirmation                                       |
//| Every family was tested on 6 months of Bitcoin 1-minute prices.  |
//| ON by default: classic, SMC and Raja Banks (their BTC setups made |
//| money in 2 unseen months). MMC, VSA, SMC+VSA are in, but OFF:    |
//| they lost on Bitcoin. Test, all 5 default setups together, 0.5%  |
//| risk: about +17% in 6 months, worst dip about 15%.                |
//| Exit: the setup's own stop and target (ATR based).               |
//| Lots: risk % of balance per signal (works on cent accounts:      |
//| the size comes from the symbol's own tick value).                |
//| No martingale, no recovery, no doubling. One basket at a time.   |
//| Daily loss limit and a max-drawdown stop protect the account.    |
//+------------------------------------------------------------------+
#property copyright "Candle5 BTC"
#property version   "7.00"
#property description "Bitcoin: classic v6, SMC, MMC, VSA and Raja Banks SnR setups tested on 6 months of BTC."
#property description "Risk-based lots (cent-account ready), setup stop/target, daily loss limit and max-drawdown stop. No martingale."

#include <Trade\Trade.mqh>

enum ENUM_LOTMODE
  {
   LOTS_RISK  = 0, // Risk % of balance per signal (recommended)
   LOTS_FIXED = 1  // Fixed lots per trade
  };

input group "Strategies (Bitcoin-tested settings, 6 months of BTC)"
input bool      InpClassic      = true;        // Classic v6: 15m stochastic (trend), 15m EMA cross, 15m pullback (made money)
input bool      InpSmc          = true;        // SMC: 15m order block with trend, London+NY hours (made money)
input bool      InpRajaBanks    = true;        // Raja Banks SnR: 15m RBS/SBR level retest with trend, London+NY (made money)
input bool      InpMmc          = false;       // MMC: 15m Asian range sweep (LOST on BTC: 0 of 36 settings made money)
input bool      InpVsa          = false;       // VSA: 15m upthrust/spring with trend (only 13 of 270 settings made money)
input bool      InpSmcVsa       = false;       // SMC + VSA: 15m order block on a low-volume tap (lost in the last 2 months)
input string    InpExtra        = "";          // More setups: minutes,strategy,trend,LNhours,stopATR,target;...

input group "Trade size"
input ENUM_LOTMODE InpLotMode   = LOTS_RISK;   // How to size trades
input double    InpRiskPct      = 0.5;         // Risk per signal, % of balance (all trades together, at the stop)
input int       InpTrades       = 3;           // Trades per signal
input double    InpLots         = 0.01;        // Fixed lots per trade (only when "Fixed lots" is chosen)

input group "Exit"
input double    InpRR           = 0.0;         // Risk:reward, target = this x stop. 0 = each setup's tested target (recommended)
input double    InpStopAtr      = 0.0;         // Stop in ATR for every setup. 0 = each setup's tested stop (recommended)
input int       InpMaxHoldMin   = 1440;        // Close the basket after (minutes)

input group "Safety"
input bool      InpAllowReal    = true;        // Allow a REAL account (you asked for real; switch off for demo only)
input double    InpDailyLossPct = 5.0;         // No new baskets today after losing this % of the day's balance (0 = off)
input double    InpMaxDdPct     = 20.0;        // Stop new baskets if equity falls this % below its highest since start (0 = off)
input double    InpMaxSpreadPct = 35.0;        // Skip a signal if the spread is above this % of the stop
input long      InpMagic        = 727272;      // Magic number

string KNOWN[30] = {"pullback","sweep","pinbar","engulf","bb","cross","snr","fvg","retest","macd","stoch","volclimax","volbreak",
                    "smc_ob","smc_choch","smc_idm","mmc_asia","vsa_ndns","vsa_sv","vsa_utsp","vsa_test",
                    "msnr_rej","msnr_rej2","msnr_rbs","ob+vsa","ob+lowvol","ob+highvol","choch+vsa","all+vsa","mmc+vsa"};

CTrade   trade;
int      nS = 0;
string   sStrat[], sId[];
int      sTf[];
bool     sTrend[], sHours[], sTested[];
double   sStop[], sTgt[];
int      nP = 0;
int      pTf[];
datetime pLast[];
double   O[], H[], L[], C[], V[], E9[], E21[], E50[], R7[], R14[], BBU[], BBL[], MAC[], SIG[], KK[], DD[];
datetime TT[];
bool     g_smcReady = false;
int      g_sOb = 0, g_sChoch = 0, g_sIdm = 0, g_sMmc = 0;
int      I = 0;
double   ATRV = 0;
datetime FeedClose = 0;
int      g_won = 0, g_lost = 0;
double   g_net = 0;
int      g_day = -1;
double   g_dayStart = 0;
double   g_peak = 0;
bool     g_ddStop = false;
string   g_last = "waiting for the first signal";
string   g_openId = "";
datetime g_basketOpenTime = 0;
bool     g_hadBasket = false;

ENUM_TIMEFRAMES Tf(int m)
  {
   if(m == 1) return PERIOD_M1;
   if(m == 3) return PERIOD_M3;
   if(m == 5) return PERIOD_M5;
   return PERIOD_M15;
  }

void AddSetup(int m, string strat, bool trend, bool hours, double stop, double tgt, bool tested)
  {
   ArrayResize(sStrat, nS + 1); ArrayResize(sId, nS + 1); ArrayResize(sTf, nS + 1); ArrayResize(sTrend, nS + 1);
   ArrayResize(sHours, nS + 1); ArrayResize(sTested, nS + 1); ArrayResize(sStop, nS + 1); ArrayResize(sTgt, nS + 1);
   sStrat[nS] = strat; sTf[nS] = m; sTrend[nS] = trend; sHours[nS] = hours; sStop[nS] = stop; sTgt[nS] = tgt; sTested[nS] = tested;
   sId[nS] = StringFormat("C5B m%d %s%s%s", m, strat, trend ? " T" : "", hours ? " LN" : "");
   int pi = -1;
   for(int k = 0; k < nP; k++) if(pTf[k] == m) pi = k;
   if(pi < 0) { ArrayResize(pTf, nP + 1); ArrayResize(pLast, nP + 1); pTf[nP] = m; pLast[nP] = 0; nP++; }
   nS++;
  }

// Bitcoin setups from the 6-month test (minutes, strategy, 15m+1h trend filter, London+NY hours only, stop ATR, target x stop)
void Fam(bool on, int m, string strat, bool trend, bool hours, double stop, double tgt, bool proven)
  {
   if(on) AddSetup(m, strat, trend, hours, stop, tgt, proven);
  }

void AddTestedSetups()
  {
   // chosen on Jun-Oct, then made money in the unseen Oct-Dec months
   Fam(InpClassic,   15, "stoch",     true,  false, 2.0, 2.0, true);
   Fam(InpClassic,   15, "cross",     false, false, 2.0, 1.0, true);
   Fam(InpRajaBanks, 15, "msnr_rbs",  true,  true,  1.0, 1.5, true);
   Fam(InpSmc,       15, "smc_ob",    true,  true,  2.0, 1.0, true);
   Fam(InpClassic,   15, "pullback",  false, false, 2.0, 2.0, true);
   // best settings found for these families, but they did not hold up: off by default
   Fam(InpMmc,       15, "mmc_asia",  false, false, 2.0, 1.5, false);
   Fam(InpVsa,       15, "vsa_utsp",  true,  false, 2.0, 2.0, false);
   Fam(InpSmcVsa,    15, "ob+lowvol", true,  true,  2.0, 1.0, false);
  }

int OnInit()
  {
   if(AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !InpAllowReal)
     {
      Print("Candle5 BTC: REAL account and 'Allow a REAL account' is off. Not trading.");
      Alert("Candle5 BTC: REAL account and 'Allow a REAL account' is off.");
      return INIT_FAILED;
     }
   if(StringFind(_Symbol, "BTC") < 0 && StringFind(_Symbol, "XBT") < 0)
      Alert("Candle5 BTC: this chart is ", _Symbol, ". The setups were tested on Bitcoin; put the bot on a BTC chart (e.g. BTCUSDc).");
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("Candle5 BTC WARNING: not a hedging account, the trades will merge into one position.");
   AddTestedSetups();
   string parts[];
   int n = StringSplit(InpExtra, ';', parts);
   for(int i = 0; i < n; i++)
     {
      string p = parts[i]; StringTrimLeft(p); StringTrimRight(p);
      if(StringLen(p) == 0) continue;
      string f[];
      if(StringSplit(p, ',', f) != 6) { Print("Candle5 BTC: bad extra setup '", p, "' (needs 6 fields)"); continue; }
      bool known = false;
      for(int k = 0; k < 30; k++) if(KNOWN[k] == f[1]) known = true;
      int m = (int)StringToInteger(f[0]);
      if(!known || (m != 1 && m != 3 && m != 5 && m != 15)) { Print("Candle5 BTC: bad extra setup '", p, "'"); continue; }
      AddSetup(m, f[1], f[2] == "1", f[3] == "1", StringToDouble(f[4]), StringToDouble(f[5]), false);
     }
   if(nS == 0) { Print("Candle5 BTC: no setups are on."); Alert("Candle5 BTC: no setups are on (switch on a strategy family)."); return INIT_PARAMETERS_INCORRECT; }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(500);
   g_peak = AccountInfoDouble(ACCOUNT_EQUITY);
   EventSetTimer(1);
   string list = "";
   for(int s = 0; s < nS; s++) list += (s > 0 ? ", " : "") + sId[s];
   Print("Candle5 BTC v7.0 started on ", _Symbol, " (", AccountInfoString(ACCOUNT_CURRENCY), ", ",
         AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL ? "REAL" : "demo", "): ", nS, " setups: ", list);
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason) { EventKillTimer(); Comment(""); }

int StepDigits(double step) { int d = 0; while(d < 8 && MathAbs(step * MathPow(10, d) - MathRound(step * MathPow(10, d))) > 1e-7) d++; return d; }

double NormLots(double lots)
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   double v = MathFloor(lots / step + 1e-9) * step;
   if(v < mn) v = mn;
   if(mx > 0 && v > mx) v = mx;
   return NormalizeDouble(v, StepDigits(step));
  }

// money (account currency) for a 1.0 price move on 1 lot
double ValuePerPrice()
  {
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tv <= 0) tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   return ts > 0 ? tv / ts : 0;
  }

int Basket(double &profit, datetime &first)
  {
   int n = 0; profit = 0; first = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      profit += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      datetime ot = (datetime)PositionGetInteger(POSITION_TIME);
      if(first == 0 || ot < first) first = ot;
      n++;
     }
   return n;
  }

void CloseAll(string why)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol) trade.PositionClose(t);
     }
   Print("Candle5 BTC: ", why, ", closed the basket");
  }

void BasketClosed()
  {
   double total = 0;
   if(HistorySelect(TimeCurrent() - 7 * 86400, TimeCurrent() + 60))
      for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
        {
         ulong d = HistoryDealGetTicket(i);
         if(d == 0 || HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic) continue;
         if(HistoryDealGetInteger(d, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
         if((datetime)HistoryDealGetInteger(d, DEAL_TIME) < g_basketOpenTime) continue;
         total += HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_COMMISSION) + HistoryDealGetDouble(d, DEAL_SWAP);
        }
   g_net += total;
   if(total > 0) g_won++; else g_lost++;
   g_last = StringFormat("%s closed at %.2f", g_openId, total);
   Print("Candle5 BTC: basket ", g_openId, " result ", DoubleToString(total, 2));
  }

void OpenBasket(int s, int dir)
  {
   double stopDist = (InpStopAtr > 0 ? InpStopAtr : sStop[s]) * ATRV;
   double tgtMult = InpRR > 0 ? InpRR : sTgt[s];
   if(stopDist <= 0) return;
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0 || bid <= 0) return;
   if(ask - bid > stopDist * InpMaxSpreadPct / 100.0) { g_last = sId[s] + ": skipped, spread too wide"; Print("Candle5 BTC: ", g_last); return; }
   double eq = AccountInfoDouble(ACCOUNT_EQUITY), bal = AccountInfoDouble(ACCOUNT_BALANCE);
   if(InpDailyLossPct > 0 && g_dayStart > 0 && eq <= g_dayStart * (1 - InpDailyLossPct / 100.0))
     { g_last = sId[s] + ": skipped, daily loss limit"; return; }
   if(g_ddStop) { g_last = sId[s] + ": skipped, max drawdown stop"; return; }
   int trades = MathMax(1, InpTrades);
   double lots = NormLots(InpLots);
   if(InpLotMode == LOTS_RISK)
     {
      double vpp = ValuePerPrice();
      if(vpp <= 0) { g_last = "cannot read the symbol's tick value"; Print("Candle5 BTC: ", g_last); return; }
      double risk = bal * InpRiskPct / 100.0;
      double mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      double each = risk / (trades * stopDist * vpp);
      if(each < mn)
        {
         trades = (int)MathFloor(risk / (mn * stopDist * vpp));
         if(trades < 1)
           {
            double minRisk = mn * stopDist * vpp;
            if(minRisk > 2.0 * risk)
              {
               g_last = StringFormat("%s: skipped, the smallest lot would risk %.2f (%.1f%% of balance)", sId[s], minRisk, 100 * minRisk / bal);
               Print("Candle5 BTC: ", g_last); return;
              }
            trades = 1;
           }
         each = mn;
        }
      lots = NormLots(each);
     }
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double price = dir > 0 ? ask : bid;
   double sl = NormalizeDouble(price - dir * stopDist, digits);
   double tp = NormalizeDouble(price + dir * stopDist * tgtMult, digits);
   int ok = 0;
   for(int k = 0; k < trades; k++)
     {
      bool r = dir > 0 ? trade.Buy(lots, _Symbol, 0, sl, tp, sId[s]) : trade.Sell(lots, _Symbol, 0, sl, tp, sId[s]);
      uint rc = trade.ResultRetcode();
      if(r && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED)) ok++;
      else { Print("Candle5 BTC: order failed: ", rc, " ", trade.ResultRetcodeDescription()); break; }
     }
   if(ok > 0)
     {
      g_openId = sId[s]; g_basketOpenTime = TimeCurrent(); g_hadBasket = true;
      g_last = StringFormat("%s: %s %d x %s, stop %.2f away, target %.2f away", sId[s], dir > 0 ? "BUY" : "SELL", ok,
                            DoubleToString(lots, StepDigits(SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP))), stopDist, stopDist * tgtMult);
      Print("Candle5 BTC: ", g_last, sTested[s] ? "" : "  (setup that lost in the BTC test)");
     }
  }

void Manage()
  {
   double p; datetime first;
   int n = Basket(p, first);
   if(n == 0)
     {
      if(g_hadBasket) { g_hadBasket = false; BasketClosed(); }
      return;
     }
   if(InpMaxHoldMin > 0 && first > 0 && TimeCurrent() - first >= InpMaxHoldMin * 60) CloseAll("max hold time reached");
  }

void OnTick() { Manage(); }

void OnTimer()
  {
   int d = (int)(TimeGMT() / 86400);
   if(d != g_day) { g_day = d; g_dayStart = AccountInfoDouble(ACCOUNT_BALANCE); }
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   g_peak = MathMax(g_peak, eq);
   if(!g_ddStop && InpMaxDdPct > 0 && eq <= g_peak * (1 - InpMaxDdPct / 100.0))
     {
      g_ddStop = true;
      Print("Candle5 BTC: equity is ", DoubleToString(InpMaxDdPct, 0), "% below its highest. No new baskets until the bot is restarted.");
      Alert("Candle5 BTC: max drawdown stop reached. No new trades until you restart the bot.");
     }
   Manage();
   for(int p = 0; p < nP; p++)
     {
      datetime t0 = iTime(_Symbol, Tf(pTf[p]), 0);
      if(t0 == 0) continue;
      if(pLast[p] == 0) { pLast[p] = t0; continue; }
      if(t0 == pLast[p]) continue;
      if(!BuildFeed(_Symbol, Tf(pTf[p]))) continue;
      pLast[p] = t0;
      double pr; datetime fi;
      if(Basket(pr, fi) > 0) continue;                       // one basket at a time
      int trend = Trend(_Symbol, FeedClose);
      int off = (int)MathRound((double)(TimeCurrent() - TimeGMT()) / 1800.0) * 1800;
      MqlDateTime u; TimeToStruct(FeedClose - off, u);
      for(int s = 0; s < nS; s++)
        {
         if(sTf[s] != pTf[p]) continue;
         int dir = Signal(sStrat[s]);
         if(dir == 0) continue;
         if(sTrend[s] && trend != dir) continue;
         if(sHours[s] && !(u.hour >= 7 && u.hour < 17)) continue;
         OpenBasket(s, dir);
         break;
        }
     }
   double p; datetime first;
   int n = Basket(p, first);
   Comment("Candle5 BTC v7.0  ", _Symbol, "   ", AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL ? "REAL" : "demo",
           " account in ", AccountInfoString(ACCOUNT_CURRENCY), "   ", nS, " setups on\n",
           "Size: ", InpLotMode == LOTS_RISK ? StringFormat("risk %.1f%% of balance per signal, up to %d trades", InpRiskPct, InpTrades)
                                              : StringFormat("%d x %.2f lots", InpTrades, InpLots),
           "   daily loss limit ", DoubleToString(InpDailyLossPct, 0), "%", g_ddStop ? "   MAX DRAWDOWN STOP: restart the bot to trade again" : "", "\n",
           "Open basket: ", n > 0 ? StringFormat("%s, %d trades, %.2f", g_openId, n, p) : "none, waiting for a signal", "\n",
           "Last: ", g_last, "\n",
           "Since start: ", g_won, " baskets won, ", g_lost, " lost, net ", DoubleToString(g_net, 2), " ", AccountInfoString(ACCOUNT_CURRENCY));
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
