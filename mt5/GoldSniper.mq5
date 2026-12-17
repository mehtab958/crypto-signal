//+------------------------------------------------------------------+
//| GoldSniper v2.0  -  MT5 Expert Advisor for gold (XAUUSD)         |
//| Every 1-minute candle: ANALYSIS first, then 6 trades if it agrees |
//| Analysis (all must agree, otherwise no trade that minute):        |
//|  1. 15-minute trend: close vs EMA 50 (and 1-hour, if switched on) |
//|  2. 1-minute momentum: close on the same side of the 1m EMA 21    |
//|  3. last 1-minute candle closed in that direction                 |
//|  4. RSI(14, 1m) not stretched (buys below 70, sells above 30)     |
//|  5. not buying right under a 15m swing high / selling right above |
//|     a 15m swing low (support / resistance guard)                  |
//| Each trade closes at +$0.70 (6 x 0.70 = $4.20).                   |
//| All open trades close together at +$4.20 total or -$8 total.      |
//| No daily limits: trades continuously.                             |
//| Not tested in this exact form; close to designs that lost in the  |
//| tests (small target vs. bigger stop). Demo first.                 |
//+------------------------------------------------------------------+
#property copyright "GoldSniper"
#property version   "2.00"
#property description "Gold: analysis every 1-minute candle; when trend, momentum, RSI and S/R agree, 6 trades each closing at +$0.70."
#property description "All close at +$4.20 total or -$8 total. Continuous, no daily limits. Demo first."

#include <Trade\Trade.mqh>

input group "Trades"
input int    InpPerMinute   = 6;      // Trades per 1-minute candle (when the analysis agrees)
input double InpLots        = 0.01;   // Lots per trade
input double InpProfitEach  = 0.70;   // Each trade closes at this profit ($)
input double InpTotalTp     = 4.20;   // Close ALL when the open trades together make this ($)
input double InpTotalSl     = 8.00;   // Close ALL when the open trades together lose this ($)
input int    InpMaxOpen     = 30;     // Max open trades

input group "Analysis"
input bool   InpNeedH1      = false;  // Also require the 1-hour trend (fewer, stronger trades)
input double InpSrGuardAtr  = 0.3;    // No buy within this x ATR(15m) under a 15m swing high (sell: above a low)
input double InpMaxSpread   = 0.60;   // Skip a minute if the spread is wider than this (price)
input long   InpMagic       = 929292; // Magic number

CTrade   trade;
int      hE15, hE60, hE21, hRsi, hAtr15;
datetime lastM1 = 0;
string   g_status = "starting", lastAct = "-", analysis = "-";
int      wins = 0, losses = 0;
double   net = 0;

int OnInit()
  {
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(30);
   hE15 = iMA(_Symbol, PERIOD_M15, 50, 0, MODE_EMA, PRICE_CLOSE);
   hE60 = iMA(_Symbol, PERIOD_H1, 50, 0, MODE_EMA, PRICE_CLOSE);
   hE21 = iMA(_Symbol, PERIOD_M1, 21, 0, MODE_EMA, PRICE_CLOSE);
   hRsi = iRSI(_Symbol, PERIOD_M1, 14, PRICE_CLOSE);
   hAtr15 = iATR(_Symbol, PERIOD_M15, 14);
   if(hE15 == INVALID_HANDLE || hE60 == INVALID_HANDLE || hE21 == INVALID_HANDLE || hRsi == INVALID_HANDLE || hAtr15 == INVALID_HANDLE)
     { Print("GoldSniper: indicators could not be created"); return INIT_FAILED; }
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Alert("GoldSniper: not a HEDGING account; each trade cannot have its own +$0.70 target here.");
   lastM1 = iTime(_Symbol, PERIOD_M1, 0);
   EventSetTimer(1);
   Print("GoldSniper v2 started on ", _Symbol, ": ", InpPerMinute, " trades per minute, +", InpProfitEach, " each, all close at +", InpTotalTp, " / -", InpTotalSl);
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason) { EventKillTimer(); Comment(""); }

