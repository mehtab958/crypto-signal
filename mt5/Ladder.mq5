//+------------------------------------------------------------------+
//| Ladder.mq5 - DEMO ONLY                                           |
//| A ladder of buy stops above and sell stops below the price,      |
//| equally spaced, with the lot doubling every few levels           |
//| (0.01, 0.01, 0.02, 0.02, ... 5.12, 5.12 by default).             |
//| When the total profit of the open trades reaches the target (or  |
//| the total loss reaches the stop), everything is closed, the rest |
//| of the ladder is deleted and a new ladder is placed.             |
//| Safety exits: close all when both sides are filled (locked, the  |
//| total can no longer move) or when a cycle lasts too long.        |
//| This is a martingale ladder. It refuses to run on a real account.|
//+------------------------------------------------------------------+
#property copyright "Ladder (demo only)"
#property version   "1.10"
#property description "DEMO ONLY. Stop-order ladder with doubling lots; closes all at a total profit target or stop, then restarts."
#property description "Refuses to run on a real account."

#include <Trade\Trade.mqh>

input group "Ladder"
input double InpGap         = 8.0;    // Gap between orders (in price; the video used 4 points on US Tech 100)
input int    InpLevels      = 20;     // Orders on each side
input double InpLots        = 0.01;   // First lot
input int    InpDoubleEvery = 2;      // Double the lot every N levels
input double InpMaxLots     = 5.12;   // Max lot per order

input group "Close all"
input double InpTargetMoney = 20.0;   // Close ALL at this total profit (the video used about 10)
input double InpStopMoney   = 0.0;    // Close ALL at this total loss (0 = off)

input group "Safety exits"
input int    InpLockLevels  = 20;     // Close ALL when both sides have this many orders filled (0 = off)
input double InpMaxHours    = 6.0;    // Close ALL when a cycle has been open this many hours (0 = off)

input long   InpMagic       = 616161; // Magic number

CTrade trade;
int    g_won = 0, g_lost = 0, g_locked = 0, g_timed = 0;
double g_net = 0, g_maxLots = 0;
datetime g_lastPlace = 0;

int OnInit()
  {
   if(AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL)
     {
      Print("Ladder is DEMO ONLY and will not run on a real account.");
      Alert("Ladder is DEMO ONLY and will not run on a real account.");
      return INIT_FAILED;
     }
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("Ladder WARNING: not a hedging account, buys and sells will cancel each other out.");
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(50);
   EventSetTimer(1);
   Print("Ladder started on ", _Symbol, ": ", InpLevels, " orders each side, gap ", DoubleToString(InpGap, 2), ", lots from ",
         DoubleToString(InpLots, 2), " doubling every ", InpDoubleEvery, " up to ", DoubleToString(InpMaxLots, 2),
         ", close all at +", DoubleToString(InpTargetMoney, 2), InpStopMoney > 0 ? " / -" + DoubleToString(InpStopMoney, 2) : " (no stop)");
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason) { EventKillTimer(); Comment(""); }

double NormLots(double lots)
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   double v = MathFloor(lots / step + 1e-9) * step;
   if(v < mn) v = mn;
   if(v > mx) v = mx;
   return NormalizeDouble(v, 2);
  }

double LevelLots(int i)
  {
   int every = InpDoubleEvery < 1 ? 1 : InpDoubleEvery;
   int doublings = i / every;                       // whole doublings only: 0,0,1,1,2,2,...
   return NormLots(MathMin(InpLots * MathPow(2.0, doublings), InpMaxLots));
  }

int g_buys = 0, g_sells = 0;
datetime g_first = 0;

int Positions(double &profit, double &buyLots, double &sellLots)
  {
   int n = 0; profit = 0; buyLots = 0; sellLots = 0; g_buys = 0; g_sells = 0; g_first = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      profit += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) { buyLots += PositionGetDouble(POSITION_VOLUME); g_buys++; }
      else { sellLots += PositionGetDouble(POSITION_VOLUME); g_sells++; }
      datetime ot = (datetime)PositionGetInteger(POSITION_TIME);
      if(g_first == 0 || ot < g_first) g_first = ot;
      n++;
     }
   return n;
  }

