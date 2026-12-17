//+------------------------------------------------------------------+
//| GoldEdge v1.0  -  MT5 Expert Advisor for gold (XAUUSD)           |
//| Three engines that each showed an edge on 6 months of real gold:  |
//|  A  5 tested setups (15m pullback, engulfing, fair value gap,     |
//|     SMC CHoCH, 5m EMA cross). Stop 2 ATR, break-even at +1R, then |
//|     a 1.5 ATR trailing stop on every tick.    Test: +115R          |
//|  B  Hourly trend: each hour 07-17 UTC, when the 15m and 1h trends  |
//|     agree. Stop 1.5 ATR(1h), target 1.5 x stop, max 3 open.       |
//|                                                Test: +50R          |
//|  C  US news straddle 60 s before 08:30 and 10:00 New York time:   |
//|     buy stop $3 above, sell stop $3 below, the other is cancelled.|
//|                                                Test: +30R          |
//| Every trade risks the same % of the balance (default 0.5%).       |
//| Test, all three at 0.5%: $1,000 -> $2,559 in 6 months, worst dip |
//| 16%, 7 of 7 months green, 70% of weeks, 57% of days.              |
//| Settings were picked on the same 6 months: expect less live.     |
//+------------------------------------------------------------------+
#property copyright "GoldEdge"
#property version   "1.00"
#property description "Gold: 3 engines (tested setups with trailing stop, hourly trend, US news straddle), every trade risks the same % of balance."
#property description "Test: $1,000 -> $2,559 in 6 months at 0.5% risk, worst dip 16%, 7 of 7 months green."

#include <Trade\Trade.mqh>

enum ENUM_GP_EXIT
  {
   GP_TRAIL      = 0, // Break-even at +1R, then trailing stop (best in the test)
   GP_FIXED      = 1, // Fixed target of each setup
   GP_TRAIL_HALF = 2  // Trailing stop, close half at +1R
  };
enum ENUM_GP_BENCH
  {
   BENCH_OFF  = 0, // Off
   BENCH_TAKE = 1, // Close all at the benchmark (quick profit)
   BENCH_LOCK = 2  // At the benchmark lock half of it and keep trailing
  };
enum ENUM_GP_LOTS
  {
   GP_LOT_STEP = 0, // 0.01, +0.01 for every X of balance
   GP_LOT_RISK = 1  // Risk % of balance per trade
  };

input group "Engine A: tested setups with trailing stop"
input bool   InpEngineA    = true;    // Engine A on
input bool   InpPullback   = true;    // 15m pullback to the EMA (London + New York hours)
input bool   InpEngulf     = true;    // 15m engulfing candle (London + New York hours)
input bool   InpFvg        = true;    // 15m fair value gap (with the 15m + 1h trend)
input bool   InpCross      = true;    // 5m EMA cross
input bool   InpChoch      = true;    // 15m SMC change of character (with the trend)

input group "Exit"
input ENUM_GP_EXIT InpExit = GP_TRAIL;       // Exit style
input double InpBeAtR      = 1.0;     // Move the stop to break-even at this many R in profit
input double InpTrailAtr   = 1.5;     // Then trail the stop this many ATR behind the best price
input double InpMaxR       = 6.0;     // Far target (R) for the trailing modes
input int    InpMaxHoldMin = 1440;    // Close a trade group after this many minutes

ENUM_GP_BENCH InpBench = BENCH_OFF;    // What to do at the benchmark (tested: $3-5 benchmark made about 0R, trailing +115R)
double InpBenchMin   = 3.0;     // Benchmark at least ($ per 0.01 lot)
double InpBenchMax   = 5.0;     // Benchmark at most ($ per 0.01 lot)
double InpBenchAtr   = 0.5;     // Benchmark = this x ATR (then kept between min and max)

input int    InpAdds       = 0;       // Extra trades at +1R, +2R (0 = off, as tested)

input group "Lots and risk (all engines)"
input ENUM_GP_LOTS InpLotMode = GP_LOT_RISK; // Lot size
input double InpBaseLot    = 0.01;    // Fixed lot (when lot size = fixed) and the defensive lot
input double InpStepMoney  = 0;       // Grow the lot for every this much balance (0 = always the lot above)
input double InpRiskPct    = 0.5;     // Risk % of balance per trade (all engines)
input double InpMinLotRisk = 2.0;     // Trade the smallest lot only if it risks at most this % (else skip)
input double InpMaxLot     = 1.0;     // Never more than this per trade

bool   InpOnlyProfit = false;   // Hold a losing trade until the total is in profit (tested: less profit)
bool   InpRecAverage = false;   // Add one recovery trade at the stop (tested: blew small accounts)
double InpEmergencyR = 3.0;     // Emergency stop (R) while holding for profit

input group "Engine B: hourly trend"
input bool   InpEngineB    = true;    // Engine B on
input double InpBStopAtr   = 1.5;     // Stop = this x ATR of 1-hour candles
input double InpBTp        = 1.5;     // Target = this x stop
input int    InpBMaxOpen   = 3;       // Max hourly trades open at once
input int    InpBHoldMin   = 240;     // Close an hourly trade after this many minutes

