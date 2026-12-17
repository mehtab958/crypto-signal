//+------------------------------------------------------------------+
//| Gold5Min v1.0  -  MT5 Expert Advisor for gold (XAUUSD)           |
//| Every new 5-minute candle: opens several trades (default 3).     |
//| Each trade closes by itself at +$1 (its own take-profit).        |
//| Rescue: when ALL open trades together are at +$1 or more, it     |
//| closes them all, so trades that went the wrong way also end in   |
//| profit.                                                          |
//| Direction: 15m + 1h EMA 50 trend; if they disagree the 15m trend;|
//| if that is flat, the last 5-minute candle.                       |
//| Emergency stop (default 20% of balance) closes everything.       |
//| Tested on 6 months of gold: this style books almost every trade  |
//| in profit, but losing streaks emptied a $500 account. Demo first.|
//+------------------------------------------------------------------+
#property copyright "Gold5Min"
#property version   "1.00"
#property description "Gold: several trades on every 5-minute candle, each closes at +$1; all close together when the total reaches +$1."
#property description "Emergency stop 20% of balance (0 = off). Needs a hedging account."

#include <Trade\Trade.mqh>

input ENUM_TIMEFRAMES InpTf  = PERIOD_M5; // Open trades on every candle of
input int    InpPerCandle    = 3;         // Trades per candle
input double InpLots         = 0.01;      // Lots per trade
input double InpProfitEach   = 1.0;       // Each trade closes at this profit ($)
input bool   InpRescue       = true;      // Also close ALL when the open trades together reach the amount below
input double InpRescueProfit = 1.0;       // Close all at this total profit ($)
input int    InpMaxOpen      = 20;        // Max open trades
input double InpEmergencyPct = 20.0;      // Close all if the open trades lose this % of balance (0 = off)
input double InpMaxSpread    = 1.00;      // Skip a candle if the spread is wider than this (price)
input long   InpMagic        = 515151;    // Magic number

CTrade   trade;
int      hEma15 = INVALID_HANDLE, hEma60 = INVALID_HANDLE;
datetime lastBar = 0;
string   status = "starting";
string   lastAct = "-";
int      booked = 0;
double   bookedMoney = 0;

int OnInit()
  {
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(50);
   hEma15 = iMA(_Symbol, PERIOD_M15, 50, 0, MODE_EMA, PRICE_CLOSE);
   hEma60 = iMA(_Symbol, PERIOD_H1, 50, 0, MODE_EMA, PRICE_CLOSE);
   if(hEma15 == INVALID_HANDLE || hEma60 == INVALID_HANDLE) { Print("Gold5Min: could not create the EMAs"); return INIT_FAILED; }
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Alert("Gold5Min: this is not a HEDGING account. Each trade cannot have its own +$1 target here; use a hedging account.");
   lastBar = 0;                       // trade on the first candle after start
   EventSetTimer(1);
   Print("Gold5Min started on ", _Symbol, ": ", InpPerCandle, " trades per ", EnumToString(InpTf), " candle, ", DoubleToString(InpLots, 2),
         " lots, each closes at +", DoubleToString(InpProfitEach, 2));
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason) { EventKillTimer(); Comment(""); }

int Side(int handle, ENUM_TIMEFRAMES tf)
  {
   double e[1];
   if(CopyBuffer(handle, 0, 1, 1, e) != 1) return 0;
   double c = iClose(_Symbol, tf, 1);
   if(c <= 0) return 0;
   return c > e[0] ? 1 : (c < e[0] ? -1 : 0);
  }

int Direction(string &why)
  {
   int a = Side(hEma15, PERIOD_M15), b = Side(hEma60, PERIOD_H1);
   if(a != 0 && a == b) { why = "15m + 1h trend"; return a; }
   if(a != 0) { why = "15m trend"; return a; }
   double o = iOpen(_Symbol, InpTf, 1), c = iClose(_Symbol, InpTf, 1);
   why = "last candle";
   return c > o ? 1 : (c < o ? -1 : 1);
  }

int Count(double &profit, int &losing)
  {
   int n = 0; profit = 0; losing = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      double p = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      profit += p; if(p < 0) losing++; n++;
     }
   return n;
  }

void CloseAll(string why)
  {
   double p; int l;
   Count(p, l);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol) trade.PositionClose(t);
     }
   lastAct = StringFormat("%s %s: closed all at %.2f", TimeToString(TimeCurrent(), TIME_MINUTES), why, p);
   Print("Gold5Min: ", lastAct);
  }

// price distance that makes exactly `money` on one trade of InpLots
double MoneyToPrice(double money)
  {
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0 || ts <= 0 || InpLots <= 0) return 0;
   double d = money / (InpLots * tv / ts);
   double minD = (double)(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 2) * _Point;
   return MathMax(d, minD);
  }

