//+------------------------------------------------------------------+
//| Candle5.mq5  v4 - DEMO ONLY                                      |
//| Every new candle (1 minute by default) it opens 5 trades.        |
//| All open trades close together when their total profit reaches  |
//| the target, or their total loss reaches the stop.                |
//| While the target has not been hit, each new candle's trades use  |
//| a slightly bigger lot (0.01, 0.02, ... up to the max lot), and   |
//| after the basket closes it goes back to the starting lot.        |
//| After a stopped basket: recovery mode (slightly bigger lots, a   |
//| target that wins the loss back in chunks, a slightly wider stop) |
//| until the loss is repaid, then back to the basic settings.       |
//| No doubling, no hedge trades.                                    |
//| It refuses to run on a real account.                             |
//+------------------------------------------------------------------+
#property copyright "Candle5 (demo only)"
#property version   "4.00"
#property description "DEMO ONLY. 5 trades every candle; closes them all at the total profit target or total stop."
#property description "While the target is not hit, each new candle uses a slightly bigger lot (up to a max), then resets."

#include <Trade\Trade.mqh>

enum ENUM_DIR
  {
   DIR_LAST  = 0, // Same way as the last candle
   DIR_TREND = 1, // Same way as the EMA 50 trend
   DIR_BOTH  = 2  // Both ways (buys and sells)
  };

input group "Every candle"
input ENUM_TIMEFRAMES InpTf              = PERIOD_M1; // Candle timeframe
input int             InpTradesPerCandle = 5;         // Trades per candle
input ENUM_DIR        InpDir             = DIR_LAST;  // Which way to trade
input int             InpMaxOpen         = 25;        // Max open trades
input double          InpMaxSpreadMoney  = 0.50;      // Skip a candle if the spread per 0.01 lot costs more than this

input group "Lots"
input double          InpLots            = 0.01;      // Starting lots per trade
input double          InpLotStep         = 0.01;      // Add this to the lot on each new candle while the target is not hit (0 = off)
input double          InpMaxLots         = 0.05;      // Max lots per trade

input group "Close all"
input double          InpTargetMoney     = 1.0;       // Close ALL at this total profit
input double          InpStopMoney       = 15.0;      // Close ALL at this total loss

input group "After a loss (recovery mode)"
input bool            InpRecovery        = true;      // Win back a stopped basket's loss, then go back to basics
input double          InpRecLots         = 0.02;      // Starting lots per trade while recovering
input double          InpRecMaxLots      = 0.06;      // Max lots per trade while recovering
input double          InpRecChunk        = 5.0;       // Win back up to this much of the loss per basket (target = normal target + this)
input double          InpRecStop         = 20.0;      // Close ALL at this total loss while recovering
input double          InpRecGiveUp       = 60.0;      // If the loss to win back grows past this, accept it and go back to basics

input long            InpMagic           = 515151;    // Magic number

CTrade   trade;
datetime g_lastBar = 0;
int      g_ema = INVALID_HANDLE;
bool     g_flip = false;
int      g_won = 0, g_lost = 0;
double   g_net = 0;
int      g_candles = 0;    // candles that added trades to the open basket
double   g_debt = 0;       // loss still to win back (recovery mode while > 0)
int      g_recovered = 0, g_gaveUp = 0;

string GVN() { return "C5_" + IntegerToString(InpMagic) + "_debt"; }
bool   Recovering() { return InpRecovery && g_debt > 0; }
double TargetNow() { return InpTargetMoney + (Recovering() ? MathMin(g_debt, InpRecChunk) : 0); }
double StopNow() { return Recovering() ? InpRecStop : InpStopMoney; }

int OnInit()
  {
   if(AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL)
     {
      Print("Candle5 is DEMO ONLY and will not run on a real account.");
      Alert("Candle5 is DEMO ONLY and will not run on a real account.");
      return INIT_FAILED;
     }
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("Candle5 WARNING: not a hedging account, trades will merge into one position.");
   g_ema = iMA(_Symbol, InpTf, 50, 0, MODE_EMA, PRICE_CLOSE);
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(50);
   g_lastBar = iTime(_Symbol, InpTf, 0);
   if(GlobalVariableCheck(GVN())) g_debt = GlobalVariableGet(GVN());   // keep the recovery state across restarts
   int n; double dummy;
   if(Basket(n, dummy) != 0 || n > 0) g_candles = 1;  // a basket from before a restart: continue one step up
   EventSetTimer(1);
   Print("Candle5 v4 started on ", _Symbol, " ", EnumToString(InpTf), ": ", InpTradesPerCandle, " trades per candle, lots ",
         DoubleToString(InpLots, 2), " +", DoubleToString(InpLotStep, 2), " per candle up to ", DoubleToString(InpMaxLots, 2),
         ", close all at +", DoubleToString(InpTargetMoney, 2), " / -", DoubleToString(InpStopMoney, 2));
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason)
  {
   EventKillTimer();
   if(g_ema != INVALID_HANDLE) IndicatorRelease(g_ema);
   Comment("");
  }

bool Mine(ulong t)
  {
   return t != 0 && PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagic;
  }

double Basket(int &n, double &lots)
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