input group "Engine C: US news straddle (New York time, weekdays)"
input bool   InpEngineC    = true;    // Engine C on
input double InpCDist      = 3.0;     // Stop orders this far above / below the price ($)
input double InpCSl1       = 5.0;     // 08:30 NY: stop loss ($)
input double InpCSl2       = 2.0;     // 10:00 NY: stop loss ($)
input double InpCTp        = 3.0;     // Target = this x stop
input int    InpCExpireMin = 10;      // Cancel the orders if not hit within this many minutes
input int    InpCHoldMin   = 120;     // Close a news trade after this many minutes
input double InpCMaxSpread = 1.50;    // Skip the news if the spread is wider than this

input group "Safety"
bool   InpLearn      = false;   // Pause a setup that keeps losing (tested: lowered profit)
int    InpPauseHours = 48;      // Pause length
input double InpDefensiveDd = 20.0;   // Drawdown % from the top that switches to the smallest lot (0 = off)
input double InpDailyLossPct = 0.0;   // No new trades today after losing this % (0 = off)

bool   InpBasketMode  = false;  // ON = trade the basket INSTEAD of the tested setups
ENUM_TIMEFRAMES InpBasketTf = PERIOD_M5; // Basket candle (a new basket can start on each one)
double InpBasketTp    = 1.0;    // Close ALL at this total profit ($)
bool   InpScaleTp     = false;  // Grow the target with the lot size (off = always the amount above)
bool   InpCloseEach   = true;   // Each trade closes by itself at the target (off = all together)
int    InpPerCandle   = 3;      // Trades opened on every candle (when each trade closes by itself)
double InpAdvAtr      = 1.0;    // Price goes AGAINST the last trade by this x ATR: add a trade (averaging)
double InpFavAtr      = 0.5;    // Price goes WITH the last trade by this x ATR: add a trade (trend following)
int    InpMaxTrades   = 10;     // Max trades in the basket
double InpBasketStopPct = 15.0; // Emergency: close ALL when the basket loses this % of balance (0 = off)

input group "Execution"
input double InpMaxSpread  = 0.80;    // Skip a signal if the spread is wider than this (price)
input long   InpMagic      = 717171;  // Magic number (engine B uses +1, engine C +2)

// ---- 3-minute basket state
int      b_dir = 0;
double   b_last = 0, b_atr = 0;
datetime b_last3 = 0;

// ---- setups
string S_NAME[5]  = {"pullback", "engulf", "fvg", "cross", "smc_choch"};
int    S_TF[5]    = {15, 15, 15, 5, 15};
bool   S_TREND[5] = {false, false, true, false, true};
bool   S_HOURS[5] = {true, true, false, false, false};
double S_STOP[5]  = {2.0, 2.0, 2.0, 2.0, 2.0};
double S_TGT[5]   = {2.0, 1.0, 1.0, 2.0, 2.0};

// ---- engine feed (shared with the strategy functions below)
double   O[], H[], L[], C[], V[], E9[], E21[], E50[], R7[], R14[], BBU[], BBL[], MAC[], SIG[], KK[], DD[];
datetime TT[];
bool     g_smcReady = false;
int      g_sOb = 0, g_sChoch = 0, g_sIdm = 0, g_sMmc = 0;
int      I = 0;
double   ATRV = 0;
datetime FeedClose = 0;

// ---- trade group state (saved in terminal global variables -> survives restarts)
CTrade   trade;
int      g_dir = 0, g_setup = -1, g_adds = 0;
double   g_entry = 0, g_sd = 0, g_atr = 0, g_best = 0, g_tp = 0, g_lot0 = 0, g_sl = 0;
bool     g_be = false, g_rec = false, g_half = false, g_locked = false;
datetime g_open = 0;
datetime g_last5 = 0, g_last15 = 0;
double   g_peak = 0, g_dayStart = 0;
int      g_day = -1;
string   g_last = "waiting for the first signal";
// stats per setup
int      st_n[5], st_w[5];
double   st_r[5], st_ema[5];
datetime st_pause[5];

string GV(string k) { return "GE_" + IntegerToString(InpMagic) + "_" + k; }
void   GSet(string k, double v) { GlobalVariableSet(GV(k), v); }
double GGet(string k, double d) { return GlobalVariableCheck(GV(k)) ? GlobalVariableGet(GV(k)) : d; }

void SaveState()
  {
   GSet("dir", g_dir); GSet("setup", g_setup); GSet("adds", g_adds); GSet("entry", g_entry); GSet("sd", g_sd);
   GSet("atr", g_atr); GSet("best", g_best); GSet("tp", g_tp); GSet("lot0", g_lot0); GSet("sl", g_sl);
   GSet("be", g_be); GSet("rec", g_rec); GSet("half", g_half); GSet("locked", g_locked); GSet("open", (double)g_open);
  }

void LoadState()
  {
   g_dir = (int)GGet("dir", 0); g_setup = (int)GGet("setup", -1); g_adds = (int)GGet("adds", 0);
   g_entry = GGet("entry", 0); g_sd = GGet("sd", 0); g_atr = GGet("atr", 0); g_best = GGet("best", 0);
   g_tp = GGet("tp", 0); g_lot0 = GGet("lot0", 0); g_sl = GGet("sl", 0);
   g_be = GGet("be", 0) != 0; g_rec = GGet("rec", 0) != 0; g_half = GGet("half", 0) != 0; g_locked = GGet("locked", 0) != 0;
   g_open = (datetime)GGet("open", 0);
   for(int s = 0; s < 5; s++)
     {
      st_n[s] = (int)GGet("n" + IntegerToString(s), 0); st_w[s] = (int)GGet("w" + IntegerToString(s), 0);
      st_r[s] = GGet("r" + IntegerToString(s), 0); st_ema[s] = GGet("e" + IntegerToString(s), 0);
      st_pause[s] = (datetime)GGet("p" + IntegerToString(s), 0);
     }
  }

