//+------------------------------------------------------------------+
//|  GoldStack.mq5 - stack of equal gold trades, closed together     |
//+------------------------------------------------------------------+
#property copyright "GoldStack"
#property version   "1.01"
#property description "Gold: opens a stack of equal trades at once (like the TikTok video), closes ALL together at a small take profit or a stop, then repeats."
#property description "Lot grows with the balance (compounding). Tested on 6 months of real gold: every setting lost - DEMO ONLY."
#include <Trade\Trade.mqh>

enum ENUM_BC_DIR
  {
   BC_TREND   = 0, // 15m and 1h trend agree (waits otherwise)
   BC_TREND1H = 1, // 1-hour trend
   BC_LAST1M  = 2, // Last 1-minute candle
   BC_BUY     = 3, // Buy only
   BC_SELL    = 4, // Sell only
   BC_ALT     = 5  // Alternate: buy stack, then sell stack
  };

input group "=== Stack ==="
input int    InpPositions  = 20;        // Trades opened at once (equal lots, same direction)
input double InpLotPer1000 = 0.20;      // TOTAL lots per $1,000 of balance (compounding). Min = positions x 0.01
input double InpMaxLot     = 50.0;      // Never more than this many lots in total
input double InpBasketTP   = 5.0;       // Close ALL when the whole stack is up this many $ (at 0.01 lot each; grows with the lot)
input double InpBasketSL   = 20.0;      // Close ALL when the whole stack is down this many $ (0 = none)
input double InpTPMove     = 0;         // (optional) instead of $: close at this price move in profit, 0 = use the $ above
input double InpSLMove     = 0;         // (optional) instead of $: close at this price move against, 0 = use the $ above
input ENUM_BC_DIR InpDir   = BC_TREND;  // How to choose BUY or SELL
input int    InpEMA        = 50;        // EMA period for the trend modes
input int    InpPauseSec   = 5;         // Wait this long after a stack closes

input group "=== Compounding ==="
input bool   InpCompound   = true;      // Lot follows the balance (off = lot stays as at the start)
input double InpStartBalance = 0;       // Starting balance for compounding (0 = balance when first attached)

input group "=== Safety (optional) ==="
input int    InpMaxSpreadPts = 0;       // Max spread in points (0 = no limit)
input double InpStopBelow    = 0;       // Stop trading if balance falls below ($, 0 = never)
input double InpDayLossPct   = 10.0;    // Stop for the day after losing this % of the balance (0 = off)
input bool   InpHardStop     = true;    // Broker stop on each trade at the stop move (protects if MT5 disconnects)
input long   InpMagic        = 888000;  // Magic number

CTrade   trade;
int      hE15 = INVALID_HANDLE, hE60 = INVALID_HANDLE;
datetime gLastClose = 0, gStart = 0;
double   gDayStart = 0; int gDayNum = -1;
int      gDir = 0, gAlt = 1;
double   gB0 = 0, gNet = 0;
int      gW = 0, gL = 0;
string   gWhy = "starting", gErr = "";
uint     gLastPanel = 0;
string   GVKEY;

//+------------------------------------------------------------------+
int OnInit()
  {
   hE15 = iMA(_Symbol, PERIOD_M15, InpEMA, 0, MODE_EMA, PRICE_CLOSE);
   hE60 = iMA(_Symbol, PERIOD_H1, InpEMA, 0, MODE_EMA, PRICE_CLOSE);
   if(hE15 == INVALID_HANDLE || hE60 == INVALID_HANDLE) { Print("GoldStack: cannot create EMA"); return(INIT_FAILED); }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(500);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.LogLevel(LOG_LEVEL_ERRORS);
   GVKEY = "GS_B0_" + (string)InpMagic + "_" + _Symbol;
   if(InpStartBalance > 0) gB0 = InpStartBalance;
   else if(GlobalVariableCheck(GVKEY)) gB0 = GlobalVariableGet(GVKEY);
   else { gB0 = AccountInfoDouble(ACCOUNT_BALANCE); GlobalVariableSet(GVKEY, gB0); }
   gStart = TimeCurrent();
   // a stack that was already open keeps its direction
   int n; double pl; gDir = OpenDir(n, pl);
   EventSetTimer(1);
   Panel(true);
   return(INIT_SUCCEEDED);
  }

void OnDeinit(const int reason) { EventKillTimer(); IndicatorRelease(hE15); IndicatorRelease(hE60); Comment(""); }
void OnTimer() { Work(); }
void OnTick()  { Work(); }

//+------------------------------------------------------------------+
double Mult()
  {
   if(!InpCompound || gB0 <= 0) return(1.0);
   return(MathMax(0.1, AccountInfoDouble(ACCOUNT_BALANCE) / gB0));
  }