double NormLots(double lots)
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   double v = MathFloor(lots / step + 1e-9) * step;
   if(v < mn) v = mn;
   if(v > mx) v = mx;
   return NormalizeDouble(v, 2);
  }

void CloseAll(string why, double total)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(Mine(t)) trade.PositionClose(t);
     }
   g_net += total;
   if(total > 0)
     {
      g_won++;
      if(g_debt > 0)
        {
         g_debt -= total;
         if(g_debt <= 0) { g_debt = 0; g_recovered++; Print("Candle5: loss fully won back, back to basics"); }
        }
     }
   else
     {
      g_lost++;
      if(InpRecovery)
        {
         g_debt += -total;
         if(g_debt > InpRecGiveUp)
           {
            Print("Candle5: loss to win back (", DoubleToString(g_debt, 2), ") is past ", DoubleToString(InpRecGiveUp, 2), ", accepting it and going back to basics");
            g_debt = 0; g_gaveUp++;
           }
        }
     }
   GlobalVariableSet(GVN(), g_debt);
   g_candles = 0;
   Print("Candle5: ", why, ", closed all at ", DoubleToString(total, 2),
         Recovering() ? ". Recovery mode: " + DoubleToString(g_debt, 2) + " to win back" : ". Normal mode");
  }

void CheckBasket()
  {
   int n; double lots;
   double p = Basket(n, lots);
   if(n == 0) { g_candles = 0; return; }
   if(p >= TargetNow()) { CloseAll("target reached", p); return; }
   if(StopNow() > 0 && p <= -StopNow()) CloseAll("STOP reached", p);
  }

int Direction()
  {
   if(InpDir == DIR_BOTH) { g_flip = !g_flip; return g_flip ? 1 : -1; }
   if(InpDir == DIR_TREND)
     {
      double e[];
      if(CopyBuffer(g_ema, 0, 1, 1, e) != 1) return 0;
      double c = iClose(_Symbol, InpTf, 1);
      return c > e[0] ? 1 : (c < e[0] ? -1 : 0);
     }
   double o = iOpen(_Symbol, InpTf, 1), c = iClose(_Symbol, InpTf, 1);
   return c > o ? 1 : (c < o ? -1 : 0);
  }

void OnTick()
  {
   CheckBasket();
   datetime t0 = iTime(_Symbol, InpTf, 0);
   if(t0 == 0 || t0 == g_lastBar) return;
   g_lastBar = t0;

   int n; double openLots;
   Basket(n, openLots);
   int room = InpMaxOpen - n;
   if(room <= 0) return;
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0 || ts <= 0) return;
   double spread001 = (SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID)) * tv / ts * 0.01;
   if(spread001 > InpMaxSpreadMoney) { Print("Candle5: spread costs ", DoubleToString(spread001, 2), " per 0.01 lot, skipping this candle"); return; }
   int dir = Direction();
   if(dir == 0) return;

   // target not hit yet on the open basket: this candle's trades are one step bigger
   if(n == 0) g_candles = 0;
   double startLots = Recovering() ? InpRecLots : InpLots, maxLots = Recovering() ? InpRecMaxLots : InpMaxLots;
   double lots = NormLots(MathMin(startLots + InpLotStep * g_candles, maxLots));
   int k = MathMin(InpTradesPerCandle, room);
   int ok = 0;
   for(int i = 0; i < k; i++)
     {
      bool r = dir > 0 ? trade.Buy(lots, _Symbol, 0, 0, 0, "Candle5") : trade.Sell(lots, _Symbol, 0, 0, 0, "Candle5");
      uint rc = trade.ResultRetcode();
      if(r && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED)) ok++;
      else { Print("Candle5: order failed: ", rc, " ", trade.ResultRetcodeDescription()); break; }
     }
   if(ok > 0)
     {
      g_candles++;
      Print("Candle5: ", ok, " x ", dir > 0 ? "BUY " : "SELL ", DoubleToString(lots, 2), " lots", n > 0 ? " (target not hit yet, lot stepped up)" : "");
     }
  }

void OnTimer()
  {
   CheckBasket();
   int n; double lots;
   double p = Basket(n, lots);
   double nextLots = MathMin((Recovering() ? InpRecLots : InpLots) + InpLotStep * (n > 0 ? g_candles : 0), Recovering() ? InpRecMaxLots : InpMaxLots);
   Comment("Candle5 v4 (DEMO ONLY)  ", _Symbol, " ", EnumToString(InpTf), "   close all at +", DoubleToString(TargetNow(), 2),
           " / -", DoubleToString(StopNow(), 2), Recovering() ? "   RECOVERY MODE: " + DoubleToString(g_debt, 2) + " to win back" : "   normal mode", "\n",
           "Open: ", n, " trades, ", DoubleToString(lots, 2), " lots, profit ", DoubleToString(p, 2), "   next candle: ",
           DoubleToString(nextLots, 2), " lots\n",
           "Since start: ", g_won, " baskets won, ", g_lost, " stopped, ", g_recovered, " losses won back, ", g_gaveUp, " accepted, net ", DoubleToString(g_net, 2));
  }
//+------------------------------------------------------------------+
