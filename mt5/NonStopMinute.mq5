//+------------------------------------------------------------------+
//| NonStop Minute v1.0 - Bitcoin, every 1-minute candle             |
//| Every new 1-minute candle it opens 5 trades (max 25 open).       |
//| ALL trades close together at the total profit target (+150) or   |
//| the total loss (-200), in your account currency (cents on a cent  |
//| account), like the gold every-candle bot.                        |
//| Near a 1m/5m/15m support it buys, near a resistance it sells.    |
//| Between levels, direction from NonStop's analysis: the latest signal of its 10 |
//| tested Bitcoin 15-minute setups (if under 4 hours old), else the |
//| 15m + 1h EMA 50 trend; if they disagree, the 15m trend.         |
//| When all 25 are open and the target is not hit: up to 5 bigger   |
//| final entries, only on the confirmed side (analysis direction    |
//| and the last 1-minute candle agree). The -200 stop still caps it. |
//| Runs on demo and real accounts (cent accounts included).         |
//+------------------------------------------------------------------+
#property copyright "NonStop Minute"
#property version   "1.11"
#property description "Bitcoin: 5 trades every 1-minute candle, close ALL at +150 / -200 (account currency). Direction from NonStop's tested BTC setups + trend."

#include <Trade\Trade.mqh>

enum ENUM_DIR
  {
   DIR_NONSTOP = 0, // NonStop signals, else 15m+1h trend (recommended)
   DIR_TREND   = 1, // 15m + 1h EMA 50 trend only
   DIR_LAST    = 2  // Same way as the last 1-minute candle
  };

input group "Every 1-minute candle"
input int       InpTradesPerCandle = 5;          // Trades per candle
input int       InpMaxOpen         = 0;          // Max open trades (0 = no limit, keeps trading every minute)
input ENUM_DIR  InpDir             = DIR_NONSTOP;// Which way to trade
input int       InpSignalLifeMin   = 240;        // A NonStop signal steers the direction for this many minutes

input group "Lots"
input double    InpLots            = 0.1;        // Lots per trade
input double    InpLotStep         = 0.0;        // Add this to the lot on each new candle while the target is not hit (0 = off)
input double    InpMaxLots         = 1.0;        // Max lots per trade (only used with the lot step)

input group "Extra entries inside the same candle"
input bool      InpIntra           = true;       // Add more trades in the same candle when the move is going our way
input int       InpMaxBatches      = 3;          // Max batches of trades per 1-minute candle (the first one included)
input int       InpIntraGapSec     = 15;         // At least this many seconds between batches
input double    InpIntraMoveAtr    = 0.3;        // Price must have moved our way by this x 1-minute ATR since the last batch

input group "Support / resistance (1, 5 and 15 minute)"
input bool      InpSnr             = true;       // Sell at resistance, buy at support (beats the trend near a level)
input double    InpSnrZoneAtr      = 0.5;        // How close to a level counts as "at" it (x 5-minute ATR)
input int       InpSnrLookback     = 100;        // Candles to look back for swing highs/lows on each timeframe

input group "Final entries (many trades open, target not hit yet)"
input bool      InpFinal           = true;       // Add bigger final entries on the confirmed side
input int       InpFinalAfter      = 25;         // Final entries start once this many trades are open
input int       InpFinalTrades     = 5;          // How many final entries per basket
input double    InpFinalLots       = 0.2;        // Lots per final entry

input group "Close all (account currency: cents on a cent account)"
input double    InpTarget          = 150.0;      // Close ALL at this total profit
input double    InpStop            = 200.0;      // Close ALL at this total loss

input group "Safety"
input double    InpMaxSpreadShare  = 33.0;       // Skip a candle if the spread of its new trades costs more than this % of the target
input double    InpDailyLossPct    = 0.0;        // No new trades today after losing this % of the day's balance (0 = off)
input int       InpOrderGapMs      = 300;        // Pause between the trades of one candle (milliseconds)
input int       InpRetrySec        = 10;         // After a refusal ("price uncertainty"), retry after this many seconds
input int       InpStaleSec        = 20;         // Wait if the broker has sent no new price for this many seconds
input long      InpMagic           = 616161;     // Magic number