void SaveStats(int s)
  {
   GSet("n" + IntegerToString(s), st_n[s]); GSet("w" + IntegerToString(s), st_w[s]);
   GSet("r" + IntegerToString(s), st_r[s]); GSet("e" + IntegerToString(s), st_ema[s]); GSet("p" + IntegerToString(s), (double)st_pause[s]);
  }

bool SetupOn(int s)
  {
   if(s == 0) return InpPullback;
   if(s == 1) return InpEngulf;
   if(s == 2) return InpFvg;
   if(s == 3) return InpCross;
   return InpChoch;
  }

ENUM_TIMEFRAMES TfOf(int m) { return m == 5 ? PERIOD_M5 : PERIOD_M15; }

int OnInit()
  {
   if(StringFind(_Symbol, "XAU") < 0 && StringFind(_Symbol, "GOLD") < 0)
      Alert("GoldPro: this chart is ", _Symbol, ". The setups were tested on gold (XAUUSD).");
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("GoldPro WARNING: not a hedging account; extra entries will merge into one position.");
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(30);
   tradeB.SetExpertMagicNumber(MagicB()); tradeB.SetTypeFillingBySymbol(_Symbol); tradeB.SetDeviationInPoints(30);
   tradeC.SetExpertMagicNumber(MagicC()); tradeC.SetTypeFillingBySymbol(_Symbol); tradeC.SetDeviationInPoints(50);
   b_lastH1 = iTime(_Symbol, PERIOD_H1, 0);
   LoadState();
   if(InpBasketMode) { g_dir = 0; SaveState(); }
   else if(Count() > 0 && g_dir != 0) { g_last = "picked up the open trades from before the restart"; Print("GoldEdge: ", g_last); }
   else if(Count() > 0) AdoptUnknown();
   else if(g_dir != 0) { g_dir = 0; SaveState(); }
   g_peak = AccountInfoDouble(ACCOUNT_EQUITY);
   g_last5 = iTime(_Symbol, PERIOD_M5, 0); g_last15 = iTime(_Symbol, PERIOD_M15, 0);
   EventSetTimer(1);
   Print("GoldEdge started on ", _Symbol, ": exit ", EnumToString(InpExit), ", benchmark ", EnumToString(InpBench), ", adds ", InpAdds,
         ", lots ", EnumToString(InpLotMode), InpOnlyProfit ? ", ONLY CLOSE IN PROFIT on" : "");
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason) { EventKillTimer(); Comment(""); }

int Count()
  {
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol) c++;
     }
   return c;
  }

// trades of this bot found without saved state (e.g. global variables deleted): manage them with a fresh state
void AdoptUnknown()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      g_dir = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
      g_entry = PositionGetDouble(POSITION_PRICE_OPEN); g_lot0 = PositionGetDouble(POSITION_VOLUME);
      g_sl = PositionGetDouble(POSITION_SL); g_tp = PositionGetDouble(POSITION_TP);
      g_sd = g_sl > 0 ? MathAbs(g_entry - g_sl) : 10.0; g_atr = g_sd / 2; g_best = g_entry; g_open = (datetime)PositionGetInteger(POSITION_TIME);
      g_setup = 0; g_be = (g_dir > 0 && g_sl >= g_entry) || (g_dir < 0 && g_sl > 0 && g_sl <= g_entry);
     }
   SaveState();
   g_last = "adopted open trades without saved state";
   Print("GoldEdge: ", g_last);
  }

double Vpp()   // money per 1.0 price move per 1 lot
  {
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   return ts > 0 ? tv / ts : 0;
  }

int StepDigits(double step) { int d = 0; while(d < 8 && MathAbs(step * MathPow(10, d) - MathRound(step * MathPow(10, d))) > 1e-7) d++; return d; }

double Norm(double lots)
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   double v = MathFloor(lots / step + 1e-9) * step;
   v = MathMax(v, mn); if(mx > 0) v = MathMin(v, mx);
   v = MathMin(v, MathMax(mn, InpMaxLot));
   return NormalizeDouble(v, StepDigits(step));
  }

bool Defensive() { return InpDefensiveDd > 0 && AccountInfoDouble(ACCOUNT_EQUITY) < g_peak * (1 - InpDefensiveDd / 100.0); }

double LotSize(double sd)
  {
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   if(Defensive()) return Norm(InpBaseLot);
   if(InpLotMode == GP_LOT_RISK)
     {
      double v = Vpp();
      if(v <= 0 || sd <= 0) return Norm(InpBaseLot);
      double want = bal * InpRiskPct / 100.0 / (sd * v);
      double mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      if(want < mn && mn * sd * v > bal * InpMinLotRisk / 100.0) return 0;     // even the smallest lot is too big
      return Norm(want);
     }
   double k = InpStepMoney > 0 ? MathMax(1.0, MathFloor(bal / InpStepMoney)) : 1.0;
   return Norm(InpBaseLot * k);
  }