double StartBal() { return(gB0 > 0 ? gB0 : AccountInfoDouble(ACCOUNT_BALANCE)); }
// lot of EACH trade in the stack
double LotEach()
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   int k = MathMax(1, InpPositions);
   double total = StartBal() / 1000.0 * InpLotPer1000 * Mult();
   total = MathMin(total, InpMaxLot);
   double lot = total / k;
   if(step > 0) lot = MathFloor(lot / step + 1e-9) * step;
   return(NormalizeDouble(MathMax(mn, MathMin(mx, lot)), 3));
  }
double Scale() { return(LotEach() / 0.01); }       // $ targets are for 0.01 lot per trade; they follow the real lot
double TPdollars(double tot, double pp) { return(InpTPMove > 0 ? InpTPMove * tot * pp : InpBasketTP * Scale()); }
double SLdollars(double tot, double pp) { return(InpSLMove > 0 ? InpSLMove * tot * pp : InpBasketSL * Scale()); }
double PerPrice() // $ per 1.00 of price per 1 lot
  {
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_LOSS), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0) tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   return(ts > 0 ? tv / ts : 0);
  }

int OpenDir(int &n, double &pl)
  {
   n = 0; pl = 0; int dir = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      n++;
      pl += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP) + EntryCommission(PositionGetInteger(POSITION_IDENTIFIER));
      dir = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
     }
   return(dir);
  }
double EntryCommission(long posId)
  {
   double c = 0;
   if(HistorySelectByPosition(posId))
      for(int i = HistoryDealsTotal() - 1; i >= 0; i--) { ulong d = HistoryDealGetTicket(i); if(d > 0) c += HistoryDealGetDouble(d, DEAL_COMMISSION); }
   return(c);
  }

double EMAat(int h) { double a[1]; if(CopyBuffer(h, 0, 1, 1, a) != 1) return(0); return(a[0]); }
int TrendOf(int h, ENUM_TIMEFRAMES tf) { double e = EMAat(h), c = iClose(_Symbol, tf, 1); if(e <= 0 || c <= 0) return(0); return(c > e ? 1 : -1); }

int PickDir(string &why)
  {
   switch(InpDir)
     {
      case BC_BUY:  why = "buy only"; return(1);
      case BC_SELL: why = "sell only"; return(-1);
      case BC_ALT:  why = "alternate"; return(gAlt);
      case BC_TREND1H: { int t = TrendOf(hE60, PERIOD_H1); why = t > 0 ? "1h trend up" : t < 0 ? "1h trend down" : "waiting for data"; return(t); }
      case BC_LAST1M:  { double o = iOpen(_Symbol, PERIOD_M1, 1), c = iClose(_Symbol, PERIOD_M1, 1); if(o <= 0) { why = "waiting for data"; return(0); } why = c >= o ? "last 1m green" : "last 1m red"; return(c >= o ? 1 : -1); }
      case BC_TREND:
        {
         int a = TrendOf(hE15, PERIOD_M15), b = TrendOf(hE60, PERIOD_H1);
         if(a != 0 && a == b) { why = a > 0 ? "15m+1h trend up" : "15m+1h trend down"; return(a); }
         why = "waiting: 15m and 1h trends disagree"; return(0);
        }
     }
   return(0);
  }

void CloseAll(string why)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(!trade.PositionClose(t)) gErr = "close failed: " + trade.ResultRetcodeDescription();
     }
   Print("GoldStack: closed stack (", why, ")");
  }

bool OpenStack(int dir)
  {
   double lot = LotEach();
   int k = MathMax(1, InpPositions);
   double price = dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID), margin = 0;
   if(OrderCalcMargin(dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, lot * k, price, margin) && margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE) * 0.8)
     { gWhy = "not enough free margin for the stack"; return(false); }
   double stop = 0;
   double pp0 = PerPrice(), sl0 = SLdollars(lot * k, pp0);
   if(InpHardStop && sl0 > 0 && pp0 > 0)
     {
      double mv = sl0 / (lot * k * pp0);
      stop = NormalizeDouble(dir > 0 ? price - mv : price + mv, _Digits);
      if(stop <= 0) stop = 0;
     }
   int ok = 0;
   for(int i = 0; i < k; i++)
     {
      bool r = dir > 0 ? trade.Buy(lot, _Symbol, 0, stop, 0, "GoldStack") : trade.Sell(lot, _Symbol, 0, stop, 0, "GoldStack");
      if(r && (trade.ResultRetcode() == TRADE_RETCODE_DONE || trade.ResultRetcode() == TRADE_RETCODE_PLACED)) ok++;
      else { gErr = StringFormat("%s %.2f failed: %s", dir > 0 ? "BUY" : "SELL", lot, trade.ResultRetcodeDescription()); Print("GoldStack: ", gErr); break; }
     }
   if(ok > 0) gErr = "";
   return(ok > 0);
  }