double Buf(int h, int shift) { double v[1]; return CopyBuffer(h, 0, shift, 1, v) == 1 ? v[0] : EMPTY_VALUE; }

// returns +1 buy, -1 sell, 0 no trade; fills `analysis` with the reasons
int Analyse()
  {
   double c15 = iClose(_Symbol, PERIOD_M15, 1), e15 = Buf(hE15, 1);
   double c60 = iClose(_Symbol, PERIOD_H1, 1),  e60 = Buf(hE60, 1);
   double o1 = iOpen(_Symbol, PERIOD_M1, 1), c1 = iClose(_Symbol, PERIOD_M1, 1), e21 = Buf(hE21, 1), rsi = Buf(hRsi, 1);
   double atr15 = Buf(hAtr15, 1);
   if(e15 == EMPTY_VALUE || e60 == EMPTY_VALUE || e21 == EMPTY_VALUE || rsi == EMPTY_VALUE || atr15 == EMPTY_VALUE || c15 <= 0)
     { analysis = "indicators loading"; return 0; }
   int t15 = c15 > e15 ? 1 : (c15 < e15 ? -1 : 0);
   int t60 = c60 > e60 ? 1 : (c60 < e60 ? -1 : 0);
   int mom = c1 > e21 ? 1 : (c1 < e21 ? -1 : 0);
   int cand = c1 > o1 ? 1 : (c1 < o1 ? -1 : 0);
   analysis = StringFormat("15m %s | 1h %s | 1m vs EMA21 %s | candle %s | RSI %.0f", t15 > 0 ? "UP" : t15 < 0 ? "DOWN" : "flat", t60 > 0 ? "UP" : t60 < 0 ? "DOWN" : "flat",
                           mom > 0 ? "above" : mom < 0 ? "below" : "on", cand > 0 ? "green" : cand < 0 ? "red" : "doji", rsi);
   int d = t15;
   if(d == 0) return 0;
   if(InpNeedH1 && t60 != d) { analysis += " -> 1h disagrees"; return 0; }
   if(mom != d) { analysis += " -> 1m momentum disagrees"; return 0; }
   if(cand != d) { analysis += " -> last candle disagrees"; return 0; }
   if(d > 0 && rsi >= 70) { analysis += " -> RSI too high to buy"; return 0; }
   if(d < 0 && rsi <= 30) { analysis += " -> RSI too low to sell"; return 0; }
   double hi[], lo[];
   if(CopyHigh(_Symbol, PERIOD_M15, 1, 20, hi) == 20 && CopyLow(_Symbol, PERIOD_M15, 1, 20, lo) == 20)
     {
      double swingHi = hi[ArrayMaximum(hi)], swingLo = lo[ArrayMinimum(lo)];
      double px = d > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(d > 0 && swingHi > px && swingHi - px < InpSrGuardAtr * atr15) { analysis += StringFormat(" -> too close under resistance %.2f", swingHi); return 0; }
      if(d < 0 && swingLo < px && px - swingLo < InpSrGuardAtr * atr15) { analysis += StringFormat(" -> too close above support %.2f", swingLo); return 0; }
     }
   analysis += d > 0 ? " -> BUY" : " -> SELL";
   return d;
  }

int Count(double &profit)
  {
   int n = 0; profit = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      profit += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP); n++;
     }
   return n;
  }

void CloseAll(string why)
  {
   double p; Count(p);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol) trade.PositionClose(t);
     }
   lastAct = StringFormat("%s %s: closed all at %.2f", TimeToString(TimeCurrent(), TIME_MINUTES), why, p);
   Print("GoldSniper: ", lastAct);
  }

void Check()
  {
   double p;
   int n = Count(p);
   if(n == 0) return;
   if(InpTotalTp > 0 && p >= InpTotalTp) { CloseAll("TOTAL TARGET reached"); return; }
   if(InpTotalSl > 0 && p <= -InpTotalSl) CloseAll("TOTAL STOP reached");
  }

