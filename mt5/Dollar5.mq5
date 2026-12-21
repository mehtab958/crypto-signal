//+------------------------------------------------------------------+
//|                                                     Dollar5.mq5  |
//|  Gold: tries to make $1 in every 5-minute window.                |
//|  - each M5 candle is one window with a $ target (default $1)     |
//|  - opens a trade whose take profit = what is still missing        |
//|  - stop = fixed price move; after a loss it tries again in the    |
//|    same window (up to N tries)                                    |
//|  - when the window's $1 is made it waits for the next window      |
//|  - anything still open when the window ends is closed            |
//|  Modes: fixed / carry (missed $ goes into the next window) /     |
//|         recover (bigger lot after a losing trade, capped)         |
//+------------------------------------------------------------------+
#property copyright "Dollar5"
#property version   "1.10"
#property description "Tries to make $1 (your target) in every 5-minute window on gold. Take profit = what the window still needs."
#property description "Your rule (Recover+): after a loss the next lot wins back all losses + 2x the target; after a win back to the first lot."
#property description "Tested on real gold Jun-Dec 2026: Recover+ emptied $500 in hours and $10,000 in about 2 days. Demo first."
#include <Trade\Trade.mqh>

enum ENUM_D5_DIR
  {
   D5_TREND15  = 0, // 15-minute trend (EMA 50)
   D5_FOLLOW1M = 1, // Follow the last 1-minute candle
   D5_FADE1M   = 2, // Fade the last 1-minute candle
   D5_LAST5M   = 3, // Follow the last 5-minute candle
   D5_BUY      = 4, // Buy only
   D5_SELL     = 5, // Sell only
   D5_ALT      = 6  // Alternate buy / sell
  };
enum ENUM_D5_MODE
  {
   D5_FIXED   = 0, // Fixed lot: a missed window is just missed
   D5_CARRY   = 1, // Carry: a missed window's shortfall is added to the next window's target
   D5_RECOVER = 2, // Recover: lot x multiplier after each losing trade (martingale)
   D5_RECPLUS = 3  // Recover+ (your rule): next lot wins back ALL losses + 2x target, back to first lot after a win
  };

input group "=== Target ==="
input double InpTarget      = 1.0;        // Target per window (account currency: on a cent account $1 = 100)
input int    InpWindowMin   = 5;          // Window length in minutes (follows the M5 candles)
input int    InpMinSecLeft  = 20;         // No new trade with fewer seconds left in the window
input bool   InpCloseAtEnd  = true;       // Close an open trade when its window ends
input group "=== Trades ==="
input double InpLot         = 0.01;       // Lot (0.01 gold = $1 per $1 move)
input double InpStopMove    = 1.0;        // Stop: price move against the trade (gold $; at 0.01 lot = $ loss)
input int    InpMaxTries    = 3;          // Trades per window (after a loss it tries again)
input ENUM_D5_DIR InpDir    = D5_TREND15; // How to choose BUY or SELL
input double InpCommission  = 0;          // Commission per 1.0 lot round trip (Raw/Zero accounts, e.g. 7), 0 = none
input group "=== Mode ==="
input ENUM_D5_MODE InpMode  = D5_RECPLUS; // Mode
input double InpRecExtra    = 2.0;        // Recover+: extra profit after a loss, in targets (2 = all losses + $2)
input double InpMaxCarry    = 5.0;        // Carry: most shortfall carried to the next window ($)
input double InpRecMult     = 2.0;        // Recover: lot multiplier after a losing trade
input double InpMaxLot      = 0;          // Recover modes: biggest lot, 0 = no limit (past it, or past your margin: loss accepted, back to the first lot)
input group "=== Safety (optional) ==="
input double InpDayLossStop = 0;          // Stop for the day after this loss ($, 0 = off)
input double InpStopBelow   = 0;          // Stop if the balance falls below ($, 0 = off)
input int    InpMaxSpreadPts= 0;          // Max spread in points (0 = no limit)
input int    InpStartHour   = 0;          // Trade from this server hour
input int    InpEndHour     = 24;         // ...until this server hour
input int    InpFridayStop  = 20;         // No new trades on Friday from this server hour (gold closes for the weekend)
input long   InpMagic       = 555005;     // Magic number