CTrade   trade;
datetime g_lastBar = 0, g_last15 = 0;
int      g_sigDir = 0;
datetime g_sigTime = 0;
string   g_sigName = "";
int      g_won = 0, g_lost = 0, g_candles = 0;
double   g_net = 0;
int      g_day = -1;
double   g_dayStart = 0;
string   g_last = "waiting for the next candle";
string   g_refuse = "";
int      g_finalLeft = 5;
double   g_res = 0, g_sup = 0, g_zone = 0;
int      g_batches = 0, g_lastEntryDir = 0;
double   g_lastEntryPrice = 0;
datetime g_lastEntryTime = 0;
bool     g_intra = false;
string   g_resTf = "", g_supTf = "";
int      g_pending = 0;
datetime g_retryAt = 0;
// feed for the strategy engine
double   O[], H[], L[], C[], V[], E9[], E21[], E50[], R7[], R14[], BBU[], BBL[], MAC[], SIG[], KK[], DD[];
datetime TT[];
bool     g_smcReady = false;
int      g_sOb = 0, g_sChoch = 0, g_sIdm = 0, g_sMmc = 0;
int      I = 0;
double   ATRV = 0;
datetime FeedClose = 0;

// NonStop's 10 tested Bitcoin 15-minute setups: strategy, 15m+1h trend filter, London+NY hours only
string TS_NAME[10]  = {"snr","pullback","bb","pullback","snr","pinbar","sweep","sweep","sweep","sweep"};
bool   TS_TREND[10] = {false,true,false,false,false,true,true,true,true,true};
bool   TS_HOURS[10] = {true,false,false,false,true,false,false,false,false,false};

int OnInit()
  {
   if(StringFind(_Symbol, "BTC") < 0 && StringFind(_Symbol, "XBT") < 0)
      Alert("NonStop Minute: this chart is ", _Symbol, ". It is made for Bitcoin (e.g. BTCUSDc).");
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("NonStop Minute WARNING: not a hedging account, trades will merge into one position.");
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(500);
   g_lastBar = iTime(_Symbol, PERIOD_M1, 0);
   g_finalLeft = InpFinalTrades;
   EventSetTimer(1);
   Print("NonStop Minute started on ", _Symbol, " (", AccountInfoString(ACCOUNT_CURRENCY), "): ", InpTradesPerCandle, " trades per 1-minute candle, ",
         DoubleToString(InpLots, 2), " lots, close all at +", DoubleToString(InpTarget, 2), " / -", DoubleToString(InpStop, 2));
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason) { EventKillTimer(); ObjectDelete(0, "NSM_RES"); ObjectDelete(0, "NSM_SUP"); Comment(""); }

bool Mine(ulong t) { return t != 0 && PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagic; }

double BasketP(int &n, double &lots)
  {
   double p = 0; n = 0; lots = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(!Mine(t)) continue;
      p += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      lots += PositionGetDouble(POSITION_VOLUME);
      n++;
     }
   return p;
  }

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

void CloseAll(string why, double total)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(Mine(t)) trade.PositionClose(t);
     }
   g_net += total;
   if(total > 0) g_won++; else g_lost++;
   g_candles = 0;
   g_last = StringFormat("%s: closed all at %.2f", why, total);
   Print("NonStop Minute: ", g_last);
  }

void CheckBasket()
  {
   int n; double lots;
   double p = BasketP(n, lots);
   if(n == 0) { g_candles = 0; g_finalLeft = InpFinalTrades; return; }
   if(p >= InpTarget) { CloseAll("target reached", p); return; }
   if(InpStop > 0 && p <= -InpStop) CloseAll("STOP reached", p);
  }

// NonStop analysis: on every new closed 15-minute candle, check the 10 tested setups
void UpdateSignals()
  {
   datetime t15 = iTime(_Symbol, PERIOD_M15, 0);
   if(t15 == 0 || t15 == g_last15) return;
   if(!BuildFeed(_Symbol, PERIOD_M15)) return;
   g_last15 = t15;
   int trend = Trend(_Symbol, FeedClose);
   int off = (int)MathRound((double)(TimeCurrent() - TimeGMT()) / 1800.0) * 1800;
   MqlDateTime u; TimeToStruct(FeedClose - off, u);
   for(int s = 0; s < 10; s++)
     {
      int dir = Signal(TS_NAME[s]);
      if(dir == 0) continue;
      if(TS_TREND[s] && trend != dir) continue;
      if(TS_HOURS[s] && !(u.hour >= 7 && u.hour < 17)) continue;
      g_sigDir = dir; g_sigTime = FeedClose; g_sigName = TS_NAME[s];
      Print("NonStop Minute: NonStop signal ", TS_NAME[s], " ", dir > 0 ? "BUY" : "SELL");
      break;
     }
  }