int PendingCount()
  {
   int n = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong t = OrderGetTicket(i);
      if(t != 0 && OrderGetInteger(ORDER_MAGIC) == InpMagic && OrderGetString(ORDER_SYMBOL) == _Symbol) n++;
     }
   return n;
  }

void CloseEverything()
  {
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong t = OrderGetTicket(i);
      if(t != 0 && OrderGetInteger(ORDER_MAGIC) == InpMagic && OrderGetString(ORDER_SYMBOL) == _Symbol) trade.OrderDelete(t);
     }
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol) trade.PositionClose(t);
     }
  }

void PlaceLadder()
  {
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0 || bid <= 0) return;
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double minDist = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * point;
   double mid = (ask + bid) / 2.0;
   int ok = 0;
   for(int i = 0; i < InpLevels; i++)
     {
      double lots = LevelLots(i);
      double up = NormalizeDouble(mid + InpGap * (i + 1), digits), dn = NormalizeDouble(mid - InpGap * (i + 1), digits);
      if(up - ask >= minDist && trade.BuyStop(lots, up, _Symbol, 0, 0, ORDER_TIME_GTC, 0, "Ladder")) ok++;
      if(bid - dn >= minDist && trade.SellStop(lots, dn, _Symbol, 0, 0, ORDER_TIME_GTC, 0, "Ladder")) ok++;
     }
   Print("Ladder: placed ", ok, " stop orders around ", DoubleToString(mid, digits));
  }

void Step()
  {
   double profit, buyLots, sellLots;
   int n = Positions(profit, buyLots, sellLots);
   if(buyLots + sellLots > g_maxLots) g_maxLots = buyLots + sellLots;
   if(n > 0 && (profit >= InpTargetMoney || (InpStopMoney > 0 && profit <= -InpStopMoney)))
     {
      CloseEverything();
      g_net += profit;
      if(profit > 0) g_won++; else g_lost++;
      Print("Ladder: ", profit > 0 ? "target" : "STOP", " reached, closed all at ", DoubleToString(profit, 2), ", new ladder next");
      return;
     }
   string why = "";
   if(n > 0 && InpLockLevels > 0 && g_buys >= InpLockLevels && g_sells >= InpLockLevels) { why = "LOCKED (both sides filled)"; g_locked++; }
   else if(n > 0 && InpMaxHours > 0 && g_first > 0 && TimeCurrent() - g_first >= InpMaxHours * 3600) { why = "cycle too long"; g_timed++; }
   if(why != "")
     {
      CloseEverything();
      g_net += profit;
      if(profit > 0) g_won++; else g_lost++;
      Print("Ladder: ", why, ", closed all at ", DoubleToString(profit, 2), ", new ladder next");
      return;
     }
   if(n == 0 && PendingCount() == 0 && TimeCurrent() - g_lastPlace >= 2)
     {
      g_lastPlace = TimeCurrent();
      PlaceLadder();
     }
  }

void OnTick() { Step(); }

void OnTimer()
  {
   Step();
   double profit, buyLots, sellLots;
   int n = Positions(profit, buyLots, sellLots);
   Comment("Ladder (DEMO ONLY)  ", _Symbol, "   close all at +", DoubleToString(InpTargetMoney, 2),
           InpStopMoney > 0 ? " / -" + DoubleToString(InpStopMoney, 2) : "  (no stop)", "\n",
           "Open: ", n, " trades, buy ", DoubleToString(buyLots, 2), " / sell ", DoubleToString(sellLots, 2), " lots, profit ", DoubleToString(profit, 2),
           "   pending ", PendingCount(), "\n",
           "Since start: ", g_won, " won, ", g_lost, " lost (", g_locked, " locked, ", g_timed, " too long), net ", DoubleToString(g_net, 2),
           "   most lots open ", DoubleToString(g_maxLots, 2));
  }
//+------------------------------------------------------------------+