bool Send(int dir, double lots, double sl, double tp, string cmt)
  {
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   for(int tryN = 0; tryN < 3; tryN++)
     {
      bool ok = dir > 0 ? trade.Buy(lots, _Symbol, 0, NormalizeDouble(sl, digits), NormalizeDouble(tp, digits), cmt)
                        : trade.Sell(lots, _Symbol, 0, NormalizeDouble(sl, digits), NormalizeDouble(tp, digits), cmt);
      uint rc = trade.ResultRetcode();
      if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED)) return true;
      Print("GoldEdge: order refused (", rc, " ", trade.ResultRetcodeDescription(), "), try ", tryN + 1);
      if(rc != TRADE_RETCODE_REQUOTE && rc != TRADE_RETCODE_PRICE_CHANGED && rc != TRADE_RETCODE_PRICE_OFF && rc != TRADE_RETCODE_TIMEOUT) break;
      Sleep(300);
     }
   g_last = StringFormat("%s refused: %s", cmt, trade.ResultRetcodeDescription());
   return false;
  }

void ModifyAll(double sl)
  {
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   sl = NormalizeDouble(sl, digits);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      double cur = PositionGetDouble(POSITION_SL);
      bool tighter = cur == 0 || (g_dir > 0 ? sl > cur : sl < cur);
      if(tighter) trade.PositionModify(t, sl, PositionGetDouble(POSITION_TP));
     }
   g_sl = sl;
  }

void CloseAll(string why)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol) trade.PositionClose(t);
     }
   g_last = StringFormat("%s: closed all", why);
   Print("GoldEdge: ", g_last);
  }

double OpenProfit(double &lots)
  {
   double p = 0; lots = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      p += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      lots += PositionGetDouble(POSITION_VOLUME);
     }
   return p;
  }

// a trade group just finished: book its result for the stats / learning
void GroupClosed()
  {
   double net = 0;
   if(HistorySelect(g_open - 60, TimeCurrent() + 60))
      for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
        {
         ulong d = HistoryDealGetTicket(i);
         if(d == 0 || HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic || HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol) continue;
         if((datetime)HistoryDealGetInteger(d, DEAL_TIME) < g_open) continue;
         net += HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_COMMISSION) + HistoryDealGetDouble(d, DEAL_SWAP);
        }
   double risk = g_sd * g_lot0 * Vpp();
   double r = risk > 0 ? net / risk : 0;
   int s = g_setup;
   if(s >= 0 && s < 5)
     {
      st_n[s]++; if(net > 0) st_w[s]++; st_r[s] += r;
      st_ema[s] = st_n[s] == 1 ? r : 0.9 * st_ema[s] + 0.1 * r;
      if(InpLearn && st_n[s] >= 10 && st_ema[s] < -0.3)
        {
         st_pause[s] = TimeCurrent() + InpPauseHours * 3600; st_ema[s] = 0;
         Print("GoldPro learning: ", S_NAME[s], " keeps losing, paused for ", InpPauseHours, " h");
        }
      SaveStats(s);
     }
   g_last = StringFormat("%s trade closed: %s%.2f (%.1fR)", s >= 0 && s < 5 ? S_NAME[s] : "?", net >= 0 ? "+" : "", net, r);
   Print("GoldEdge: ", g_last);
   g_dir = 0; g_adds = 0; g_be = false; g_rec = false; g_half = false; g_locked = false;
   SaveState();
  }

// ---- every tick: break-even, benchmark, trailing, extra entries, hold-for-profit
void Manage()
  {
   if(g_dir == 0) return;
   int n = Count();
   if(n == 0) { GroupClosed(); return; }
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double px = g_dir > 0 ? bid : ask;
   double lots;
   double prof = OpenProfit(lots);

   if(g_rec)                                     // holding a losing group until the total is in profit
     {
      if(prof > 0) { CloseAll(StringFormat("back in profit %.2f", prof)); }
      return;
     }
   if(g_dir > 0) g_best = MathMax(g_best, px); else g_best = (g_best == 0 ? px : MathMin(g_best, px));
   double gain = (g_best - g_entry) * g_dir;

   if(InpExit != GP_FIXED)
     {
      if(!g_be && gain >= InpBeAtR * g_sd)
        {
         g_be = true; ModifyAll(g_entry + g_dir * 0.05 * g_sd);
         g_last = "break-even: this trade group can no longer lose";
        }
      if(InpBench != BENCH_OFF && !g_locked)
        {
         double bm = MathMin(InpBenchMax, MathMax(InpBenchMin, InpBenchAtr * g_atr));   // $ per 0.01 lot = price move per oz
         double perLotPrice = bm;                                                      // gold: $1 move x 0.01 lot = $1
         if(gain >= perLotPrice)
           {
            if(InpBench == BENCH_TAKE) { CloseAll(StringFormat("benchmark %.2f reached", bm)); return; }
            g_locked = true; g_be = true; ModifyAll(g_entry + g_dir * 0.5 * perLotPrice);
            g_last = StringFormat("benchmark %.2f reached: half locked, trailing for more", bm);
           }
        }
      if(InpExit == GP_TRAIL_HALF && !g_half && gain >= g_sd)
        {
         for(int i = PositionsTotal() - 1; i >= 0; i--)
           {
            ulong t = PositionGetTicket(i);
            if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
            double v = Norm(PositionGetDouble(POSITION_VOLUME) / 2);
            if(v < PositionGetDouble(POSITION_VOLUME)) trade.PositionClosePartial(t, v);
            break;
           }
         g_half = true;
        }
      if(g_be)
        {
         double ts = g_best - g_dir * InpTrailAtr * g_atr;
         bool tighter = g_dir > 0 ? ts > g_sl + 0.02 * g_sd : ts < g_sl - 0.02 * g_sd;
         if(tighter) ModifyAll(ts);
        }
      // confirmed extra entries at +1R, +2R ...
      while(g_adds < InpAdds && gain >= (g_adds + 1) * g_sd && n < 10)
        {
         if(ask - bid > InpMaxSpread) break;
         if(!Send(g_dir, g_lot0, g_sl, g_tp, StringFormat("GoldPro add %d", g_adds + 1))) break;
         g_adds++; n++;
         g_last = StringFormat("extra entry %d at +%dR (move confirmed)", g_adds, g_adds);
         Print("GoldEdge: ", g_last);
        }
     }

   // only close in profit: at the normal stop, switch to holding (the broker stop sits at the emergency level)
   if(InpOnlyProfit && !g_be && (g_entry - px) * g_dir >= g_sd)
     {
      g_rec = true;
      if(InpRecAverage) Send(g_dir, g_lot0, g_entry - g_dir * InpEmergencyR * g_sd, 0, "GoldPro recovery");
      g_last = "trade went against us: holding until the total is in profit (emergency stop in place)";
      Print("GoldEdge: ", g_last);
     }

   if(!InpOnlyProfit && InpMaxHoldMin > 0 && TimeCurrent() - g_open >= InpMaxHoldMin * 60) CloseAll("max hold time");
   SaveState();
  }

