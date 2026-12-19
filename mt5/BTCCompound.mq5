//+------------------------------------------------------------------+
//|                                                  BTCCompound.mq5 |
//|  BTC basket: opens trades one by one (default 1 per minute, up   |
//|  to 3), closes ALL at +$2 total profit or -$10 total loss, then  |
//|  starts again at once. Compounding: lot and the $2/$10 targets   |
//|  grow with the balance.                                          |
//+------------------------------------------------------------------+
#property copyright "BTCCompound"
#property version   "1.00"
#property description "Basket of BTC trades: closes all at +$2 or -$10 together, then starts again. Unlimited, continuous."
#property description "Compounding: lot and targets grow as the balance grows (and shrink when it falls)."
#include <Trade\Trade.mqh>

enum ENUM_BC_DIR
  {
   BC_TREND   = 0, // 15m and 1h trend agree (waits otherwise)
   BC_TREND1H = 1, // 1-hour trend
   BC_LAST1M  = 2, // Last 1-minute candle
   BC_BUY     = 3, // Buy only
   BC_SELL    = 4, // Sell only
   BC_ALT     = 5  // Alternate: buy basket, then sell basket
  };

input group "=== Basket ==="
input double InpLot        = 0.01;      // Lot per trade (at the starting balance)
input int    InpMaxTrades  = 3;         // Trades per basket
input int    InpAddSeconds = 60;        // Add the next trade every ... seconds
input double InpBasketTP   = 2.0;       // Close all at this total profit ($, at the starting balance)
input double InpBasketSL   = 10.0;      // Close all at this total loss ($, at the starting balance)
input ENUM_BC_DIR InpDir   = BC_TREND;  // How to choose BUY or SELL
input int    InpEMA        = 50;        // EMA period for the trend modes

input group "=== Compounding ==="
input bool   InpCompound   = true;      // Grow lot and targets with the balance
input double InpStartBalance = 0;       // Starting balance for compounding (0 = balance when first attached)

input group "=== Safety (optional) ==="
input int    InpMaxSpreadPts = 0;       // Max spread in points (0 = no limit)
input double InpStopBelow    = 0;       // Stop trading if balance falls below ($, 0 = never)
input bool   InpHardStop     = true;    // Broker stop on each trade at the full basket loss (protects if MT5 disconnects)
input long   InpMagic        = 777000;  // Magic number

CTrade   trade;
int      hE15 = INVALID_HANDLE, hE60 = INVALID_HANDLE;
datetime gLastAdd = 0, gStart = 0;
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
   if(hE15 == INVALID_HANDLE || hE60 == INVALID_HANDLE) { Print("BTCCompound: cannot create EMA"); return(INIT_FAILED); }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(500);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.LogLevel(LOG_LEVEL_ERRORS);
   GVKEY = "BC_B0_" + (string)InpMagic + "_" + _Symbol;
   if(InpStartBalance > 0) gB0 = InpStartBalance;
   else if(GlobalVariableCheck(GVKEY)) gB0 = GlobalVariableGet(GVKEY);
   else { gB0 = AccountInfoDouble(ACCOUNT_BALANCE); GlobalVariableSet(GVKEY, gB0); }
   gStart = TimeCurrent();
   // a basket that was already open keeps its direction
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
double LotNow()
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lot = InpLot * Mult();
   if(step > 0) lot = MathFloor(lot / step + 1e-9) * step;
   return(NormalizeDouble(MathMax(mn, MathMin(mx, lot)), 3));
  }
// the $ targets follow the lot actually used, so +$2 / -$10 always means the same price move
double Scale() { return(InpLot > 0 ? LotNow() / InpLot : 1.0); }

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
   Print("BTCCompound: closed basket (", why, ")");
  }

