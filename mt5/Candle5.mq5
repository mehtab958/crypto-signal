//+------------------------------------------------------------------+
//| Candle5.mq5  v2 - DEMO ONLY                                      |
//| Every new candle (1 minute by default) it opens several trades.  |
//| All open trades close together at the total profit target or at |
//| the total stop. Optional: recovery trades, doubling the lots     |
//| after a stopped basket, bigger lots and target on confirmed      |
//| trades. It refuses to run on a real account.                     |
//+------------------------------------------------------------------+
#property copyright "Candle5 (demo only)"
#property version   "2.00"
#property description "DEMO ONLY. Opens trades on every new candle and closes them all at a total profit target or stop."
#property description "Recovery trades, doubling after a loss and bigger lots on confirmed trades can each be switched off."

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
input double          InpLots            = 0.01;      // Starting lots per trade
input ENUM_DIR        InpDir             = DIR_LAST;  // Which way to trade
input int             InpMaxOpen         = 25;        // Max candle trades open (recovery trades not counted)
input double          InpMaxSpreadMoney  = 0.50;      // Skip a candle if the spread per 0.01 lot costs more than this

input group "Close all"
input double          InpTargetMoney     = 1.0;       // Close ALL at this total profit (+ loss being recovered)
input double          InpStopMoney       = 15.0;      // Close ALL at this total loss (x lot multiplier)

input group "Recovery trades"
input double          InpRecoveryStep    = 5.0;       // Add a recovery trade each time the loss grows by this (x lot multiplier)
input int             InpMaxRecovery     = 2;         // Max recovery trades per basket (0 = off)
input double          InpRecoveryFactor  = 2.0;       // Recovery trade size = net open lots x this

input group "Double after a loss"
input bool            InpDoubleAfterLoss = true;      // Double the lots after a stopped basket, and win back its loss
input int             InpMaxDoublings    = 4;         // Max doublings in a row (0.01 -> 0.16), then reset and take the loss

input group "Confirmed trades"
input bool            InpConfirmBoost    = true;      // Bigger lots when the basket is in profit and the candle agrees
input int             InpMaxBoost        = 2;         // Max boost steps (1 = x2, 2 = x4)

input long            InpMagic           = 515151;    // Magic number (recovery trades use this + 1)

CTrade   trade;
datetime g_lastBar = 0;
int      g_ema = INVALID_HANDLE;
bool     g_flip = false;
int      g_won = 0, g_lost = 0, g_gaveUp = 0;
double   g_net = 0;
// basket state (saved in terminal global variables so a restart keeps it)
int      g_level = 0;      // doublings after losses
double   g_debt = 0;       // loss being won back
int      g_rec = 0;        // recovery trades in this basket
int      g_streak = 0;     // confirmed candles in a row
int      g_bboost = 1;     // biggest boost used in this basket (target is multiplied by it)

string GVN(string k) { return "C5_" + IntegerToString(InpMagic) + "_" + k; }
void Save()
  {
   GlobalVariableSet(GVN("level"), g_level); GlobalVariableSet(GVN("debt"), g_debt);
   GlobalVariableSet(GVN("rec"), g_rec); GlobalVariableSet(GVN("streak"), g_streak); GlobalVariableSet(GVN("bboost"), g_bboost);
  }
void Load()
  {
   if(GlobalVariableCheck(GVN("level")))  g_level  = (int)GlobalVariableGet(GVN("level"));
   if(GlobalVariableCheck(GVN("debt")))   g_debt   = GlobalVariableGet(GVN("debt"));
   if(GlobalVariableCheck(GVN("rec")))    g_rec    = (int)GlobalVariableGet(GVN("rec"));
   if(GlobalVariableCheck(GVN("streak"))) g_streak = (int)GlobalVariableGet(GVN("streak"));
   if(GlobalVariableCheck(GVN("bboost"))) g_bboost = MathMax(1, (int)GlobalVariableGet(GVN("bboost")));
  }

double Mult() { return InpDoubleAfterLoss ? MathPow(2.0, g_level) : 1.0; }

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
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(50);
   Load();
   g_lastBar = iTime(_Symbol, InpTf, 0);
   EventSetTimer(1);
   Print("Candle5 v2 started on ", _Symbol, " ", EnumToString(InpTf), ": ", InpTradesPerCandle, " x ", DoubleToString(InpLots, 2),
         " lots per candle, close all at +", DoubleToString(InpTargetMoney, 2), " / -", DoubleToString(InpStopMoney, 2),
         ", recovery ", InpMaxRecovery, ", doubling ", InpDoubleAfterLoss ? "on" : "off", ", confirmed boost ", InpConfirmBoost ? "on" : "off");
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
   if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol) return false;
   long m = PositionGetInteger(POSITION_MAGIC);
   return m == InpMagic || m == InpMagic + 1;
  }

int CandleTrades()
  {
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(Mine(t) && PositionGetInteger(POSITION_MAGIC) == InpMagic) c++;
     }
   return c;
  }