CTrade   trade;
int      hE15 = INVALID_HANDLE;
datetime gWin = 0;                // start of the current window
ulong    gWinTicket = 0;          // deals after this ticket belong to the current window
double   gWinTarget = 0, gCarry = 0;
int      gTries = 0, gChain = 0, gAlt = 1;
bool     gDone = false, gSawTick = false;
int      gWins = 0, gWinsHit = 0, gDayWins = 0, gDayHit = 0, gLastDay = -1;
double   gNet = 0;
string   gWhy = "starting", gErr = "";
string   GVCHAIN, GVLOSS;
double   gLossSum = 0;                // Recover+: money lost since the last win

//+------------------------------------------------------------------+
int OnInit()
  {
   hE15 = iMA(_Symbol, PERIOD_M15, 50, 0, MODE_EMA, PRICE_CLOSE);
   if(hE15 == INVALID_HANDLE) { Print("Dollar5: cannot create EMA"); return(INIT_FAILED); }
   if(InpLot <= 0 || InpStopMove <= 0 || InpTarget <= 0 || InpWindowMin < 1) { Print("Dollar5: lot, stop, target and window must be above 0"); return(INIT_PARAMETERS_INCORRECT); }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(50);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.LogLevel(LOG_LEVEL_ERRORS);
   GVCHAIN = "D5_CHAIN_" + (string)InpMagic + "_" + _Symbol;
   GVLOSS = "D5_LOSS_" + (string)InpMagic + "_" + _Symbol;
   if(InpMode == D5_RECOVER && GlobalVariableCheck(GVCHAIN)) gChain = (int)GlobalVariableGet(GVCHAIN);
   if(InpMode == D5_RECPLUS && GlobalVariableCheck(GVLOSS)) gLossSum = GlobalVariableGet(GVLOSS);
   EventSetTimer(1);
   Work();
   return(INIT_SUCCEEDED);
  }
void OnDeinit(const int reason) { EventKillTimer(); IndicatorRelease(hE15); Comment(""); }
void OnTick()  { gSawTick = true; Work(); }
void OnTimer() { Work(); }

//+------------------------------------------------------------------+
double ValuePerPrice()   // account money for a 1.0 price move with 1.0 lot
  {
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_PROFIT), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0) tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   return (ts > 0 ? tv / ts : 0);
  }
double NormLot(double lot)
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step > 0) lot = MathFloor(lot / step + 1e-9) * step;
   return NormalizeDouble(MathMax(mn, MathMin(mx, lot)), 2);
  }
int OpenCount(double &floating)
  {
   int n = 0; floating = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      n++; floating += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
     }
   return n;
  }
void CloseAll(string why)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(!trade.PositionClose(t)) gErr = "close failed: " + trade.ResultRetcodeDescription();
     }
   if(why != "") Print("Dollar5: closed (", why, ")");
  }
// money made by this bot in deals after a given ticket (profit + swap + commission)
double MadeSince(ulong afterTicket, datetime from)
  {
   double s = 0;
   if(!HistorySelect(from - 120, TimeCurrent() + 120)) return 0;
   for(int i = 0; i < HistoryDealsTotal(); i++)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0 || d <= afterTicket) continue;
      if(HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic || HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol) continue;
      s += HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_SWAP) + HistoryDealGetDouble(d, DEAL_COMMISSION);
     }
   return s;
  }
ulong LastDealTicket()
  {
   ulong last = 0;
   if(HistorySelect(TimeCurrent() - 86400 * 3, TimeCurrent() + 120))
      for(int i = 0; i < HistoryDealsTotal(); i++) { ulong d = HistoryDealGetTicket(i); if(d > last) last = d; }
   return last;
  }
double TodayPL()
  {
   MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0;
   return MadeSince(0, StructToTime(d));
  }