// swing highs/lows of one timeframe: nearest level above price (resistance) and below price (support)
void SnrScan(ENUM_TIMEFRAMES tf, string tag, int strength, double price)
  {
   MqlRates r[];
   int n = CopyRates(_Symbol, tf, 1, InpSnrLookback, r);
   if(n < 2 * strength + 5) return;
   for(int j = strength; j < n - strength; j++)
     {
      bool sh = true, sl = true;
      for(int m = 1; m <= strength; m++)
        {
         if(!(r[j].high > r[j - m].high && r[j].high > r[j + m].high)) sh = false;
         if(!(r[j].low < r[j - m].low && r[j].low < r[j + m].low)) sl = false;
        }
      double lv[2]; int cnt = 0;
      if(sh) lv[cnt++] = r[j].high;
      if(sl) lv[cnt++] = r[j].low;
      for(int q = 0; q < cnt; q++)
        {
         if(lv[q] >= price) { if(g_res == 0 || lv[q] < g_res) { g_res = lv[q]; g_resTf = tag; } }
         else               { if(g_sup == 0 || lv[q] > g_sup) { g_sup = lv[q]; g_supTf = tag; } }
        }
     }
  }

double Atr1()
  {
   MqlRates r[];
   int n = CopyRates(_Symbol, PERIOD_M1, 1, 15, r);
   if(n < 15) return 0;
   double sum = 0;
   for(int x = 1; x < n; x++) sum += MathMax(r[x].high - r[x].low, MathMax(MathAbs(r[x].high - r[x - 1].close), MathAbs(r[x].low - r[x - 1].close)));
   return sum / (n - 1);
  }

double Atr5()
  {
   MqlRates r[];
   int n = CopyRates(_Symbol, PERIOD_M5, 1, 15, r);
   if(n < 15) return 0;
   double sum = 0;
   for(int x = 1; x < n; x++) sum += MathMax(r[x].high - r[x].low, MathMax(MathAbs(r[x].high - r[x - 1].close), MathAbs(r[x].low - r[x - 1].close)));
   return sum / (n - 1);
  }

void HLine(string name, double price, color c, string txt)
  {
   if(price <= 0) { ObjectDelete(0, name); return; }
   if(ObjectFind(0, name) < 0) ObjectCreate(0, name, OBJ_HLINE, 0, 0, price);
   ObjectSetDouble(0, name, OBJPROP_PRICE, price);
   ObjectSetInteger(0, name, OBJPROP_COLOR, c);
   ObjectSetInteger(0, name, OBJPROP_STYLE, STYLE_DASH);
   ObjectSetString(0, name, OBJPROP_TEXT, txt);
  }

// +1 at support, -1 at resistance, 0 between levels
int SnrDir(string &why)
  {
   g_res = 0; g_sup = 0; g_resTf = ""; g_supTf = "";
   double p = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(p <= 0) return 0;
   SnrScan(PERIOD_M1, "1m", 3, p);
   SnrScan(PERIOD_M5, "5m", 2, p);
   SnrScan(PERIOD_M15, "15m", 2, p);
   g_zone = InpSnrZoneAtr * Atr5();
   HLine("NSM_RES", g_res, clrTomato, "resistance " + g_resTf);
   HLine("NSM_SUP", g_sup, clrMediumSeaGreen, "support " + g_supTf);
   if(g_zone <= 0) return 0;
   bool atR = g_res > 0 && g_res - p <= g_zone, atS = g_sup > 0 && p - g_sup <= g_zone;
   if(atR && (!atS || g_res - p < p - g_sup)) { why = "at resistance " + DoubleToString(g_res, _Digits) + " (" + g_resTf + ")"; return -1; }
   if(atS) { why = "at support " + DoubleToString(g_sup, _Digits) + " (" + g_supTf + ")"; return 1; }
   return 0;
  }

int Direction(string &why)
  {
   if(InpSnr)
     {
      int sd = SnrDir(why);
      if(sd != 0) return sd;
     }
   if(InpDir == DIR_LAST)
     {
      double o = iOpen(_Symbol, PERIOD_M1, 1), c = iClose(_Symbol, PERIOD_M1, 1);
      why = "last candle";
      return c > o ? 1 : (c < o ? -1 : 0);
     }
   if(InpDir == DIR_NONSTOP && g_sigDir != 0 && TimeCurrent() - g_sigTime < InpSignalLifeMin * 60)
     { why = "NonStop " + g_sigName; return g_sigDir; }
   why = "15m+1h trend";
   int t = Trend(_Symbol, TimeCurrent());
   if(t != 0) return t;
   why = "15m trend";                                  // 15m and 1h disagree: follow the 15-minute trend
   return Side(_Symbol, PERIOD_M15, 15, TimeCurrent());
  }