void OnTick() { if(InpBasketMode) BasketTick(); else Manage(); }

void TryEntries(int tfMin)
  {
   if(!InpEngineA) return;
   if(g_dir != 0 || Count() > 0) return;
   if(InpDailyLossPct > 0 && g_dayStart > 0 && AccountInfoDouble(ACCOUNT_EQUITY) <= g_dayStart * (1 - InpDailyLossPct / 100.0))
     { g_last = "daily loss limit reached: no new trades today"; return; }
   if(!BuildFeed(_Symbol, TfOf(tfMin))) return;
   int trend = Trend(_Symbol, FeedClose);
   int off = (int)MathRound((double)(TimeCurrent() - TimeGMT()) / 1800.0) * 1800;
   MqlDateTime u; TimeToStruct(FeedClose - off, u);
   for(int s = 0; s < 5; s++)
     {
      if(S_TF[s] != tfMin || !SetupOn(s)) continue;
      if(InpLearn && st_pause[s] > TimeCurrent()) continue;
      int dir = Signal(S_NAME[s]);
      if(dir == 0) continue;
      if(S_TREND[s] && trend != dir) continue;
      if(S_HOURS[s] && !(u.hour >= 7 && u.hour < 17)) continue;
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(ask - bid > InpMaxSpread) { g_last = StringFormat("%s signal skipped: spread %.2f", S_NAME[s], ask - bid); return; }
      double sd = S_STOP[s] * ATRV;
      if(sd <= 0) return;
      double e = dir > 0 ? ask : bid;
      double lots = LotSize(sd);
      if(lots <= 0) { g_last = StringFormat("%s skipped: the smallest lot would risk more than %.1f%% (balance too small)", S_NAME[s], InpMinLotRisk); return; }
      double sl = e - dir * (InpOnlyProfit ? InpEmergencyR : 1.0) * sd;
      double tp = InpExit == GP_FIXED ? e + dir * S_TGT[s] * sd : e + dir * InpMaxR * sd;
      if(!Send(dir, lots, sl, tp, "GoldEdge A " + S_NAME[s])) return;
      g_dir = dir; g_setup = s; g_adds = 0; g_entry = trade.ResultPrice() > 0 ? trade.ResultPrice() : e; g_sd = sd; g_atr = ATRV;
      g_best = g_entry; g_tp = tp; g_lot0 = lots; g_sl = sl; g_be = false; g_rec = false; g_half = false; g_locked = false; g_open = TimeCurrent();
      SaveState();
      g_last = StringFormat("%s %s %.2f lots at %.2f, stop %.2f away", dir > 0 ? "BUY" : "SELL", S_NAME[s], lots, g_entry, sd);
      Print("GoldEdge: ", g_last);
      return;
     }
  }

double AtrTf(ENUM_TIMEFRAMES tf)
  {
   MqlRates r[];
   int n = CopyRates(_Symbol, tf, 1, 15, r);
   if(n < 15) return 0;
   double sum = 0;
   for(int x = 1; x < n; x++) sum += MathMax(r[x].high - r[x].low, MathMax(MathAbs(r[x].high - r[x - 1].close), MathAbs(r[x].low - r[x - 1].close)));
   return sum / (n - 1);
  }

double BasketLot() { return LotSize(10); }
double BasketTarget() { return InpBasketTp * (InpScaleTp ? BasketLot() / 0.01 : 1.0); }

// TP distance in price so that one trade of `lots` makes exactly `money`
double MoneyToPrice(double money, double lots)
  {
   double v = Vpp();
   if(v <= 0 || lots <= 0) return 0;
   double d = money / (lots * v);
   double minD = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   return MathMax(d, minD + _Point);
  }