int PickDir()
  {
   switch(InpDir)
     {
      case D5_BUY:  return 1;
      case D5_SELL: return -1;
      case D5_ALT:  { gAlt = -gAlt; return gAlt; }
      case D5_FOLLOW1M: return iClose(_Symbol, PERIOD_M1, 1) >= iOpen(_Symbol, PERIOD_M1, 1) ? 1 : -1;
      case D5_FADE1M:   return iClose(_Symbol, PERIOD_M1, 1) >= iOpen(_Symbol, PERIOD_M1, 1) ? -1 : 1;
      case D5_LAST5M:   return iClose(_Symbol, PERIOD_M5, 1) >= iOpen(_Symbol, PERIOD_M5, 1) ? 1 : -1;
      default:
        {
         double e[1]; if(CopyBuffer(hE15, 0, 1, 1, e) != 1) return 0;
         double c = iClose(_Symbol, PERIOD_M15, 1); if(c <= 0) return 0;
         return c > e[0] ? 1 : -1;
        }
     }
  }
bool CanTradeNow(string &why)
  {
   if(!(TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) && MQLInfoInteger(MQL_TRADE_ALLOWED))) { why = "Algo Trading is OFF - press the Algo Trading button"; return false; }
   MqlDateTime t; TimeToStruct(TimeCurrent(), t);
   if(t.hour < InpStartHour || t.hour >= InpEndHour) { why = StringFormat("outside trading hours %d-%d", InpStartHour, InpEndHour); return false; }
   if(t.day_of_week == 5 && t.hour >= InpFridayStop) { why = "Friday evening: no new trades before the weekend"; return false; }
   if(t.day_of_week == 6 || t.day_of_week == 0) { why = "weekend"; return false; }
   long spr = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(InpMaxSpreadPts > 0 && spr > InpMaxSpreadPts) { why = StringFormat("spread %d points too wide", (int)spr); return false; }
   if(InpStopBelow > 0 && AccountInfoDouble(ACCOUNT_BALANCE) < InpStopBelow) { why = StringFormat("stopped: balance below %.2f", InpStopBelow); return false; }
   if(InpDayLossStop > 0 && TodayPL() <= -InpDayLossStop) { why = StringFormat("stopped for today: loss reached %.2f", InpDayLossStop); return false; }
   return true;
  }

//+------------------------------------------------------------------+
void NewWindow(datetime ws)
  {
   if(gWin != 0)
     {
      double fl; if(InpCloseAtEnd && OpenCount(fl) > 0) CloseAll("window ended");
      double made = MadeSince(gWinTicket, gWin);
      bool hit = made >= gWinTarget - 0.005;
      if(gSawTick) { gWins++; gDayWins++; if(hit) { gWinsHit++; gDayHit++; } gNet += made; }
      gCarry = (InpMode == D5_CARRY && !hit) ? MathMin(InpMaxCarry, MathMax(0, gWinTarget - made)) : 0;
     }
   MqlDateTime t; TimeToStruct(ws, t);
   if(t.day_of_year != gLastDay) { gLastDay = t.day_of_year; gDayWins = 0; gDayHit = 0; }
   gWin = ws; gWinTicket = LastDealTicket(); gTries = 0; gDone = false; gSawTick = false;
   gWinTarget = InpTarget + gCarry;
  }