bool OpenOne(int dir)
  {
   double lot = LotNow();
   double price = dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID), margin = 0;
   if(OrderCalcMargin(dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, lot, price, margin) && margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE))
     { gWhy = "not enough free margin"; return(false); }
   double stop = 0;
   if(InpHardStop)
     {
      double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_LOSS), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tv <= 0) tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
      if(tv > 0 && ts > 0)
        {
         double dist = InpBasketSL * Scale() / (lot * tv / ts);          // price move that loses the whole basket SL on this one trade
         stop = NormalizeDouble(dir > 0 ? price - dist : price + dist, _Digits);
         if(stop <= 0) stop = 0;
        }
     }
   bool ok = dir > 0 ? trade.Buy(lot, _Symbol, 0, stop, 0, "BTCCompound") : trade.Sell(lot, _Symbol, 0, stop, 0, "BTCCompound");
   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
     { gErr = StringFormat("%s %.2f failed: %s", dir > 0 ? "BUY" : "SELL", lot, trade.ResultRetcodeDescription()); Print("BTCCompound: ", gErr); return(false); }
   gErr = ""; gLastAdd = TimeCurrent();
   return(true);
  }

//+------------------------------------------------------------------+
void Work()
  {
   int n; double pl;
   int dir = OpenDir(n, pl);
   double tp = InpBasketTP * Scale(), sl = InpBasketSL * Scale();
   if(n > 0)
     {
      if(pl >= tp)  { CloseAll(StringFormat("profit %+.2f", pl)); gW++; gNet += pl; gDir = 0; if(InpDir == BC_ALT) gAlt = -gAlt; Panel(true); return; }
      if(pl <= -sl) { CloseAll(StringFormat("loss %+.2f", pl)); gL++; gNet += pl; gDir = 0; if(InpDir == BC_ALT) gAlt = -gAlt; Panel(true); return; }
      gDir = dir;
      gWhy = StringFormat("basket: %d/%d trades, %+.2f (closes at %+.2f or %+.2f)", n, InpMaxTrades, pl, tp, -sl);
     }
   if(!(TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) && MQLInfoInteger(MQL_TRADE_ALLOWED))) { gWhy = "Algo Trading is OFF - press the Algo Trading button"; Panel(false); return; }
   if(InpStopBelow > 0 && AccountInfoDouble(ACCOUNT_BALANCE) < InpStopBelow && n == 0) { gWhy = StringFormat("stopped: balance below %.2f", InpStopBelow); Panel(false); return; }
   if(n >= InpMaxTrades) { Panel(false); return; }
   if(n > 0 && TimeCurrent() - gLastAdd < InpAddSeconds) { Panel(false); return; }
   long spr = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(InpMaxSpreadPts > 0 && spr > InpMaxSpreadPts) { gWhy = StringFormat("spread %d too wide", (int)spr); Panel(false); return; }

   if(n == 0)
     {
      string why; int d = PickDir(why);
      if(d == 0) { gWhy = why; Panel(false); return; }
      if(OpenOne(d)) { gDir = d; gWhy = "new basket: " + (d > 0 ? "BUY" : "SELL") + " (" + why + ")"; }
     }
   else if(gDir != 0) OpenOne(gDir);                 // every added trade goes the same way as the basket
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
   string s = StringFormat("BTCCompound v1.00 | %s | lot %.2f x up to %d (1 per %ds) | close all at +%.2f / -%.2f | side: %s\n",
                           _Symbol, LotNow(), InpMaxTrades, InpAddSeconds, InpBasketTP * Scale(), InpBasketSL * Scale(), dirs[(int)InpDir]);
   s += StringFormat("Compounding: %s | start balance %.2f -> now %.2f (x%.2f)\n", InpCompound ? "ON" : "OFF", gB0, AccountInfoDouble(ACCOUNT_BALANCE), Mult());
   s += "Status: " + gWhy + "\n";
   if(gErr != "") s += "Last error: " + gErr + "\n";
   s += StringFormat("Since attached: %d baskets won, %d lost, net %+.2f | Today (all trades of this bot) %+.2f\n", gW, gL, gNet, today);
   Comment(s);
  }
//+------------------------------------------------------------------+