void OnTick() { CheckBasket(); }

void OnTimer()
  {
   int d = (int)(TimeGMT() / 86400);
   if(d != g_day) { g_day = d; g_dayStart = AccountInfoDouble(ACCOUNT_BALANCE); }
   CheckBasket();
   if(InpDir == DIR_NONSTOP) UpdateSignals();
   datetime t0 = iTime(_Symbol, PERIOD_M1, 0);
   if(t0 != 0 && t0 != g_lastBar)
     {
      g_lastBar = t0;
      g_pending = 0;
      g_batches = 0;
      NewCandle(InpTradesPerCandle);
     }
   else if(g_pending > 0 && TimeTradeServer() >= g_retryAt)
     {
      int w = g_pending; g_pending = 0;
      NewCandle(w);                                      // retry the refused trades within the same minute
     }
   else if(InpIntra && g_batches > 0 && g_batches < InpMaxBatches && g_lastEntryDir != 0 && TimeTradeServer() - g_lastEntryTime >= InpIntraGapSec)
     {
      // the move is going our way inside this candle: catch it with another batch
      double a1 = Atr1(), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), o0 = iOpen(_Symbol, PERIOD_M1, 0);
      double moved = g_lastEntryDir > 0 ? bid - g_lastEntryPrice : g_lastEntryPrice - bid;
      bool candleWith = g_lastEntryDir > 0 ? bid > o0 : bid < o0;
      if(a1 > 0 && moved >= InpIntraMoveAtr * a1 && candleWith)
        {
         string w2 = "";
         if(Direction(w2) == g_lastEntryDir) { g_intra = true; NewCandle(InpTradesPerCandle); g_intra = false; }
         else g_lastEntryTime = TimeTradeServer();      // direction changed: check again later
        }
     }
   int n; double lots;
   double p = BasketP(n, lots);
   string sig = (g_sigDir != 0 && TimeCurrent() - g_sigTime < InpSignalLifeMin * 60) ?
                StringFormat("%s %s (%d min ago)", g_sigName, g_sigDir > 0 ? "BUY" : "SELL", (int)((TimeCurrent() - g_sigTime) / 60)) : "none (using trend)";
   Comment("NonStop Minute  ", _Symbol, "   ", AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL ? "REAL" : "demo",
           " (", AccountInfoString(ACCOUNT_CURRENCY), ")   close all at +", DoubleToString(InpTarget, 2), " / -", DoubleToString(InpStop, 2), "\n",
           "NonStop signal: ", sig, "\n",
           InpSnr ? StringFormat("SnR: resistance %s (%s)   support %s (%s)   zone %.2f\n", g_res > 0 ? DoubleToString(g_res, _Digits) : "-", g_resTf,
                                 g_sup > 0 ? DoubleToString(g_sup, _Digits) : "-", g_supTf, g_zone) : "",
           "Open: ", n, " trades, ", DoubleToString(lots, 2), " lots, profit ", DoubleToString(p, 2), "\n",
           "Status: ", g_last, "\n",
           "Since start: ", g_won, " baskets won, ", g_lost, " stopped, net ", DoubleToString(g_net, 2));
  }