void Work()
  {
   datetime now = TimeCurrent(), ws = now - now % (InpWindowMin * 60);
   if(ws != gWin) NewWindow(ws);
   double fl; int n = OpenCount(fl);
   double made = MadeSince(gWinTicket, gWin);
   int left = (int)(gWin + InpWindowMin * 60 - now);
   if(n > 0) { gWhy = StringFormat("trade open (%+.2f now)", fl); Panel(made, fl, left); return; }
   if(gDone || made >= gWinTarget - 0.005)
     {
      if(!gDone) { gDone = true; if(InpMode == D5_RECOVER) { gChain = 0; GlobalVariableSet(GVCHAIN, 0); } }
      gWhy = "target made - waiting for the next window"; Panel(made, fl, left); return;
     }
   if(gTries >= InpMaxTries) { gWhy = StringFormat("%d tries used - waiting for the next window", InpMaxTries); Panel(made, fl, left); return; }
   if(left < InpMinSecLeft) { gWhy = "too little time left in this window"; Panel(made, fl, left); return; }
   string why; if(!CanTradeNow(why)) { gWhy = why; Panel(made, fl, left); return; }
   int dir = PickDir(); if(dir == 0) { gWhy = "waiting for chart data"; Panel(made, fl, left); return; }
   // lot (recover mode: bigger after each losing trade, back to the first lot past the cap)
   double lot = InpLot;
   if(InpMode == D5_RECOVER)
     {
      lot = InpLot * MathPow(InpRecMult, gChain);
      if(InpMaxLot > 0 && lot > InpMaxLot + 1e-9) { gChain = 0; GlobalVariableSet(GVCHAIN, 0); lot = InpLot; Print("Dollar5: lot cap reached - loss accepted, back to ", DoubleToString(InpLot, 2)); }
     }
   double vpp = ValuePerPrice(); if(vpp <= 0) { gWhy = "no tick value from the broker yet"; Panel(made, fl, left); return; }
   double need = 0, tpDist = 0, slDist = InpStopMove;
   bool recTrade = (InpMode == D5_RECPLUS && gLossSum > 0.005);
   if(recTrade)
     {
      // your rule: same take-profit distance as a normal trade, lot big enough to win back every loss since the last win + extra
      double tpMove = InpTarget / (InpLot * vpp), step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
      if(step <= 0) step = 0.01;
      need = gLossSum + InpRecExtra * InpTarget;
      lot = MathCeil(need / (tpMove * vpp) / step - 1e-9) * step;
      lot = MathCeil((need + InpCommission * lot) / (tpMove * vpp) / step - 1e-9) * step;
      double mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX), mg = 0;
      double px = dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      bool noMargin = OrderCalcMargin(dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, lot, px, mg) && mg > AccountInfoDouble(ACCOUNT_MARGIN_FREE) * 0.95;
      if((InpMaxLot > 0 && lot > InpMaxLot + 1e-9) || lot > mx || noMargin)
        {
         Print("Dollar5: Recover+ needed lot ", DoubleToString(lot, 2), " to win back ", DoubleToString(gLossSum, 2),
               noMargin ? " but there is not enough margin" : " - above the lot limit", ". Loss accepted, back to ", DoubleToString(InpLot, 2));
         gLossSum = 0; GlobalVariableSet(GVLOSS, 0); recTrade = false;
        }
      else { tpDist = tpMove; need = tpMove * lot * vpp - InpCommission * lot; }
     }
   if(!recTrade)
     {
      if(InpMode == D5_RECPLUS) lot = InpLot;
      lot = NormLot(lot);
      need = gWinTarget - made + InpCommission * lot;                            // money the take profit must bring
      tpDist = need / (lot * vpp);
     }
   lot = NormLot(lot);
   double pt = SymbolInfoDouble(_Symbol, SYMBOL_POINT), minD = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 2) * pt;
   tpDist = MathMax(tpDist, minD); slDist = MathMax(slDist, minD);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double price = dir > 0 ? ask : bid;
   double sl = NormalizeDouble(price - dir * slDist, _Digits), tp = NormalizeDouble(price + dir * tpDist, _Digits);
   double margin = 0;
   if(OrderCalcMargin(dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, lot, price, margin) && margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE))
     { gWhy = "not enough free margin"; Panel(made, fl, left); return; }
   bool ok = dir > 0 ? trade.Buy(lot, _Symbol, 0, sl, tp, "Dollar5") : trade.Sell(lot, _Symbol, 0, sl, tp, "Dollar5");
   gTries++;
   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
      gErr = StringFormat("%s %.2f failed: %s", dir > 0 ? "BUY" : "SELL", lot, trade.ResultRetcodeDescription());
   else gErr = "";
   gWhy = StringFormat("%s %.2f%s: take profit +%.2f, stop -%.2f", dir > 0 ? "BUY" : "SELL", lot, recTrade ? " (Recover+)" : "", need, slDist * lot * vpp);
   Panel(made, 0, left);
  }

