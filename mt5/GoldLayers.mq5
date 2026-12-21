//+------------------------------------------------------------------+
//|                                                  GoldLayers.mq5  |
//|  Layers of stop orders on BOTH sides, refreshed every candle:    |
//|  - N buy-stops above the price, N sell-stops below it            |
//|    (first one "First" away, then one every "Gap")                |
//|  - several orders at each level if you want                      |
//|  - small take profits (layer 1 / 2 / 3: 0.40 / 0.50 / 0.60)      |
//|  - stop loss optional (0 = none) + basket protections            |
//|  Every new candle the unfilled orders are moved to the new price |
//+------------------------------------------------------------------+
#property copyright "GoldLayers"
#property version   "1.01"
#property description "Stop-order layers on both sides of gold, moved every candle, small take profits. Tick-by-tick tests on real gold ticks lost money in every setting - demo first, tiny lots."
#include <Trade\Trade.mqh>

input group "=== Layers ==="
input ENUM_TIMEFRAMES InpTF   = PERIOD_M1;  // Move the layers at every candle of
input int    InpLayers        = 3;          // Stop orders on EACH side
input int    InpPerLevel      = 1;          // Orders at each level
input double InpFirst         = 0.30;       // First order this far from the price ($)
input double InpGap           = 0.30;       // Then one every ... ($)
input double InpLot           = 0.01;       // Lot per order
input bool   InpTrendOnly     = false;      // Only the 15-minute trend side (buy-stops in up-trend, sell-stops in down-trend)
input group "=== Exits ==="
input double InpTP1           = 0.40;       // Take profit of layer 1 ($ move)
input double InpTP2           = 0.50;       // Take profit of layer 2
input double InpTP3           = 0.60;       // Take profit of layer 3 (more layers repeat 1-2-3)
input double InpSL            = 3.0;        // Stop loss ($ move, 0 = none). 0 = the "no stop" design wipes the account in a trend
input group "=== Protection ==="
input int    InpMaxOpen       = 12;         // No new orders while this many trades are open
input double InpMaxFloatLoss  = 30;          // Close everything when open trades lose this much ($, 0 = off)
input double InpBasketProfit  = 0;          // Close everything when all open trades together make this much ($, 0 = off)
input double InpDayLossStop   = 30;          // Stop for the day after this loss ($, 0 = off)
input int    InpMaxSpreadPts  = 0;          // Don't place layers when the spread is above (points, 0 = no limit)
input bool   InpFridayClose   = true;       // Close everything on Friday at the hour below (server time)
input int    InpFridayHour    = 20;         // Friday close hour (server time)
input long   InpMagic         = 606060;     // Magic number

CTrade   trade;
int      hE15 = INVALID_HANDLE;
datetime gBar = 0;
string   gWhy = "starting", gErr = "";
int      gTPs = 0, gSLs = 0, gDay = -1;
double   gWorst = 0, gDayClosed = 0;

//+------------------------------------------------------------------+
int OnInit()
  {
   if(InpLayers < 1 || InpLayers > 20 || InpPerLevel < 1 || InpPerLevel > 10 || InpLot <= 0 || InpFirst <= 0 || InpGap <= 0) { Print("GoldLayers: check layers, orders per level, lot, first and gap"); return(INIT_PARAMETERS_INCORRECT); }
   hE15 = iMA(_Symbol, PERIOD_M15, 50, 0, MODE_EMA, PRICE_CLOSE);
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(30);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.LogLevel(LOG_LEVEL_ERRORS);
   EventSetTimer(1);
   return(INIT_SUCCEEDED);
  }
void OnDeinit(const int reason) { EventKillTimer(); if(hE15 != INVALID_HANDLE) IndicatorRelease(hE15); Comment(""); }
void OnTimer() { Work(); }
void OnTick()  { Work(); }

double TPof(int level) { int k = level % 3; return k == 0 ? InpTP1 : (k == 1 ? InpTP2 : InpTP3); }
int Trend15()
  {
   if(hE15 == INVALID_HANDLE) return 0;
   double e[1]; if(CopyBuffer(hE15, 0, 1, 1, e) != 1) return 0;
   double c = iClose(_Symbol, PERIOD_M15, 1); if(c <= 0) return 0;
   return c > e[0] ? 1 : -1;
  }
double Floating(int &n)
  {
   double f = 0; n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      n++; f += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
     }
   return f;
  }
