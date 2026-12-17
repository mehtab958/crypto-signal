//+------------------------------------------------------------------+
//| GoldSniper v2.0  -  MT5 Expert Advisor for gold (XAUUSD)         |
//| Every 1-minute candle: ANALYSIS first, then 6 trades if it agrees |
//| Analysis on the 1-MINUTE chart: 7 checks scored for buy and sell |
//|  1 trend: EMA 21 vs EMA 50      2 momentum: close vs EMA 9       |
//|  3 strong candle (body >= 50%)  4 MACD histogram growing that way|
//|  5 RSI 50-70 (buy) / 30-50 (sell)  6 volume above its average    |
//|  7 structure: higher highs+lows (buy) / lower highs+lows (sell)  |
//|  Trade when one side scores >= 5 of 7 and the other <= 2, and    |
//|  price is not right under 1m resistance / above 1m support.      |
//| Each trade closes at +$0.70 (6 x 0.70 = $4.20).                   |
//| All open trades close together at +$4.20 total or -$8 total.      |
//| No daily limits: trades continuously.                             |
//| Not tested in this exact form; close to designs that lost in the  |
//| tests (small target vs. bigger stop). Demo first.                 |
//+------------------------------------------------------------------+
#property copyright "GoldSniper"
#property version   "2.10"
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
input int    InpMinScore    = 5;      // Trade when one side scores at least this (of 7)
input int    InpMaxOther    = 2;      // ... and the other side scores at most this
input int    InpSrBars      = 30;     // Support / resistance: high / low of the last N 1-minute candles
input double InpSrGuardAtr  = 0.5;    // No buy within this x ATR(1m) under resistance (sell: above support)
input double InpMaxSpread   = 0.60;   // Skip a minute if the spread is wider than this (price)
input long   InpMagic       = 929292; // Magic number

CTrade   trade;
int      hE9, hE21, hE50, hMacd, hRsi, hAtr;
datetime lastM1 = 0;
string   g_status = "starting", lastAct = "-", analysis = "-";
int      wins = 0, losses = 0;
double   net = 0;

int OnInit()
  {
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(30);
   hE9   = iMA(_Symbol, PERIOD_M1, 9, 0, MODE_EMA, PRICE_CLOSE);
   hE21  = iMA(_Symbol, PERIOD_M1, 21, 0, MODE_EMA, PRICE_CLOSE);
   hE50  = iMA(_Symbol, PERIOD_M1, 50, 0, MODE_EMA, PRICE_CLOSE);
   hMacd = iMACD(_Symbol, PERIOD_M1, 12, 26, 9, PRICE_CLOSE);
   hRsi  = iRSI(_Symbol, PERIOD_M1, 14, PRICE_CLOSE);
   hAtr  = iATR(_Symbol, PERIOD_M1, 14);
   if(hE9 == INVALID_HANDLE || hE21 == INVALID_HANDLE || hE50 == INVALID_HANDLE || hMacd == INVALID_HANDLE || hRsi == INVALID_HANDLE || hAtr == INVALID_HANDLE)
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

double Buf2(int h, int buffer, int shift) { double v[1]; return CopyBuffer(h, buffer, shift, 1, v) == 1 ? v[0] : EMPTY_VALUE; }

// 1-minute analysis: returns +1 buy, -1 sell, 0 no trade; fills `analysis` with the score and reasons
int Analyse()
  {
   double e9 = Buf(hE9, 1), e21 = Buf(hE21, 1), e50 = Buf(hE50, 1), rsi = Buf(hRsi, 1), atr = Buf(hAtr, 1);
   double m1 = Buf2(hMacd, 0, 1), s1 = Buf2(hMacd, 1, 1), m2 = Buf2(hMacd, 0, 2), s2 = Buf2(hMacd, 1, 2);
   if(e9 == EMPTY_VALUE || e21 == EMPTY_VALUE || e50 == EMPTY_VALUE || rsi == EMPTY_VALUE || atr == EMPTY_VALUE || m1 == EMPTY_VALUE || m2 == EMPTY_VALUE)
     { analysis = "indicators loading"; return 0; }
   MqlRates r[];
   int got = CopyRates(_Symbol, PERIOD_M1, 1, MathMax(InpSrBars, 21) + 1, r);   // oldest first, last = just closed
   if(got < 22) { analysis = "history loading"; return 0; }
   int z = got - 1;
   double o = r[z].open, h = r[z].high, l = r[z].low, c = r[z].close, rg = h - l;
   double avgV = 0; for(int k = z - 20; k < z; k++) avgV += (double)r[k].tick_volume; avgV /= 20;
   double hist1 = m1 - s1, hist2 = m2 - s2;
   int b = 0, sl = 0;
   string why = "";
   // 1 trend
   if(e21 > e50) { b++; why += "trend UP"; } else if(e21 < e50) { sl++; why += "trend DOWN"; } else why += "trend flat";
   // 2 momentum
   if(c > e9) { b++; why += ", above EMA9"; } else if(c < e9) { sl++; why += ", below EMA9"; }
   // 3 strong candle
   if(rg > 0 && MathAbs(c - o) >= 0.5 * rg) { if(c > o) { b++; why += ", strong green"; } else { sl++; why += ", strong red"; } } else why += ", weak candle";
   // 4 MACD histogram growing
   if(hist1 > 0 && hist1 > hist2) { b++; why += ", MACD up"; } else if(hist1 < 0 && hist1 < hist2) { sl++; why += ", MACD down"; }
   // 5 RSI zone
   if(rsi >= 50 && rsi < 70) { b++; } else if(rsi <= 50 && rsi > 30) { sl++; }
   why += StringFormat(", RSI %.0f", rsi);
   // 6 volume
   bool vol = (double)r[z].tick_volume > avgV;
   if(vol) { if(c > o) b++; else if(c < o) sl++; why += ", volume high"; } else why += ", volume low";
   // 7 structure (last 3 candles)
   if(r[z].high > r[z - 1].high && r[z - 1].high > r[z - 2].high && r[z].low > r[z - 1].low && r[z - 1].low > r[z - 2].low) { b++; why += ", higher highs"; }
   else if(r[z].high < r[z - 1].high && r[z - 1].high < r[z - 2].high && r[z].low < r[z - 1].low && r[z - 1].low < r[z - 2].low) { sl++; why += ", lower lows"; }
   int d = 0;
   if(b >= InpMinScore && sl <= InpMaxOther) d = 1;
   else if(sl >= InpMinScore && b <= InpMaxOther) d = -1;
   analysis = StringFormat("BUY %d/7  SELL %d/7  (%s)", b, sl, why);
   if(d == 0) { analysis += " -> not clear, no trade"; return 0; }
   // support / resistance veto (1-minute swing high / low)
   double hi = -DBL_MAX, lo = DBL_MAX;
   for(int k = MathMax(0, z - InpSrBars); k < z; k++) { hi = MathMax(hi, r[k].high); lo = MathMin(lo, r[k].low); }
   double px = d > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(d > 0 && hi > px && hi - px < InpSrGuardAtr * atr) { analysis += StringFormat(" -> BUY blocked: resistance %.2f just above", hi); return 0; }
   if(d < 0 && lo < px && px - lo < InpSrGuardAtr * atr) { analysis += StringFormat(" -> SELL blocked: support %.2f just below", lo); return 0; }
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