// count losing trades for the recover mode
void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &req, const MqlTradeResult &res)
  {
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD || (InpMode != D5_RECOVER && InpMode != D5_RECPLUS)) return;
   if(!HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetInteger(trans.deal, DEAL_MAGIC) != InpMagic || HistoryDealGetString(trans.deal, DEAL_SYMBOL) != _Symbol) return;
   long entry = HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
   double p = HistoryDealGetDouble(trans.deal, DEAL_PROFIT) + HistoryDealGetDouble(trans.deal, DEAL_SWAP) + HistoryDealGetDouble(trans.deal, DEAL_COMMISSION);
   if(InpMode == D5_RECPLUS)
     {
      if(entry == DEAL_ENTRY_IN) { if(p < 0) gLossSum += -p; }                         // entry commission (Raw/Zero accounts)
      else if(entry == DEAL_ENTRY_OUT) { if(p < 0) gLossSum += -p; else gLossSum = MathMax(0, gLossSum - p); }
      if(gLossSum < 0.005) gLossSum = 0;
      GlobalVariableSet(GVLOSS, gLossSum);
      return;
     }
   if(entry != DEAL_ENTRY_OUT) return;
   if(p < 0) { gChain++; GlobalVariableSet(GVCHAIN, gChain); }
  }

//+------------------------------------------------------------------+
void Panel(double made, double fl, int left)
  {
   string dirs[7] = {"15m trend", "follow 1m", "fade 1m", "last 5m", "buy only", "sell only", "alternate"};
   string modes[4] = {"fixed lot", "carry missed $", "recover", "Recover+ (your rule)"};
   modes[2] = "recover (lot x" + DoubleToString(InpRecMult, 1) + ", max " + DoubleToString(InpMaxLot, 2) + ")";
   int lf = left < 0 ? 0 : left;
   MqlDateTime a, b; TimeToStruct(gWin, a); TimeToStruct(gWin + InpWindowMin * 60, b);
   string s = StringFormat("Dollar5 v1.00 | %s | target %.2f every %d min | lot %.2f | stop %.2f move | %d tries | %s | %s\n",
                           _Symbol, InpTarget, InpWindowMin, InpLot, InpStopMove, InpMaxTries, dirs[(int)InpDir], modes[(int)InpMode]);
   s += StringFormat("This window %02d:%02d-%02d:%02d (%d:%02d left): target %.2f | made %+.2f%s | tries %d/%d\n",
                     a.hour, a.min, b.hour, b.min, lf / 60, lf % 60, gWinTarget, made, fl != 0 ? StringFormat(" (open %+.2f)", fl) : "", gTries, InpMaxTries);
   s += "Status: " + gWhy + "\n";
   if(gErr != "") s += "Last error: " + gErr + "\n";
   s += StringFormat("Today: %d windows, target made in %d (%.0f%%) | today P/L %+.2f\n", gDayWins, gDayHit, gDayWins ? 100.0 * gDayHit / gDayWins : 0, TodayPL());
   s += StringFormat("Since attached: %d windows, made in %d (%.0f%%) | P/L %+.2f (the goal was %+.2f)\n", gWins, gWinsHit, gWins ? 100.0 * gWinsHit / gWins : 0, gNet, gWins * InpTarget);
   if(InpMode == D5_RECOVER) s += StringFormat("Recover: %d losing trades in a row -> next lot %.2f\n", gChain, NormLot(InpMaxLot > 0 ? MathMin(InpMaxLot, InpLot * MathPow(InpRecMult, gChain)) : InpLot * MathPow(InpRecMult, gChain)));
   if(InpMode == D5_RECPLUS)
     {
      double vpp = ValuePerPrice(), tpMove = vpp > 0 ? InpTarget / (InpLot * vpp) : 0, nl = InpLot;
      if(gLossSum > 0.005 && tpMove > 0) nl = MathCeil((gLossSum + InpRecExtra * InpTarget) / (tpMove * vpp) / 0.01 - 1e-9) * 0.01;
      s += gLossSum > 0.005 ? StringFormat("Recover+: %.2f to win back -> next lot %.2f aims for +%.2f (a loss at that lot costs %.2f)\n", gLossSum, nl, gLossSum + InpRecExtra * InpTarget, nl * InpStopMove * vpp)
                            : StringFormat("Recover+: nothing to win back -> next lot %.2f\n", InpLot);
     }
   Comment(s);
  }
//+------------------------------------------------------------------+
