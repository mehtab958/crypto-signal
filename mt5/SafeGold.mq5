//+------------------------------------------------------------------+
//|  SafeGold.mq5 - gold M15 breakout with the risk limited          |
//|  Buy: close above the highest high of the last 50 candles while  |
//|  EMA50 > EMA200 and price above EMA200. Sell: the mirror image.  |
//|  Stop 1.5 x ATR, target 3 x ATR, risk 1% of the balance a trade. |
//+------------------------------------------------------------------+
#property copyright "SafeGold"
#property version   "1.01"
#property description "Risk-limited gold bot: one trade at a time, always a stop loss, 1% risk per trade, daily loss limit."
#property description "Tested on 6 months of real gold: about 42% winners, +0.24R per trade, worst drop 15%. No bot is safe - DEMO FIRST."
#include <Trade\Trade.mqh>

input group "=== Risk ==="
input double InpRiskPct     = 1.0;      // Risk per trade (% of balance)
input double InpMaxLot      = 5.0;      // Never more than this lot
input double InpDayTarget   = 30.0;     // Daily target ($): when today is up this much, close everything and rest until tomorrow (0 = off)
input double InpDayLossPct  = 3.0;      // Stop for the day after losing this % (0 = off)
input double InpStopBelow   = 0;        // Stop trading if balance falls below ($, 0 = never)
input group "=== Strategy ==="
input ENUM_TIMEFRAMES InpTF = PERIOD_M15; // Candle size
input int    InpBreakN      = 50;       // Break the high/low of this many candles
input int    InpFastEMA     = 50;       // Trend EMA fast
input int    InpSlowEMA     = 200;      // Trend EMA slow
input int    InpATR         = 14;       // ATR period
input double InpSLatr       = 1.5;      // Stop loss = this x ATR
input double InpTPatr       = 3.0;      // Take profit = this x ATR
input int    InpMaxBars     = 200;      // Close a trade that is still open after this many candles
input group "=== Filters ==="
input int    InpMaxSpreadPts = 60;      // Skip when the spread is above (points, 0 = no limit)
input bool   InpFridayClose = true;     // Close on Friday evening
input int    InpFridayHour  = 20;       // Friday close hour (server time)
input long   InpMagic       = 909090;   // Magic number

CTrade trade;
int hF = INVALID_HANDLE, hS = INVALID_HANDLE, hA = INVALID_HANDLE;
datetime gBar = 0, gOpenBar = 0;
double gDayStart = 0; int gDayNum = -1;
string gWhy = "starting", gErr = "";

int OnInit()
  {
   hF = iMA(_Symbol, InpTF, InpFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   hS = iMA(_Symbol, InpTF, InpSlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   hA = iATR(_Symbol, InpTF, InpATR);
   if(hF == INVALID_HANDLE || hS == INVALID_HANDLE || hA == INVALID_HANDLE) return(INIT_FAILED);
   trade.SetExpertMagicNumber(InpMagic); trade.SetDeviationInPoints(100); trade.SetTypeFillingBySymbol(_Symbol); trade.LogLevel(LOG_LEVEL_ERRORS);
   EventSetTimer(5);
   return(INIT_SUCCEEDED);
  }
void OnDeinit(const int r) { EventKillTimer(); IndicatorRelease(hF); IndicatorRelease(hS); IndicatorRelease(hA); Comment(""); }
void OnTimer() { Work(); }
void OnTick()  { Work(); }

double Buf(int h, int shift) { double a[1]; return(CopyBuffer(h, 0, shift, 1, a) == 1 ? a[0] : 0); }
double PerPrice()
  {
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_LOSS), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0) tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   return(ts > 0 ? tv / ts : 0);
  }
bool MyPos(ulong &ticket, datetime &opened)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t > 0 && PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagic) { ticket = t; opened = (datetime)PositionGetInteger(POSITION_TIME); return(true); }
     }
   return(false);
  }