void DeletePending(int type = -1)
  {
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong t = OrderGetTicket(i);
      if(t == 0 || OrderGetString(ORDER_SYMBOL) != _Symbol || OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      if(type >= 0 && OrderGetInteger(ORDER_TYPE) != type) continue;
      trade.OrderDelete(t);
     }
  }
void CloseAll(string why)
  {
   DeletePending();
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(!trade.PositionClose(t)) gErr = "close failed: " + trade.ResultRetcodeDescription();
     }
   Print("GoldLayers: closed everything (", why, ")");
  }
int PendingCount()
  {
   int c = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong t = OrderGetTicket(i);
      if(t != 0 && OrderGetString(ORDER_SYMBOL) == _Symbol && OrderGetInteger(ORDER_MAGIC) == InpMagic) c++;
     }
   return c;
  }
double TodayClosed()
  {
   MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0;
   double s = 0;
   if(HistorySelect(StructToTime(d), TimeCurrent() + 60))
      for(int i = 0; i < HistoryDealsTotal(); i++)
        {
         ulong k = HistoryDealGetTicket(i);
         if(k == 0 || HistoryDealGetInteger(k, DEAL_MAGIC) != InpMagic || HistoryDealGetString(k, DEAL_SYMBOL) != _Symbol) continue;
         s += HistoryDealGetDouble(k, DEAL_PROFIT) + HistoryDealGetDouble(k, DEAL_SWAP) + HistoryDealGetDouble(k, DEAL_COMMISSION);
        }
   return s;
  }

// place or move the stop orders of one side to the new prices
void Layer(int side)
  {
   ENUM_ORDER_TYPE type = side > 0 ? ORDER_TYPE_BUY_STOP : ORDER_TYPE_SELL_STOP;
   // existing orders of this side, nearest to the price first
   ulong tk[]; double pr[]; int n = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong t = OrderGetTicket(i);
      if(t == 0 || OrderGetString(ORDER_SYMBOL) != _Symbol || OrderGetInteger(ORDER_MAGIC) != InpMagic || OrderGetInteger(ORDER_TYPE) != type) continue;
      ArrayResize(tk, n + 1); ArrayResize(pr, n + 1); tk[n] = t; pr[n] = OrderGetDouble(ORDER_PRICE_OPEN); n++;
     }
   for(int a = 0; a < n; a++) for(int b = a + 1; b < n; b++)
      if((side > 0 && pr[b] < pr[a]) || (side < 0 && pr[b] > pr[a])) { double x = pr[a]; pr[a] = pr[b]; pr[b] = x; ulong y = tk[a]; tk[a] = tk[b]; tk[b] = y; }
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), pt = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double minD = (MathMax((double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL), (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL)) + 1) * pt;
   int want = InpLayers * InpPerLevel, k = 0;
   for(int lv = 0; lv < InpLayers; lv++)
      for(int c = 0; c < InpPerLevel; c++, k++)
        {
         double dist = MathMax(InpFirst + lv * InpGap, minD);
         double price = side > 0 ? ask + dist : bid - dist;
         double tpd = MathMax(TPof(lv), minD), sld = InpSL > 0 ? MathMax(InpSL, minD) : 0;
         price = NormalizeDouble(price, _Digits);
         double tp = NormalizeDouble(price + side * tpd, _Digits), sl = sld > 0 ? NormalizeDouble(price - side * sld, _Digits) : 0;
         bool ok;
         if(k < n) ok = MathAbs(pr[k] - price) < pt / 2 ? true : trade.OrderModify(tk[k], price, sl, tp, ORDER_TIME_GTC, 0);
         else ok = side > 0 ? trade.BuyStop(InpLot, price, _Symbol, sl, tp, ORDER_TIME_GTC, 0, "GL") : trade.SellStop(InpLot, price, _Symbol, sl, tp, ORDER_TIME_GTC, 0, "GL");
         if(!ok) gErr = (side > 0 ? "buy-stop " : "sell-stop ") + trade.ResultRetcodeDescription();
        }
   for(int i = want; i < n; i++) trade.OrderDelete(tk[i]);      // extra orders (settings changed)
  }