//+------------------------------------------------------------------+
void Work()
  {
   int n; double pl;
   int dir = OpenDir(n, pl);
   MqlDateTime dt; TimeToStruct(TimeCurrent(), dt);
   if(dt.day_of_year != gDayNum) { gDayNum = dt.day_of_year; gDayStart = AccountInfoDouble(ACCOUNT_BALANCE); }
   double pp = PerPrice(), tot = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     { ulong t = PositionGetTicket(i); if(t > 0 && PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagic) tot += PositionGetDouble(POSITION_VOLUME); }
   if(n > 0 && pp > 0 && tot > 0)
     {
      double tp = TPdollars(tot, pp), sl = SLdollars(tot, pp);
      if(pl >= tp)                 { CloseAll(StringFormat("profit %+.2f", pl)); gW++; gNet += pl; gDir = 0; gLastClose = TimeCurrent(); Panel(true); return; }
      if(sl > 0 && pl <= -sl) { CloseAll(StringFormat("loss %+.2f", pl)); gL++; gNet += pl; gDir = 0; gLastClose = TimeCurrent(); Panel(true); return; }
      gDir = dir;
      gWhy = StringFormat("stack: %d trades, %.2f lots, %+.2f (closes at %+.2f or %+.2f)", n, tot, pl, tp, sl > 0 ? -sl : 0.0);
     }
   if(!(TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) && MQLInfoInteger(MQL_TRADE_ALLOWED))) { gWhy = "Algo Trading is OFF - press the Algo Trading button"; Panel(false); return; }
   if(n > 0) { Panel(false); return; }
   if(InpStopBelow > 0 && AccountInfoDouble(ACCOUNT_BALANCE) < InpStopBelow) { gWhy = StringFormat("stopped: balance below %.2f", InpStopBelow); Panel(false); return; }
   if(InpDayLossPct > 0 && gDayStart > 0 && AccountInfoDouble(ACCOUNT_BALANCE) <= gDayStart * (1.0 - InpDayLossPct / 100.0)) { gWhy = StringFormat("stopped for today: lost %.0f%%", InpDayLossPct); Panel(false); return; }
   if(TimeCurrent() - gLastClose < InpPauseSec) { Panel(false); return; }
   long spr = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(InpMaxSpreadPts > 0 && spr > InpMaxSpreadPts) { gWhy = StringFormat("spread %d too wide", (int)spr); Panel(false); return; }
   string why; int d = PickDir(why);
   if(d == 0) { gWhy = why; Panel(false); return; }
   if(OpenStack(d)) { gDir = d; gWhy = "new stack: " + (d > 0 ? "BUY" : "SELL") + " (" + why + ")"; }
   Panel(true);
  }

//+------------------------------------------------------------------+
void Panel(bool force)
  {
   uint now = GetTickCount();
   if(!force && now - gLastPanel < 1000) return;
   gLastPanel = now;
   double today = 0;
   MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0; datetime ds = StructToTime(d);
   if(HistorySelect(ds, TimeCurrent() + 60))
      for(int i = 0; i < HistoryDealsTotal(); i++)
        {
         ulong dl = HistoryDealGetTicket(i);
         if(dl == 0 || HistoryDealGetInteger(dl, DEAL_MAGIC) != InpMagic || HistoryDealGetString(dl, DEAL_SYMBOL) != _Symbol) continue;
         today += HistoryDealGetDouble(dl, DEAL_PROFIT) + HistoryDealGetDouble(dl, DEAL_SWAP) + HistoryDealGetDouble(dl, DEAL_COMMISSION);
        }
   string dirs[6] = {"15m+1h trend", "1h trend", "last 1m candle", "buy only", "sell only", "alternate"};
   string s = StringFormat("GoldStack v1.01 | %s | %d trades x %.2f lot = %.2f lots | close all at +$%.2f / -$%.2f | side: %s\n",
                           _Symbol, InpPositions, LotEach(), LotEach() * InpPositions, InpBasketTP * Scale(), InpBasketSL * Scale(), dirs[(int)InpDir]);
   s += StringFormat("Compounding: %s | start balance %.2f -> now %.2f (x%.2f)\n", InpCompound ? "ON" : "OFF", gB0, AccountInfoDouble(ACCOUNT_BALANCE), Mult());
   s += "Status: " + gWhy + "\n";
   if(gErr != "") s += "Last error: " + gErr + "\n";
   s += StringFormat("Since attached: %d stacks won, %d lost, net %+.2f | Today (all trades of this bot) %+.2f\n", gW, gL, gNet, today);
   Comment(s);
  }
//+------------------------------------------------------------------+