void EachCandle()
  {
   int open = Count();
   int k = MathMin(InpPerCandle, InpMaxTrades - open);
   if(k <= 0) { g_last = StringFormat("each-trade mode: %d trades open (max %d), waiting for them to close", open, InpMaxTrades); return; }
   int dir = Trend(_Symbol, TimeCurrent());
   if(dir == 0) dir = Side(_Symbol, PERIOD_M15, 15, TimeCurrent());
   if(dir == 0) { g_last = "each-trade mode: no trend, waiting for the next candle"; return; }
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(ask - bid > InpMaxSpread) { g_last = StringFormat("each-trade mode: spread %.2f too wide", ask - bid); return; }
   double lots = BasketLot();
   double d = MoneyToPrice(InpBasketTp, lots);
   int ok = 0;
   for(int i = 0; i < k; i++)
     {
      double e = dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(Send(dir, lots, 0, e + dir * d, StringFormat("GoldPro +%.0f", InpBasketTp))) ok++;
      else break;
     }
   if(ok > 0)
     {
      b_dir = dir;
      g_last = StringFormat("%d x %s %.2f lots, each closes at +%.2f (%.2f price away)", ok, dir > 0 ? "BUY" : "SELL", lots, InpBasketTp, d);
      Print("GoldEdge: ", g_last);
     }
  }

void BasketCandle()
  {
   if(InpCloseEach) { EachCandle(); return; }
   if(Count() > 0) return;
   int dir = Trend(_Symbol, TimeCurrent());
   if(dir == 0) dir = Side(_Symbol, PERIOD_M15, 15, TimeCurrent());
   if(dir == 0) { g_last = "basket: no trend, waiting for the next candle"; return; }
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(ask - bid > InpMaxSpread) { g_last = StringFormat("basket: spread %.2f too wide", ask - bid); return; }
   b_atr = AtrTf(InpBasketTf);
   if(b_atr <= 0) return;
   if(Send(dir, BasketLot(), 0, 0, "GoldPro basket 1"))
     {
      b_dir = dir; b_last = dir > 0 ? ask : bid;
      g_last = StringFormat("basket: first %s %.2f lots", dir > 0 ? "BUY" : "SELL", BasketLot());
      Print("GoldEdge: ", g_last);
     }
  }

void BasketTick()
  {
   int n = Count();
   if(n == 0) { b_dir = 0; return; }
   if(b_dir == 0)                                   // after a restart: rebuild from the open trades
     {
      datetime newest = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong t = PositionGetTicket(i);
         if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         b_dir = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
         if((datetime)PositionGetInteger(POSITION_TIME) >= newest) { newest = (datetime)PositionGetInteger(POSITION_TIME); b_last = PositionGetDouble(POSITION_PRICE_OPEN); }
        }
      b_atr = AtrTf(InpBasketTf);
     }
   double lots;
   double prof = OpenProfit(lots);
   if(InpCloseEach)
     {
      double lim0 = AccountInfoDouble(ACCOUNT_BALANCE) * InpBasketStopPct / 100.0;
      if(InpBasketStopPct > 0 && prof <= -lim0) CloseAll(StringFormat("EMERGENCY STOP: open trades at %.2f", prof));
      return;
     }
   double target = BasketTarget();
   if(prof >= target) { CloseAll(StringFormat("basket target +%.2f reached with %d trades", prof, n)); b_dir = 0; return; }
   double lim = AccountInfoDouble(ACCOUNT_BALANCE) * InpBasketStopPct / 100.0;
   if(InpBasketStopPct > 0 && prof <= -lim) { CloseAll(StringFormat("basket EMERGENCY STOP %.2f", prof)); b_dir = 0; return; }
   if(n >= InpMaxTrades || b_atr <= 0) return;
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(ask - bid > InpMaxSpread) return;
   double px = b_dir > 0 ? ask : bid;
   bool against = (b_last - px) * b_dir >= InpAdvAtr * b_atr;
   bool with    = (px - b_last) * b_dir >= InpFavAtr * b_atr;
   if(against || with)
     {
      if(Send(b_dir, BasketLot(), 0, 0, StringFormat("GoldPro basket %d", n + 1)))
        {
         b_last = px;
         g_last = StringFormat("basket: added trade %d (%s)", n + 1, against ? "price went against: averaging" : "trend following");
         Print("GoldEdge: ", g_last);
        }
     }
  }


// =================================================================== engines B and C
CTrade   tradeB, tradeC;
datetime b_lastH1 = 0;
string   b_status = "waiting for the next hour", c_status = "waiting for the next news time";
datetime c_done[4];
datetime c_placedAt = 0;

long MagicB() { return InpMagic + 1; }
long MagicC() { return InpMagic + 2; }

int CountMagic(long magic)
  {
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == magic && PositionGetString(POSITION_SYMBOL) == _Symbol) c++;
     }
   return c;
  }

void CloseOld(long magic, int holdMin, CTrade &tr)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != magic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(TimeCurrent() - (datetime)PositionGetInteger(POSITION_TIME) >= holdMin * 60) tr.PositionClose(t);
     }
  }

// lots for a stop of `sd` (price) at the risk % (or fixed lot); 0 = too big for this balance
double RiskLots(double sd)
  {
   if(InpLotMode != GP_LOT_RISK || Defensive()) return Norm(InpBaseLot);
   double v = Vpp(), bal = AccountInfoDouble(ACCOUNT_BALANCE);
   if(v <= 0 || sd <= 0) return 0;
   double want = bal * InpRiskPct / 100.0 / (sd * v);
   double mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   if(want < mn && mn * sd * v > bal * InpMinLotRisk / 100.0) return 0;
   return Norm(want);
  }

double AtrH1()
  {
   MqlRates r[];
   int n = CopyRates(_Symbol, PERIOD_H1, 1, 15, r);
   if(n < 15) return 0;
   double sum = 0;
   for(int x = 1; x < n; x++) sum += MathMax(r[x].high - r[x].low, MathMax(MathAbs(r[x].high - r[x - 1].close), MathAbs(r[x].low - r[x - 1].close)));
   return sum / (n - 1);
  }