void NewCandle(int want)
  {
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED))
     { g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + " the Algo Trading button at the top of MT5 is OFF: turn it on"; return; }
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
     { g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + " 'Allow Algo Trading' is off in this bot's settings (Common tab)"; return; }
   if(!TerminalInfoInteger(TERMINAL_CONNECTED))
     { g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + " MT5 is not connected to the broker"; return; }
   if(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) == SYMBOL_TRADE_MODE_DISABLED)
     { g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + " trading on " + _Symbol + " is closed right now"; return; }
   MqlTick tk;
   if(SymbolInfoTick(_Symbol, tk) && TimeTradeServer() - tk.time > InpStaleSec)
     {
      g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + StringFormat(" no fresh price from the broker for %d s (quiet market), will retry", (int)(TimeTradeServer() - tk.time));
      g_pending = want; g_retryAt = TimeTradeServer() + InpRetrySec; return;
     }
   int n; double openLots;
   BasketP(n, openLots);
   int room = InpMaxOpen > 0 ? InpMaxOpen - n : 1000000;
   bool fin = InpFinal && g_finalLeft > 0 && n >= InpFinalAfter;   // many trades open, target not hit: bigger final entries
   if(room <= 0 && !fin)
     { g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + StringFormat(" all %d trades open, waiting for +%.2f / -%.2f", n, InpTarget, InpStop); return; }
   if(InpDailyLossPct > 0 && g_dayStart > 0 && AccountInfoDouble(ACCOUNT_EQUITY) <= g_dayStart * (1 - InpDailyLossPct / 100.0))
     { g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + StringFormat(" daily loss limit (%.0f%%) reached, no new trades until tomorrow", InpDailyLossPct); return; }
   string why = "";
   int dir = Direction(why);
   if(dir == 0) { g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + " no direction yet (chart history loading), no trades this minute"; return; }
   if(n == 0) g_candles = 0;
   double lots = NormLots(InpLotStep > 0 ? MathMin(InpLots + InpLotStep * g_candles, InpMaxLots) : InpLots);
   int k = MathMin(want, room);
   if(fin)
     {
      // confirmed side: the analysis direction AND the last closed 1-minute candle agree
      double o1 = iOpen(_Symbol, PERIOD_M1, 1), c1 = iClose(_Symbol, PERIOD_M1, 1);
      int cdir = c1 > o1 ? 1 : (c1 < o1 ? -1 : 0);
      if(cdir != dir)
        {
         if(room <= 0)
           {
            g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + StringFormat(" all %d trades open; final entries wait for a %s candle to confirm the %s side", n, dir > 0 ? "green" : "red", dir > 0 ? "BUY" : "SELL");
            return;
           }
         fin = false;                                    // not confirmed this minute: normal entries
        }
      else
        {
         lots = NormLots(InpFinalLots);
         k = MathMin(want, g_finalLeft);
         why = why + ", FINAL entry, confirmed";
        }
     }
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0 || ts <= 0) return;
   double spreadCost = (SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID)) * tv / ts * lots * k;
   if(InpMaxSpreadShare > 0 && spreadCost > InpTarget * InpMaxSpreadShare / 100.0)
     {
      g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + StringFormat(" skipped: the spread of %d x %s lots costs %.2f, more than %.0f%% of the %.2f target (use smaller lots)",
                            k, DoubleToString(lots, StepDigits(SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP))), spreadCost, InpMaxSpreadShare, InpTarget);
      return;
     }
   double margin = 0;
   if(OrderCalcMargin(dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, lots * k, dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID), margin)
      && margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE))
     {
      g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + StringFormat(" not enough free margin: %d trades need %.2f, free %.2f", k, margin, AccountInfoDouble(ACCOUNT_MARGIN_FREE));
      return;
     }
   int ok = 0;
   for(int i = 0; i < k; i++)
     {
      if(i > 0) Sleep(InpOrderGapMs);                     // space the orders out: some brokers refuse rapid-fire orders
      bool done = false;
      for(int tryN = 0; tryN < 2 && !done; tryN++)
        {
         if(tryN > 0) { Sleep(1000); SymbolInfoDouble(_Symbol, SYMBOL_ASK); }
         bool r = dir > 0 ? trade.Buy(lots, _Symbol, 0, 0, 0, "NonStopMinute") : trade.Sell(lots, _Symbol, 0, 0, 0, "NonStopMinute");
         uint rc = trade.ResultRetcode();
         if(r && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED)) { ok++; done = true; }
         else
           {
            g_refuse = StringFormat("%s (code %d)%s", trade.ResultRetcodeDescription(), rc,
                                    trade.ResultComment() != "" ? ", broker says: " + trade.ResultComment() : "");
            Print("NonStop Minute: order refused, try ", tryN + 1, ": ", g_refuse);
           }
        }
      if(!done)
        {
         g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + StringFormat(" broker REFUSED order %d of %d: %s. Retrying in %d s.", i + 1, k, g_refuse, InpRetrySec);
         g_pending = k - ok; g_retryAt = TimeTradeServer() + InpRetrySec;
         break;
        }
     }
   if(fin) g_finalLeft -= ok;
   if(ok > 0)
     {
      if(want == InpTradesPerCandle && !fin && !g_intra) g_candles++;
      g_batches++; g_lastEntryDir = dir; g_lastEntryTime = TimeTradeServer();
      g_lastEntryPrice = dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(g_intra) why = why + StringFormat(", EXTRA batch %d in this candle", g_batches);
      g_last = TimeToString(TimeCurrent(), TIME_MINUTES) + StringFormat(" %d x %s %s lots (%s)", ok, dir > 0 ? "BUY" : "SELL", DoubleToString(lots, StepDigits(SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP))), why)
               + (ok < k ? StringFormat(", %d refused: %s", k - ok, g_refuse) : "");
      Print("NonStop Minute: ", g_last);
     }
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