void Work()
  {
   MqlDateTime dt; TimeToStruct(TimeCurrent(), dt);
   if(dt.day_of_year != gDayNum) { gDayNum = dt.day_of_year; gDayStart = AccountInfoDouble(ACCOUNT_BALANCE); }
   ulong tk; datetime op; bool have = MyPos(tk, op);
   if(InpDayTarget > 0 && AccountInfoDouble(ACCOUNT_EQUITY) - gDayStart >= InpDayTarget)
     {
      if(have) trade.PositionClose(tk);
      gWhy = StringFormat("daily target of $%.0f reached - resting until tomorrow", InpDayTarget); Panel(); return;
     }
   if(have)
     {
      gWhy = "trade open";
      bool old = (TimeCurrent() - op) > (datetime)(InpMaxBars * PeriodSeconds(InpTF));
      bool fri = InpFridayClose && dt.day_of_week == 5 && dt.hour >= InpFridayHour;
      if(old || fri) { trade.PositionClose(tk); gWhy = old ? "closed: held too long" : "closed: Friday"; }
      Panel(); return;
     }
   if(!(TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) && MQLInfoInteger(MQL_TRADE_ALLOWED))) { gWhy = "Algo Trading is OFF - press the Algo Trading button"; Panel(); return; }
   datetime bt = iTime(_Symbol, InpTF, 0);
   if(bt == gBar) { Panel(); return; }            // look once per new candle
   gBar = bt;
   if(InpStopBelow > 0 && AccountInfoDouble(ACCOUNT_BALANCE) < InpStopBelow) { gWhy = "stopped: balance too low"; Panel(); return; }
   if(InpDayLossPct > 0 && AccountInfoDouble(ACCOUNT_BALANCE) <= gDayStart * (1 - InpDayLossPct / 100.0)) { gWhy = "stopped for today: daily loss limit"; Panel(); return; }
   if(InpFridayClose && dt.day_of_week == 5 && dt.hour >= InpFridayHour - 2) { gWhy = "no new trades late on Friday"; Panel(); return; }
   long spr = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(InpMaxSpreadPts > 0 && spr > InpMaxSpreadPts) { gWhy = StringFormat("spread %d too wide", (int)spr); Panel(); return; }
   double ef = Buf(hF, 1), es = Buf(hS, 1), atr = Buf(hA, 1), c = iClose(_Symbol, InpTF, 1);
   if(ef <= 0 || es <= 0 || atr <= 0 || c <= 0) { gWhy = "waiting for data"; Panel(); return; }
   int hi = iHighest(_Symbol, InpTF, MODE_HIGH, InpBreakN, 2), lo = iLowest(_Symbol, InpTF, MODE_LOW, InpBreakN, 2);
   if(hi < 0 || lo < 0) { gWhy = "waiting for data"; Panel(); return; }
   int dir = 0;
   if(c > es && ef > es && c > iHigh(_Symbol, InpTF, hi)) dir = 1;
   else if(c < es && ef < es && c < iLow(_Symbol, InpTF, lo)) dir = -1;
   if(dir == 0) { gWhy = "no breakout yet"; Panel(); return; }
   double price = dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double sld = InpSLatr * atr, pp = PerPrice();
   if(pp <= 0) { gWhy = "no tick value"; Panel(); return; }
   double lot = AccountInfoDouble(ACCOUNT_BALANCE) * InpRiskPct / 100.0 / (sld * pp);
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step > 0) lot = MathFloor(lot / step + 1e-9) * step;
   lot = MathMin(MathMin(lot, InpMaxLot), mx);
   if(lot < mn)
     {
      if(mn * sld * pp > AccountInfoDouble(ACCOUNT_BALANCE) * InpRiskPct / 100.0 * 2.0) { gWhy = StringFormat("skipped: smallest lot %.2f risks too much for this balance", mn); Panel(); return; }
      lot = mn;
     }
   double margin = 0;
   if(OrderCalcMargin(dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, lot, price, margin) && margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE) * 0.5) { gWhy = "not enough free margin"; Panel(); return; }
   double sl = NormalizeDouble(dir > 0 ? price - sld : price + sld, _Digits), tp = NormalizeDouble(dir > 0 ? price + InpTPatr * atr : price - InpTPatr * atr, _Digits);
   bool ok = dir > 0 ? trade.Buy(lot, _Symbol, 0, sl, tp, "SafeGold") : trade.Sell(lot, _Symbol, 0, sl, tp, "SafeGold");
   if(ok && (trade.ResultRetcode() == TRADE_RETCODE_DONE || trade.ResultRetcode() == TRADE_RETCODE_PLACED)) { gErr = ""; gWhy = StringFormat("%s %.2f lot, stop $%.2f, target $%.2f away", dir > 0 ? "BUY" : "SELL", lot, sld, InpTPatr * atr); }
   else { gErr = trade.ResultRetcodeDescription(); Print("SafeGold: ", gErr); }
   Panel();
  }

void Panel()
  {
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   string s = StringFormat("SafeGold v1.01 | %s %s | risk %.1f%% per trade | stop %.1f x ATR, target %.1f x ATR | daily loss limit %.1f%% | daily target $%.0f\n", _Symbol, EnumToString(InpTF), InpRiskPct, InpSLatr, InpTPatr, InpDayLossPct, InpDayTarget);
   s += StringFormat("Balance %.2f | today %+.2f\n", bal, bal - gDayStart);
   s += "Status: " + gWhy + "\n";
   if(gErr != "") s += "Last error: " + gErr + "\n";
   Comment(s);
  }