double MoneyToPrice(double money)
  {
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0 || ts <= 0 || InpLots <= 0) return 0;
   double d = money / (InpLots * tv / ts);
   double minD = (double)(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 2) * _Point;
   return MathMax(d, minD);
  }

void NewMinute()
  {
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED)) { g_status = "NOT TRADING: Algo Trading is off"; return; }
   double p;
   int n = Count(p);
   int k = MathMin(InpPerMinute, InpMaxOpen - n);
   int dir = Analyse();
   if(dir == 0) { g_status = "no trade this minute (analysis disagrees)"; return; }
   if(k <= 0) { g_status = StringFormat("%d trades open (max %d)", n, InpMaxOpen); return; }
   double spread = SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(spread > InpMaxSpread) { g_status = StringFormat("skipped: spread %.2f above %.2f", spread, InpMaxSpread); return; }
   double d = MoneyToPrice(InpProfitEach);
   if(d <= 0) { g_status = "cannot read the tick value"; return; }
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   int ok = 0;
   for(int i = 0; i < k; i++)
     {
      if(i > 0) Sleep(150);
      double e = dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double tp = NormalizeDouble(e + dir * d, digits);
      bool r = dir > 0 ? trade.Buy(InpLots, _Symbol, 0, 0, tp, "GoldSniper") : trade.Sell(InpLots, _Symbol, 0, 0, tp, "GoldSniper");
      uint rc = trade.ResultRetcode();
      if(r && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED || rc == TRADE_RETCODE_DONE_PARTIAL)) ok++;
      else { lastAct = StringFormat("order REFUSED: %s (%d)", trade.ResultRetcodeDescription(), rc); Print("GoldSniper: ", lastAct); break; }
     }
   if(ok > 0)
     {
      lastAct = StringFormat("%s %d x %s %.2f lots, each closes at +%.2f", TimeToString(TimeCurrent(), TIME_MINUTES), ok, dir > 0 ? "BUY" : "SELL", InpLots, InpProfitEach);
      Print("GoldSniper: ", lastAct);
      g_status = "trading";
     }
  }

void OnTick() { Check(); }

void OnTimer()
  {
   Check();
   datetime t1 = iTime(_Symbol, PERIOD_M1, 0);
   if(t1 != 0 && t1 != lastM1) { lastM1 = t1; NewMinute(); }
   static datetime lastStats = 0;
   if(TimeCurrent() - lastStats >= 10)
     {
      lastStats = TimeCurrent(); wins = 0; losses = 0; net = 0;
      if(HistorySelect(TimeCurrent() - 86400, TimeCurrent() + 60))
         for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
           {
            ulong dl = HistoryDealGetTicket(i);
            if(dl == 0 || HistoryDealGetInteger(dl, DEAL_MAGIC) != InpMagic || HistoryDealGetInteger(dl, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
            double m = HistoryDealGetDouble(dl, DEAL_PROFIT) + HistoryDealGetDouble(dl, DEAL_SWAP) + HistoryDealGetDouble(dl, DEAL_COMMISSION);
            net += m; if(m > 0) wins++; else losses++;
           }
     }
   double p;
   int n = Count(p);
   Comment("GoldSniper v2  ", _Symbol, "   ", InpPerMinute, " trades per minute when the analysis agrees, +", DoubleToString(InpProfitEach, 2), " each\n",
           "Analysis: ", analysis, "\n",
           "Open: ", n, " trades, P/L ", DoubleToString(p, 2), "   (all close at +", DoubleToString(InpTotalTp, 2), " / -", DoubleToString(InpTotalSl, 2), ")\n",
           "Status: ", g_status, "   spread ", DoubleToString(SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID), 2), "\n",
           "Last: ", lastAct, "\n",
           "Last 24 h: ", wins, " trades won, ", losses, " lost, net ", DoubleToString(net, 2));
  }
//+------------------------------------------------------------------+