double Basket(int &n, double &netLots)
  {
   double p = 0; n = 0; netLots = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(!Mine(t)) continue;
      p += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      double v = PositionGetDouble(POSITION_VOLUME);
      netLots += PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? v : -v;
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
      g_won++; g_debt = 0; g_level = 0;
     }
   else
     {
      g_lost++;
      if(InpDoubleAfterLoss)
        {
         g_debt += -total; g_level++;
         if(g_level > InpMaxDoublings)
           {
            Print("Candle5: lost after ", InpMaxDoublings, " doublings, resetting to the starting lots and taking the loss");
            g_level = 0; g_debt = 0; g_gaveUp++;
           }
        }
     }
   g_rec = 0; g_streak = 0; g_bboost = 1;
   Save();
   Print("Candle5: ", why, ", closed all at ", DoubleToString(total, 2), ". Next lots x", DoubleToString(Mult(), 0),
         g_debt > 0 ? ", winning back " + DoubleToString(g_debt, 2) : "");
  }

void CheckBasket()
  {
   int n; double netLots;
   double p = Basket(n, netLots);
   if(n == 0) return;
   double m = Mult();
   double target = (InpTargetMoney + g_debt) * g_bboost;
   double stop = InpStopMoney * m;
   if(p >= target) { CloseAll("target reached", p); return; }
   if(stop > 0 && p <= -stop) { CloseAll("STOP reached", p); return; }
   if(InpMaxRecovery > 0 && g_rec < InpMaxRecovery && p <= -(g_rec + 1) * InpRecoveryStep * m)
     {
      if(MathAbs(netLots) < SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN)) { g_rec++; Save(); return; }
      int dir = netLots > 0 ? -1 : 1;                 // against the losing side, the way price is moving
      double vol = NormLots(MathAbs(netLots) * InpRecoveryFactor);
      trade.SetExpertMagicNumber(InpMagic + 1);
      bool r = dir > 0 ? trade.Buy(vol, _Symbol, 0, 0, 0, "Candle5 recovery") : trade.Sell(vol, _Symbol, 0, 0, 0, "Candle5 recovery");
      g_rec++; Save();
      Print("Candle5: loss ", DoubleToString(p, 2), ", recovery ", g_rec, ": ", dir > 0 ? "BUY " : "SELL ", DoubleToString(vol, 2), " lots",
            r ? "" : " FAILED: " + trade.ResultRetcodeDescription());
     }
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

   int room = InpMaxOpen - CandleTrades();
   if(room <= 0) return;
   int k = MathMin(InpTradesPerCandle, room);
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0 || ts <= 0) return;
   double spread001 = (SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID)) * tv / ts * 0.01;
   if(spread001 > InpMaxSpreadMoney) { Print("Candle5: spread costs ", DoubleToString(spread001, 2), " per 0.01 lot, skipping this candle"); return; }
   int dir = Direction();
   if(dir == 0) return;

   // confirmed: the basket is in profit and this candle agrees with its net direction
   int n; double netLots;
   double p = Basket(n, netLots);
   if(InpConfirmBoost && n > 0 && p > 0 && netLots != 0 && dir == (netLots > 0 ? 1 : -1))
      g_streak = MathMin(g_streak + 1, InpMaxBoost);
   else
      g_streak = 0;
   int boost = (int)MathPow(2.0, g_streak);
   if(boost > g_bboost) g_bboost = boost;
   Save();

   double lots = NormLots(InpLots * Mult() * boost);
   trade.SetExpertMagicNumber(InpMagic);
   int ok = 0;
   for(int i = 0; i < k; i++)
     {
      bool r = dir > 0 ? trade.Buy(lots, _Symbol, 0, 0, 0, "Candle5") : trade.Sell(lots, _Symbol, 0, 0, 0, "Candle5");
      uint rc = trade.ResultRetcode();
      if(r && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED)) ok++;
      else { Print("Candle5: order failed: ", rc, " ", trade.ResultRetcodeDescription()); break; }
     }
   if(ok > 0 && boost > 1) Print("Candle5: confirmed, ", ok, " x ", DoubleToString(lots, 2), " lots (boost x", boost, ")");
  }

void OnTimer()
  {
   CheckBasket();
   int n; double netLots;
   double p = Basket(n, netLots);
   double m = Mult();
   Comment("Candle5 v2 (DEMO ONLY)  ", _Symbol, " ", EnumToString(InpTf), "\n",
           "Open: ", n, " trades, net lots ", DoubleToString(netLots, 2), ", profit ", DoubleToString(p, 2), "\n",
           "Close all at +", DoubleToString((InpTargetMoney + g_debt) * g_bboost, 2), " / -", DoubleToString(InpStopMoney * m, 2),
           "   recovery trades ", g_rec, "/", InpMaxRecovery, "\n",
           "Lots now x", DoubleToString(m, 0), g_bboost > 1 ? StringFormat(" (boost x%d in this basket)", g_bboost) : "",
           g_debt > 0 ? "   winning back " + DoubleToString(g_debt, 2) : "", "\n",
           "Since start: ", g_won, " baskets won, ", g_lost, " lost, ", g_gaveUp, " full doubling losses, net ", DoubleToString(g_net, 2));
  }
//+------------------------------------------------------------------+