void EngineB()
  {
   if(!InpEngineB) { b_status = "off"; return; }
   CloseOld(MagicB(), InpBHoldMin, tradeB);
   datetime h = iTime(_Symbol, PERIOD_H1, 0);
   if(h == 0 || h == b_lastH1) return;
   b_lastH1 = h;
   MqlDateTime u; TimeToStruct(TimeGMT(), u);
   if(u.hour < 7 || u.hour >= 17) { b_status = StringFormat("%02d:00 UTC: outside 07-17 UTC (12:00-22:00 Pakistan)", u.hour); return; }
   if(InpDailyLossPct > 0 && g_dayStart > 0 && AccountInfoDouble(ACCOUNT_EQUITY) <= g_dayStart * (1 - InpDailyLossPct / 100.0)) { b_status = "daily loss limit"; return; }
   int dir = Trend(_Symbol, TimeCurrent());
   if(dir == 0) { b_status = StringFormat("%02d:00 UTC: 15m and 1h trends disagree, no trade", u.hour); return; }
   if(CountMagic(MagicB()) >= InpBMaxOpen) { b_status = StringFormat("%d hourly trades already open", InpBMaxOpen); return; }
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(ask - bid > InpMaxSpread) { b_status = StringFormat("skipped: spread %.2f", ask - bid); return; }
   double atr = AtrH1();
   if(atr <= 0) { b_status = "1h ATR not ready"; return; }
   double S = InpBStopAtr * atr, lots = RiskLots(S);
   if(lots <= 0) { b_status = "skipped: balance too small for the smallest lot at this stop"; return; }
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double e = dir > 0 ? ask : bid;
   bool ok = dir > 0 ? tradeB.Buy(lots, _Symbol, 0, NormalizeDouble(e - S, digits), NormalizeDouble(e + InpBTp * S, digits), "GoldEdge B hourly")
                     : tradeB.Sell(lots, _Symbol, 0, NormalizeDouble(e + S, digits), NormalizeDouble(e - InpBTp * S, digits), "GoldEdge B hourly");
   b_status = StringFormat("%02d:00 UTC: %s %.2f lots, stop %.2f, target %.2f %s", u.hour, dir > 0 ? "BUY" : "SELL", lots, S, InpBTp * S,
                           ok ? "" : "(REFUSED: " + tradeB.ResultRetcodeDescription() + ")");
   Print("GoldEdge B: ", b_status);
  }

// ---- New York time (US daylight saving: 2nd Sunday of March to 1st Sunday of November)
datetime NthSunday(int year, int month, int n)
  {
   MqlDateTime t; ZeroMemory(t); t.year = year; t.mon = month; t.day = 1;
   datetime d = StructToTime(t);
   MqlDateTime x; TimeToStruct(d, x);
   while(x.day_of_week != 0) { d += 86400; TimeToStruct(d, x); }
   return d + (datetime)((n - 1) * 7 * 86400);
  }

int NyOffset(datetime utc)
  {
   MqlDateTime u; TimeToStruct(utc, u);
   datetime st = NthSunday(u.year, 3, 2) + 7 * 3600, en = NthSunday(u.year, 11, 1) + 6 * 3600;
   return (utc >= st && utc < en) ? -4 : -5;
  }

// today's (New York date) news time hh:mm in UTC, or 0 on weekends
datetime NewsUtc(int hh, int mm)
  {
   datetime utc = TimeGMT();
   datetime ny = utc + NyOffset(utc) * 3600;
   datetime nyDay = ny - (ny % 86400);
   MqlDateTime w; TimeToStruct(nyDay, w);
   if(w.day_of_week == 0 || w.day_of_week == 6) return 0;
   datetime slotNy = nyDay + hh * 3600 + mm * 60;
   return slotNy - NyOffset(slotNy + 5 * 3600) * 3600;
  }

void DeletePendingC()
  {
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong t = OrderGetTicket(i);
      if(t != 0 && OrderGetInteger(ORDER_MAGIC) == MagicC() && OrderGetString(ORDER_SYMBOL) == _Symbol) tradeC.OrderDelete(t);
     }
  }

int PendingC()
  {
   int c = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong t = OrderGetTicket(i);
      if(t != 0 && OrderGetInteger(ORDER_MAGIC) == MagicC() && OrderGetString(ORDER_SYMBOL) == _Symbol) c++;
     }
   return c;
  }

