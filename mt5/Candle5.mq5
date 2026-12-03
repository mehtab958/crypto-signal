//+------------------------------------------------------------------+
//| Candle5.mq5 - DEMO ONLY                                          |
//| Every new candle (1 minute by default) it opens several small    |
//| trades. All open trades close together when their combined       |
//| profit reaches the target, or their combined loss the stop.      |
//| It refuses to run on a real account. Spread is paid on every     |
//| trade, so watch the Net line: it is the honest score.            |
//+------------------------------------------------------------------+
#property copyright "Candle5 (demo only)"
#property version   "1.00"
#property description "DEMO ONLY. Opens several trades on every new candle; closes them all when the total profit reaches the target."
#property description "Refuses to run on a real account."

#include <Trade\Trade.mqh>

enum ENUM_DIR
  {
   DIR_LAST  = 0, // Same way as the last candle
   DIR_TREND = 1, // Same way as the EMA 50 trend
   DIR_BOTH  = 2  // Both ways (buys and sells)
  };

input ENUM_TIMEFRAMES InpTf             = PERIOD_M1; // Candle timeframe
input int             InpTradesPerCandle = 5;        // Trades per candle
input double          InpLots           = 0.01;      // Lots per trade
input double          InpTargetMoney    = 1.0;       // Close ALL when total profit reaches (account currency)
input double          InpStopMoney      = 10.0;      // Close ALL when total loss reaches (account currency)
input ENUM_DIR        InpDir            = DIR_LAST;  // Which way to trade
input int             InpMaxOpen        = 25;        // Max open trades
input double          InpMaxSpreadMoney = 0.50;      // Skip a candle if the spread per trade costs more than this
input long            InpMagic          = 515151;    // Magic number

CTrade   trade;
datetime g_lastBar = 0;
int      g_ema = INVALID_HANDLE;
bool     g_flip = false;
int      g_won = 0, g_lost = 0;
double   g_net = 0;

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
   g_lastBar = iTime(_Symbol, InpTf, 0);           // start with the next new candle
   EventSetTimer(2);
   Print("Candle5 started on ", _Symbol, " ", EnumToString(InpTf), ": ", InpTradesPerCandle, " x ", DoubleToString(InpLots, 2),
         " lots per candle, close all at total +", DoubleToString(InpTargetMoney, 2), " or -", DoubleToString(InpStopMoney, 2));
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason)
  {
   EventKillTimer();
   if(g_ema != INVALID_HANDLE) IndicatorRelease(g_ema);
   Comment("");
  }

int OpenCount()
  {
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol) c++;
     }
   return c;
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

double BasketProfit(int &n)
  {
   double p = 0; n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      p += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      n++;
     }
   return p;
  }

void CloseAll(string why, double total)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      trade.PositionClose(t);
     }
   if(total > 0) g_won++; else g_lost++;
   g_net += total;
   Print("Candle5: ", why, ", closed all at ", DoubleToString(total, 2));
  }

bool CheckBasket()
  {
   int n;
   double p = BasketProfit(n);
   if(n == 0) return false;
   if(p >= InpTargetMoney) { CloseAll("target reached", p); return true; }
   if(InpStopMoney > 0 && p <= -InpStopMoney) { CloseAll("STOP reached", p); return true; }
   return false;
  }

void OnTick()
  {
   CheckBasket();
   datetime t0 = iTime(_Symbol, InpTf, 0);
   if(t0 == 0 || t0 == g_lastBar) return;
   g_lastBar = t0;

   int open = OpenCount();
   int room = InpMaxOpen - open;
   if(room <= 0) { Print("Candle5: ", open, " trades open (max ", InpMaxOpen, "), skipping this candle"); return; }
   int n = MathMin(InpTradesPerCandle, room);

   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0 || ts <= 0) return;
   double perPrice = tv / ts * InpLots;           // money per 1.0 price move for one trade
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double spreadMoney = (ask - bid) * perPrice;
   if(spreadMoney > InpMaxSpreadMoney)
     {
      Print("Candle5: spread costs ", DoubleToString(spreadMoney, 2), " per trade, skipping this candle");
      return;
     }
   int dir = Direction();
   if(dir == 0) return;

   int ok = 0;
   for(int k = 0; k < n; k++)
     {
      bool r = dir > 0 ? trade.Buy(InpLots, _Symbol, 0, 0, 0, "Candle5") : trade.Sell(InpLots, _Symbol, 0, 0, 0, "Candle5");
      uint rc = trade.ResultRetcode();
      if(r && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED)) ok++;
      else { Print("Candle5: order failed: ", rc, " ", trade.ResultRetcodeDescription()); break; }
     }
   if(ok > 0) Print("Candle5: ", ok, " x ", dir > 0 ? "BUY" : "SELL", ", spread cost about ", DoubleToString(ok * spreadMoney, 2));
  }

void OnTimer()
  {
   CheckBasket();
   // today's score from closed deals
   MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0;
   datetime from = StructToTime(d);
   int wins = 0, losses = 0; double net = 0;
   if(HistorySelect(from, TimeCurrent() + 60))
     {
      for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
        {
         ulong t = HistoryDealGetTicket(i);
         if(t == 0 || HistoryDealGetInteger(t, DEAL_MAGIC) != InpMagic) continue;
         if(HistoryDealGetInteger(t, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
         double p = HistoryDealGetDouble(t, DEAL_PROFIT) + HistoryDealGetDouble(t, DEAL_COMMISSION) + HistoryDealGetDouble(t, DEAL_SWAP);
         net += p;
         if(p > 0) wins++; else losses++;
        }
     }
   double openP = 0;
   int open = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      open++; openP += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
     }
   int all = wins + losses;
   Comment("Candle5 (DEMO ONLY)  ", _Symbol, " ", EnumToString(InpTf), "   close all at +", DoubleToString(InpTargetMoney, 2),
           " / -", DoubleToString(InpStopMoney, 2), "\n",
           "Since start: ", g_won, " baskets won, ", g_lost, " lost, net ", DoubleToString(g_net, 2), "\n",
           "Today: ", all, " trades closed, net ", DoubleToString(net, 2), "   Open: ", open, " trades, ", DoubleToString(openP, 2), "\n",
           "One stop (-", DoubleToString(InpStopMoney, 2), ") needs ", (int)MathCeil(InpStopMoney / InpTargetMoney), " wins to repay");
  }
//+------------------------------------------------------------------+