void Work()
  {
   MqlDateTime t; TimeToStruct(TimeCurrent(), t);
   if(t.day_of_year != gDay) { gDay = t.day_of_year; gTPs = 0; gSLs = 0; gWorst = 0; }
   int n; double fl = Floating(n);
   if(fl < gWorst) gWorst = fl;
   // protections
   if(InpFridayClose && t.day_of_week == 5 && t.hour >= InpFridayHour)
     { if(n > 0 || PendingCount() > 0) CloseAll("Friday close"); gWhy = "Friday close - waiting for the new week"; Panel(n, fl); return; }
   if(InpMaxFloatLoss > 0 && fl <= -InpMaxFloatLoss) { CloseAll(StringFormat("open loss %.2f reached the limit", fl)); gWhy = "open-loss limit hit: everything closed"; Panel(0, 0); return; }
   if(InpBasketProfit > 0 && n >= 2 && fl >= InpBasketProfit) { CloseAll(StringFormat("all open trades together +%.2f", fl)); Panel(0, 0); return; }
   if(!(TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) && MQLInfoInteger(MQL_TRADE_ALLOWED))) { gWhy = "Algo Trading is OFF - press the Algo Trading button"; Panel(n, fl); return; }
   if(InpDayLossStop > 0 && TodayClosed() + fl <= -InpDayLossStop) { DeletePending(); gWhy = StringFormat("stopped for today: loss reached %.2f", InpDayLossStop); Panel(n, fl); return; }
   if(n >= InpMaxOpen) { DeletePending(); gWhy = StringFormat("%d trades open (max %d): no new orders", n, InpMaxOpen); Panel(n, fl); return; }
   // move / place the layers once per candle
   datetime bar = iTime(_Symbol, InpTF, 0);
   if(bar == gBar) { Panel(n, fl); return; }
   long spr = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(InpMaxSpreadPts > 0 && spr > InpMaxSpreadPts) { DeletePending(); gWhy = StringFormat("spread %d points too wide - no layers this candle", (int)spr); gBar = bar; Panel(n, fl); return; }
   gBar = bar; gErr = "";
   int tr = InpTrendOnly ? Trend15() : 0;
   if(tr >= 0) Layer(1); else DeletePending((int)ORDER_TYPE_BUY_STOP);
   if(tr <= 0) Layer(-1); else DeletePending((int)ORDER_TYPE_SELL_STOP);
   gWhy = StringFormat("layers moved at %02d:%02d", t.hour, t.min);
   Panel(n, fl);
  }

// count take profits and stops of the day
void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &req, const MqlTradeResult &res)
  {
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD || !HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetInteger(trans.deal, DEAL_MAGIC) != InpMagic || HistoryDealGetString(trans.deal, DEAL_SYMBOL) != _Symbol) return;
   if(HistoryDealGetInteger(trans.deal, DEAL_ENTRY) != DEAL_ENTRY_OUT) return;
   long r = HistoryDealGetInteger(trans.deal, DEAL_REASON);
   if(r == DEAL_REASON_TP) gTPs++; else if(r == DEAL_REASON_SL) gSLs++;
  }

void Panel(int n, double fl)
  {
   int pb = 0, ps = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong t = OrderGetTicket(i);
      if(t == 0 || OrderGetString(ORDER_SYMBOL) != _Symbol || OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      if(OrderGetInteger(ORDER_TYPE) == ORDER_TYPE_BUY_STOP) pb++; else if(OrderGetInteger(ORDER_TYPE) == ORDER_TYPE_SELL_STOP) ps++;
     }
   string s = StringFormat("GoldLayers v1.00 | %s | %d layers x %d each side, first %.2f, gap %.2f | TP %.2f/%.2f/%.2f | SL %s | lot %.2f | every %s candle\n",
                           _Symbol, InpLayers, InpPerLevel, InpFirst, InpGap, InpTP1, InpTP2, InpTP3, InpSL > 0 ? DoubleToString(InpSL, 2) : "none", InpLot, EnumToString(InpTF));
   s += StringFormat("Waiting orders: %d buy-stops above, %d sell-stops below | open trades %d (max %d), open P/L %+.2f\n", pb, ps, n, InpMaxOpen, fl);
   s += "Status: " + gWhy + "\n";
   if(gErr != "") s += "Last error: " + gErr + "\n";
   s += StringFormat("Today: %d take profits, %d stops | closed P/L %+.2f | worst open loss %.2f\n", gTPs, gSLs, TodayClosed(), gWorst);
   Comment(s);
  }
//+------------------------------------------------------------------+