bool Open(int dir, double d)
  {
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   for(int tryN = 0; tryN < 3; tryN++)
     {
      double e = dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double tp = NormalizeDouble(e + dir * d, digits);
      bool ok = dir > 0 ? trade.Buy(InpLots, _Symbol, 0, 0, tp, "Gold5Min +1") : trade.Sell(InpLots, _Symbol, 0, 0, tp, "Gold5Min +1");
      uint rc = trade.ResultRetcode();
      if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED)) return true;
      lastAct = StringFormat("%s order REFUSED: %s (code %d)", TimeToString(TimeCurrent(), TIME_MINUTES), trade.ResultRetcodeDescription(), rc);
      Print("Gold5Min: ", lastAct);
      if(rc != TRADE_RETCODE_REQUOTE && rc != TRADE_RETCODE_PRICE_CHANGED && rc != TRADE_RETCODE_PRICE_OFF && rc != TRADE_RETCODE_TIMEOUT) return false;
      Sleep(300);
     }
   return false;
  }

void NewCandle()
  {
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED)) { status = "NOT TRADING: the Algo Trading button at the top of MT5 is off"; return; }
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED)) { status = "NOT TRADING: tick 'Allow Algo Trading' in the bot's settings (Common tab)"; return; }
   double p; int l;
   int n = Count(p, l);
   int k = MathMin(InpPerCandle, InpMaxOpen - n);
   if(k <= 0) { status = StringFormat("waiting: %d trades open (max %d) until some close at +%.2f", n, InpMaxOpen, InpProfitEach); return; }
   double spread = SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(spread > InpMaxSpread) { status = StringFormat("skipped this candle: spread %.2f is above %.2f", spread, InpMaxSpread); return; }
   string why;
   int dir = Direction(why);
   double d = MoneyToPrice(InpProfitEach);
   if(d <= 0) { status = "cannot read the symbol's tick value"; return; }
   int ok = 0;
   for(int i = 0; i < k; i++)
     {
      if(i > 0) Sleep(200);
      if(Open(dir, d)) ok++; else break;
     }
   if(ok > 0)
     {
      lastAct = StringFormat("%s opened %d x %s %.2f lots (%s), each closes at +%.2f (%.2f away)", TimeToString(TimeCurrent(), TIME_MINUTES), ok,
                             dir > 0 ? "BUY" : "SELL", InpLots, why, InpProfitEach, d);
      Print("Gold5Min: ", lastAct);
      status = "trading";
     }
  }

void Check()
  {
   double p; int l;
   int n = Count(p, l);
   if(n == 0) return;
   if(InpRescue && n > 1 && l > 0 && p >= InpRescueProfit) { CloseAll("all together in profit"); return; }
   double lim = AccountInfoDouble(ACCOUNT_BALANCE) * InpEmergencyPct / 100.0;
   if(InpEmergencyPct > 0 && p <= -lim) CloseAll("EMERGENCY STOP");
  }

void OnTick() { Check(); }

void OnTrade()
  {
   static int lastDeals = 0;
   if(!HistorySelect(TimeCurrent() - 86400, TimeCurrent() + 60)) return;
   int total = HistoryDealsTotal();
   if(total == lastDeals) return;
   lastDeals = total; booked = 0; bookedMoney = 0;
   for(int i = 0; i < total; i++)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0 || HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic || HistoryDealGetInteger(d, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
      double m = HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_SWAP) + HistoryDealGetDouble(d, DEAL_COMMISSION);
      bookedMoney += m; if(m > 0) booked++;
     }
  }

void OnTimer()
  {
   Check();
   datetime t = iTime(_Symbol, InpTf, 0);
   if(t != 0 && t != lastBar) { lastBar = t; NewCandle(); }
   double p; int l;
   int n = Count(p, l);
   double spread = SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID);
   Comment("Gold5Min  ", _Symbol, "   ", InpPerCandle, " trades every ", EnumToString(InpTf), " candle, each closes at +", DoubleToString(InpProfitEach, 2), "\n",
           "Open: ", n, "/", InpMaxOpen, " trades, P/L ", DoubleToString(p, 2), " (", l, " losing)", InpRescue ? StringFormat(", all close at +%.2f together", InpRescueProfit) : "",
           InpEmergencyPct > 0 ? StringFormat(", emergency -%.2f", AccountInfoDouble(ACCOUNT_BALANCE) * InpEmergencyPct / 100.0) : "", "\n",
           "Status: ", status, "   spread ", DoubleToString(spread, 2), "\n",
           "Last: ", lastAct, "\n",
           "Last 24 h closed: ", booked, " in profit, net ", DoubleToString(bookedMoney, 2));
  }
//+------------------------------------------------------------------+