void EngineC()
  {
   if(!InpEngineC) { c_status = "off"; return; }
   CloseOld(MagicC(), InpCHoldMin, tradeC);
   // one side hit -> cancel the other; not hit in time -> cancel both
   if(PendingC() > 0 && (CountMagic(MagicC()) > 0 || TimeCurrent() - c_placedAt >= (InpCExpireMin + 1) * 60))
     {
      DeletePendingC();
      if(CountMagic(MagicC()) > 0) c_status = "news trade triggered, other side cancelled";
      else c_status = "news orders not hit, cancelled";
     }
   int hh[2] = {8, 10}, mm[2] = {30, 0};
   for(int k = 0; k < 2; k++)
     {
      datetime at = NewsUtc(hh[k], mm[k]);
      if(at == 0) continue;
      datetime now = TimeGMT();
      if(now < at - 60 || now >= at + 30 || c_done[k] == at) continue;
      c_done[k] = at;
      if(InpDailyLossPct > 0 && g_dayStart > 0 && AccountInfoDouble(ACCOUNT_EQUITY) <= g_dayStart * (1 - InpDailyLossPct / 100.0)) { c_status = "daily loss limit"; return; }
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(ask - bid > InpCMaxSpread) { c_status = StringFormat("%02d:%02d NY skipped: spread %.2f", hh[k], mm[k], ask - bid); return; }
      double sl = k == 0 ? InpCSl1 : InpCSl2, lots = RiskLots(sl);
      if(lots <= 0) { c_status = StringFormat("%02d:%02d NY skipped: balance too small for the smallest lot", hh[k], mm[k]); return; }
      int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
      double bp = NormalizeDouble(ask + InpCDist, digits), sp = NormalizeDouble(bid - InpCDist, digits);
      bool b1 = tradeC.BuyStop(lots, bp, _Symbol, NormalizeDouble(bp - sl, digits), NormalizeDouble(bp + InpCTp * sl, digits), ORDER_TIME_GTC, 0, "GoldEdge C news");
      bool b2 = tradeC.SellStop(lots, sp, _Symbol, NormalizeDouble(sp + sl, digits), NormalizeDouble(sp - InpCTp * sl, digits), ORDER_TIME_GTC, 0, "GoldEdge C news");
      c_placedAt = TimeCurrent();
      c_status = StringFormat("%02d:%02d NY: buy stop %.2f / sell stop %.2f, %.2f lots, stop %.2f %s", hh[k], mm[k], bp, sp, lots, sl,
                              (b1 && b2) ? "" : "(an order was REFUSED)");
      Print("GoldEdge C: ", c_status);
     }
  }

string NextNewsPk()
  {
   datetime best = 0;
   int hh[2] = {8, 10}, mm[2] = {30, 0};
   for(int k = 0; k < 2; k++) { datetime at = NewsUtc(hh[k], mm[k]); if(at > TimeGMT() && (best == 0 || at < best)) best = at; }
   return best == 0 ? "next weekday" : TimeToString(best + 5 * 3600, TIME_MINUTES) + " Pakistan";
  }

void OnTimer()
  {
   int d = (int)(TimeGMT() / 86400);
   if(d != g_day) { g_day = d; g_dayStart = AccountInfoDouble(ACCOUNT_BALANCE); }
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(eq > g_peak) g_peak = eq;
   if(InpBasketMode)
     {
      BasketTick();
      datetime t3 = iTime(_Symbol, InpBasketTf, 0);
      if(t3 != 0 && t3 != b_last3) { b_last3 = t3; BasketCandle(); }
      double bl; double bp = OpenProfit(bl);
      Comment("GoldPro  ", _Symbol, "   BASKET MODE (", EnumToString(InpBasketTf), ")   balance ", DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE), 2), "\n",
              InpCloseEach ? StringFormat("%d trades open (max %d), %.2f lots, P/L %.2f, each closes at +%.2f, %d new per candle, emergency -%.2f",
                                          Count(), InpMaxTrades, bl, bp, InpBasketTp, InpPerCandle,
                                          InpBasketStopPct > 0 ? AccountInfoDouble(ACCOUNT_BALANCE) * InpBasketStopPct / 100.0 : 0.0) :
              Count() == 0 ? "No basket open, next one on the next candle" :
              StringFormat("%s basket: %d/%d trades, %.2f lots, P/L %.2f, target +%.2f, emergency -%.2f", b_dir > 0 ? "BUY" : "SELL", Count(), InpMaxTrades, bl, bp,
                           BasketTarget(), InpBasketStopPct > 0 ? AccountInfoDouble(ACCOUNT_BALANCE) * InpBasketStopPct / 100.0 : 0.0), "\n",
              "Last: ", g_last);
      return;
     }
   Manage();
   EngineB();
   EngineC();
   datetime t5 = iTime(_Symbol, PERIOD_M5, 0), t15 = iTime(_Symbol, PERIOD_M15, 0);
   if(t15 != 0 && t15 != g_last15) { g_last15 = t15; TryEntries(15); }
   if(t5 != 0 && t5 != g_last5) { g_last5 = t5; TryEntries(5); }
   double lots; double prof = OpenProfit(lots);
   string stats = "";
   for(int s = 0; s < 5; s++)
      stats += StringFormat("%s %d (%d%% won, %+.1fR)%s   ", S_NAME[s], st_n[s], st_n[s] > 0 ? 100 * st_w[s] / st_n[s] : 0, st_r[s],
                            InpLearn && st_pause[s] > TimeCurrent() ? " PAUSED" : "");
   Comment("GoldEdge  ", _Symbol, "   balance ", DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE), 2), "   risk ", DoubleToString(InpRiskPct, 1), "% per trade",
           Defensive() ? "   DEFENSIVE (drawdown): smallest lot" : "", "\n",
           "A setups: ", !InpEngineA ? "off" : g_dir == 0 ? "waiting for a setup" :
           StringFormat("%s %d trade(s), %.2f lots, P/L %.2f, %s", g_dir > 0 ? "BUY" : "SELL", Count(), lots, prof, g_be ? "break-even / trailing" : "initial stop"),
           "   | last: ", g_last, "\n",
           "B hourly: ", CountMagic(MagicB()), " open | ", b_status, "\n",
           "C news: next ", NextNewsPk(), " | ", c_status, "\n",
           "A record: ", stats);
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
