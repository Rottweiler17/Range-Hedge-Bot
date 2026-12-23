//+------------------------------------------------------------------+
//|                                              HedgeLadderEA.mq5   |
//|  EMA-direction hedge ladder with ATR-scaled distances,           |
//|  ADX trend filter and session filter.                            |
//|                                                                  |
//|  Rules                                                           |
//|  - Entry 1 at market. Direction: price vs EMA (above = buy).     |
//|  - Sells always open at Ps, buys at Pb = Ps + Hedge.             |
//|  - All open orders share two barrier prices:                     |
//|      U = Pb + TP(n)   L = Ps - TP(n)                             |
//|    buys:  TP = U, SL = L      sells: TP = L, SL = U              |
//|  - The next pending stop always sits at the opposite price.      |
//|  - TP(n) = Hedge * tier multiple for the current level n.        |
//|  - After the last level fills: SL cascade. The newest position   |
//|    gets SL at the opposite price; when it stops out, the next    |
//|    newest gets SL at the other price, and so on.                 |
//|  Requires a HEDGING account.                                     |
//+------------------------------------------------------------------+
#property copyright "Hedge Ladder EA"
#property version   "1.00"

#include <Trade\Trade.mqh>

enum ENUM_HEDGE_MODE
{
   HEDGE_FIXED = 0,   // Fixed distance (price units, e.g. $5 on gold)
   HEDGE_ATR   = 1    // ATR multiple
};

enum ENUM_DIR_MODE
{
   DIR_EMA     = 0,   // Price above EMA = buy, below = sell
   DIR_REVERSE = 1    // Opposite of EMA
};

//--- Inputs
input group "=== Ladder ==="
input string          InpLots            = "0.10,0.15,0.23,0.36,0.51,0.73,1.05,1.50,1.99,2.65,3.52,4.69,5.30,7.04,9.01,11.54"; // Lots per level (comma separated)
input int             InpMaxLevels       = 16;      // Max levels (<= number of lots)
input string          InpTierLevels      = "1,4,8,12,16";        // Tier: last level of each tier
input string          InpTierMultiples   = "1.0,2.0,2.5,3.0,3.5"; // Tier: TP as multiple of hedge distance
input bool            InpCascade         = true;    // SL cascade after the last level

input group "=== Distance ==="
input ENUM_HEDGE_MODE InpHedgeMode       = HEDGE_ATR; // Hedge distance mode
input double          InpHedgeFixed      = 5.0;     // Fixed hedge distance (price units)
input double          InpAtrMult         = 2.0;     // Hedge = ATR x this
input ENUM_TIMEFRAMES InpAtrTF           = PERIOD_M15; // ATR timeframe
input int             InpAtrPeriod       = 14;      // ATR period
input double          InpMinHedge        = 0.0;     // Min hedge distance (0 = off)
input double          InpMaxHedge        = 0.0;     // Max hedge distance (0 = off)

input group "=== Risk sizing ==="
input bool            InpScaleLotsByHedge= false;   // Scale lots so worst case stays constant
input double          InpRefHedge        = 5.0;     // Reference hedge for the lot list above
input double          InpMaxCycleLoss    = 0.0;     // Close cycle if floating loss exceeds (account ccy, 0 = off)

input group "=== Direction & filters ==="
input ENUM_DIR_MODE   InpDirMode         = DIR_EMA; // Direction mode
input ENUM_TIMEFRAMES InpEmaTF           = PERIOD_M15; // EMA timeframe
input int             InpEmaPeriod       = 200;     // EMA period
input bool            InpUseAdx          = true;    // Use ADX trend filter
input ENUM_TIMEFRAMES InpAdxTF           = PERIOD_M15; // ADX timeframe
input int             InpAdxPeriod       = 14;      // ADX period
input double          InpAdxMin          = 25.0;    // Start a cycle only if ADX above
input string          InpHours           = "0-6,16-20"; // Allowed start hours (server time), e.g. 0-6,16-20
input int             InpFridayStopHour  = 20;      // No new cycle on Friday from this hour
input int             InpMaxSpreadPts    = 0;       // Max spread in points to start (0 = off)

input group "=== General ==="
input ulong           InpMagic           = 770016;  // Magic number
input ulong           InpDeviation       = 20;      // Max deviation (points)

//--- Globals
CTrade   g_trade;
double   g_lots[];
int      g_tierLv[];
double   g_tierMul[];
bool     g_hourOk[24];
int      h_ema = INVALID_HANDLE, h_atr = INVALID_HANDLE, h_adx = INVALID_HANDLE;

// cycle state
bool     g_active   = false;
int      g_firstDir = 0;     // +1 buy, -1 sell
double   g_Ps = 0, g_Pb = 0, g_H = 0, g_lotScale = 1.0;
int      g_level    = 0;     // entries filled so far
bool     g_cascade  = false;
int      g_lastCount= 0;

string GVName(string k) { return "HL_" + (string)InpMagic + "_" + _Symbol + "_" + k; }

//+------------------------------------------------------------------+
int OnInit()
{
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   {
      Print("HedgeLadderEA needs a HEDGING account.");
      return INIT_FAILED;
   }
   if(!ParseDoubles(InpLots, g_lots) || ArraySize(g_lots) < InpMaxLevels)
   { Print("Lot list must have at least InpMaxLevels values."); return INIT_PARAMETERS_INCORRECT; }
   if(!ParseInts(InpTierLevels, g_tierLv) || !ParseDoubles(InpTierMultiples, g_tierMul) || ArraySize(g_tierLv) != ArraySize(g_tierMul))
   { Print("Tier levels and multiples must have the same count."); return INIT_PARAMETERS_INCORRECT; }
   ParseHours(InpHours);

   h_ema = iMA(_Symbol, InpEmaTF, InpEmaPeriod, 0, MODE_EMA, PRICE_CLOSE);
   h_atr = iATR(_Symbol, InpAtrTF, InpAtrPeriod);
   h_adx = iADX(_Symbol, InpAdxTF, InpAdxPeriod);
   if(h_ema == INVALID_HANDLE || h_atr == INVALID_HANDLE || h_adx == INVALID_HANDLE)
   { Print("Indicator handle failed."); return INIT_FAILED; }

   g_trade.SetExpertMagicNumber(InpMagic);
   g_trade.SetDeviationInPoints(InpDeviation);
   g_trade.SetTypeFillingBySymbol(_Symbol);

   RecoverState();
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(h_ema != INVALID_HANDLE) IndicatorRelease(h_ema);
   if(h_atr != INVALID_HANDLE) IndicatorRelease(h_atr);
   if(h_adx != INVALID_HANDLE) IndicatorRelease(h_adx);
   Comment("");
}

//+------------------------------------------------------------------+
void OnTick()
{
   if(g_active)
   {
      ManageCycle();
   }
   else
   {
      TryStartCycle();
   }
   ShowStatus();
}

//+------------------------------------------------------------------+
//| Parsing helpers                                                  |
//+------------------------------------------------------------------+
bool ParseDoubles(string s, double &out[])
{
   string parts[];
   int n = StringSplit(s, ',', parts);
   if(n <= 0) return false;
   ArrayResize(out, n);
   for(int i = 0; i < n; i++)
   {
      StringTrimLeft(parts[i]); StringTrimRight(parts[i]);
      out[i] = StringToDouble(parts[i]);
      if(out[i] <= 0) return false;
   }
   return true;
}

bool ParseInts(string s, int &out[])
{
   string parts[];
   int n = StringSplit(s, ',', parts);
   if(n <= 0) return false;
   ArrayResize(out, n);
   for(int i = 0; i < n; i++)
   {
      StringTrimLeft(parts[i]); StringTrimRight(parts[i]);
      out[i] = (int)StringToInteger(parts[i]);
   }
   return true;
}

void ParseHours(string s)
{
   for(int h = 0; h < 24; h++) g_hourOk[h] = false;
   string parts[];
   int n = StringSplit(s, ',', parts);
   for(int i = 0; i < n; i++)
   {
      string p = parts[i];
      StringTrimLeft(p); StringTrimRight(p);
      if(p == "") continue;
      string ab[];
      int m = StringSplit(p, '-', ab);
      int a = (int)StringToInteger(ab[0]);
      int b = (m > 1) ? (int)StringToInteger(ab[1]) : a;
      for(int h = a; h <= b && h < 24; h++) if(h >= 0) g_hourOk[h] = true;
   }
}

//+------------------------------------------------------------------+
//| Indicator helpers                                                |
//+------------------------------------------------------------------+
double Buf(int handle, int buffer, int shift)
{
   double v[];
   if(CopyBuffer(handle, buffer, shift, 1, v) != 1) return EMPTY_VALUE;
   return v[0];
}

double TierMult(int level)
{
   for(int i = 0; i < ArraySize(g_tierLv); i++)
      if(level <= g_tierLv[i]) return g_tierMul[i];
   return g_tierMul[ArraySize(g_tierMul) - 1];
}

double TP(int level) { return g_H * TierMult(level); }

double NormPrice(double p)
{
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tick <= 0) tick = _Point;
   return NormalizeDouble(MathRound(p / tick) * tick, _Digits);
}

double NormLot(double lot)
{
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double mn   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double mx   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   lot = MathFloor(lot / step + 1e-9) * step;
   if(lot < mn) lot = mn;
   if(lot > mx) lot = mx;
   return NormalizeDouble(lot, 2);
}

double LevelLot(int level) { return NormLot(g_lots[level - 1] * g_lotScale); }

//+------------------------------------------------------------------+
//| Position helpers (this EA, this symbol)                          |
//+------------------------------------------------------------------+
int CollectPositions(ulong &tickets[], int &levels[])
{
   ArrayResize(tickets, 0); ArrayResize(levels, 0);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      int lv = LevelFromComment(PositionGetString(POSITION_COMMENT));
      int n = ArraySize(tickets);
      ArrayResize(tickets, n + 1); ArrayResize(levels, n + 1);
      tickets[n] = t; levels[n] = lv;
   }
   // sort by level ascending
   int n = ArraySize(tickets);
   for(int a = 0; a < n - 1; a++)
      for(int b = a + 1; b < n; b++)
         if(levels[b] < levels[a])
         {
            int tl = levels[a]; levels[a] = levels[b]; levels[b] = tl;
            ulong tt = tickets[a]; tickets[a] = tickets[b]; tickets[b] = tt;
         }
   return n;
}

int LevelFromComment(string c)
{
   int p = StringFind(c, "HL#");
   if(p < 0) return 0;
   return (int)StringToInteger(StringSubstr(c, p + 3));
}

string LevelComment(int level) { return "HL#" + (string)level; }

int CountPending()
{
   int n = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if((ulong)OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      n++;
   }
   return n;
}

void DeleteAllPending()
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if((ulong)OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      g_trade.OrderDelete(t);
   }
}

void CloseAllPositions()
{
   ulong tk[]; int lv[];
   int n = CollectPositions(tk, lv);
   for(int i = n - 1; i >= 0; i--) g_trade.PositionClose(tk[i]);
}

//+------------------------------------------------------------------+
//| Barrier prices for the current level                             |
//+------------------------------------------------------------------+
void Barriers(int level, double &U, double &L)
{
   double d = TP(level);
   U = NormPrice(g_Pb + d);
   L = NormPrice(g_Ps - d);
}

int SideOfLevel(int level)
{
   // level 1 = first direction, then alternate
   return (level % 2 == 1) ? g_firstDir : -g_firstDir;
}

//+------------------------------------------------------------------+
//| Start a new cycle                                                |
//+------------------------------------------------------------------+
void TryStartCycle()
{
   MqlDateTime dt; TimeToStruct(TimeCurrent(), dt);
   if(!g_hourOk[dt.hour]) return;
   if(dt.day_of_week == 0 || dt.day_of_week == 6) return;
   if(dt.day_of_week == 5 && dt.hour >= InpFridayStopHour) return;

   if(InpMaxSpreadPts > 0 && SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) > InpMaxSpreadPts) return;

   double ema = Buf(h_ema, 0, 1);
   double atr = Buf(h_atr, 0, 1);
   if(ema == EMPTY_VALUE || atr == EMPTY_VALUE || atr <= 0) return;
   if(InpUseAdx)
   {
      double adx = Buf(h_adx, 0, 1);
      if(adx == EMPTY_VALUE || adx <= InpAdxMin) return;
   }

   double H = (InpHedgeMode == HEDGE_ATR) ? atr * InpAtrMult : InpHedgeFixed;
   if(InpMinHedge > 0 && H < InpMinHedge) H = InpMinHedge;
   if(InpMaxHedge > 0 && H > InpMaxHedge) H = InpMaxHedge;
   // keep pending orders outside the broker's stop level
   double stopsLvl = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   double spread   = SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(H < stopsLvl + spread * 2) H = stopsLvl + spread * 2;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   int dir = (bid > ema) ? 1 : -1;
   if(InpDirMode == DIR_REVERSE) dir = -dir;

   g_H        = H;
   g_firstDir = dir;
   g_lotScale = InpScaleLotsByHedge ? MathMin(1.0, InpRefHedge / H) : 1.0;

   double lot = LevelLot(1);
   bool ok;
   if(dir > 0) ok = g_trade.Buy(lot, _Symbol, 0, 0, 0, LevelComment(1));
   else        ok = g_trade.Sell(lot, _Symbol, 0, 0, 0, LevelComment(1));
   if(!ok || g_trade.ResultRetcode() != TRADE_RETCODE_DONE)
   {
      PrintFormat("Entry 1 failed: %d %s", g_trade.ResultRetcode(), g_trade.ResultRetcodeDescription());
      return;
   }
   double fill = g_trade.ResultPrice();
   if(fill <= 0) fill = (dir > 0) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : bid;

   if(dir > 0) { g_Pb = fill; g_Ps = fill - H; }
   else        { g_Ps = fill; g_Pb = fill + H; }

   g_active  = true;
   g_level   = 1;
   g_cascade = false;
   g_lastCount = 1;
   SaveState();

   PrintFormat("Cycle start: dir=%s H=%.2f Ps=%.3f Pb=%.3f lotScale=%.3f", dir > 0 ? "BUY" : "SELL", H, g_Ps, g_Pb, g_lotScale);
   SyncStops();
   PlaceNextPending();
}

//+------------------------------------------------------------------+
//| Set TP/SL of every open position for the current level           |
//+------------------------------------------------------------------+
void SyncStops()
{
   ulong tk[]; int lv[];
   int n = CollectPositions(tk, lv);
   if(n == 0) return;
   double U, L;
   Barriers(MathMax(g_level, 1), U, L);
   int topLevel = lv[n - 1];

   for(int i = 0; i < n; i++)
   {
      if(!PositionSelectByTicket(tk[i])) continue;
      long type = PositionGetInteger(POSITION_TYPE);
      double tp, sl;
      if(type == POSITION_TYPE_BUY) { tp = U; sl = L; }
      else                          { tp = L; sl = U; }

      if(g_level == 1)
         sl = 0; // entry 1 alone: TP only, the opposite pending acts as the hedge

      if(g_cascade && lv[i] == topLevel)
         sl = (type == POSITION_TYPE_BUY) ? NormPrice(g_Ps) : NormPrice(g_Pb);

      double curTp = PositionGetDouble(POSITION_TP);
      double curSl = PositionGetDouble(POSITION_SL);
      if(MathAbs(curTp - tp) > _Point / 2 || MathAbs(curSl - sl) > _Point / 2)
      {
         if(!g_trade.PositionModify(tk[i], sl, tp))
            PrintFormat("Modify failed #%I64u L%d: %d %s", tk[i], lv[i], g_trade.ResultRetcode(), g_trade.ResultRetcodeDescription());
      }
   }
}

//+------------------------------------------------------------------+
//| Place the next pending stop at the opposite price                |
//+------------------------------------------------------------------+
void PlaceNextPending()
{
   if(g_cascade) return;
   if(g_level >= InpMaxLevels) return;
   if(CountPending() > 0) return;

   int next = g_level + 1;
   int side = SideOfLevel(next);
   double U, L;
   Barriers(next, U, L);
   double lot = LevelLot(next);
   bool ok;
   if(side > 0)
      ok = g_trade.BuyStop(lot, NormPrice(g_Pb), _Symbol, L, U, ORDER_TIME_GTC, 0, LevelComment(next));
   else
      ok = g_trade.SellStop(lot, NormPrice(g_Ps), _Symbol, U, L, ORDER_TIME_GTC, 0, LevelComment(next));

   if(!ok || (g_trade.ResultRetcode() != TRADE_RETCODE_DONE && g_trade.ResultRetcode() != TRADE_RETCODE_PLACED))
   {
      // price is already past the level: enter at market
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      bool past = (side > 0) ? (ask >= g_Pb) : (bid <= g_Ps);
      if(past)
      {
         if(side > 0) g_trade.Buy(lot, _Symbol, 0, L, U, LevelComment(next));
         else         g_trade.Sell(lot, _Symbol, 0, U, L, LevelComment(next));
      }
      else
         PrintFormat("Pending L%d failed: %d %s", next, g_trade.ResultRetcode(), g_trade.ResultRetcodeDescription());
   }
}

//+------------------------------------------------------------------+
//| Manage an active cycle                                           |
//+------------------------------------------------------------------+
void ManageCycle()
{
   ulong tk[]; int lv[];
   int n = CollectPositions(tk, lv);

   if(n == 0)
   {
      // barrier hit (all closed) or the last cascade stop
      DeleteAllPending();
      EndCycle("all positions closed");
      return;
   }

   int topLevel = lv[n - 1];

   if(topLevel > g_level)
   {
      // one or more pending orders filled
      g_level = topLevel;
      if(g_level >= InpMaxLevels && InpCascade) g_cascade = true;
      SaveState();
      SyncStops();
      PlaceNextPending();
   }
   else if(n < g_lastCount)
   {
      // positions closed without ending the cycle
      if(g_cascade)
      {
         // newest position stopped out: next newest gets SL at the other price
         DeleteAllPending();
         SyncStops();
      }
      else
      {
         // a barrier closes everything at once; leftovers mean partial fills or manual action
         // close the rest so the basket never runs half-hedged
         Print("Unexpected partial close. Closing the rest of the cycle.");
         CloseAllPositions();
         DeleteAllPending();
         EndCycle("partial close safety");
         return;
      }
   }

   if(!g_cascade && CountPending() == 0 && g_level < InpMaxLevels) PlaceNextPending();

   if(InpMaxCycleLoss > 0)
   {
      double fl = 0;
      for(int i = 0; i < n; i++)
         if(PositionSelectByTicket(tk[i])) fl += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      if(fl <= -InpMaxCycleLoss)
      {
         PrintFormat("Cycle loss cap hit (%.2f). Closing.", fl);
         CloseAllPositions();
         DeleteAllPending();
         EndCycle("loss cap");
         return;
      }
   }
   g_lastCount = n;
}

void EndCycle(string why)
{
   PrintFormat("Cycle end (%s). Max level %d.", why, g_level);
   g_active = false; g_level = 0; g_cascade = false; g_lastCount = 0;
   ClearState();
}

//+------------------------------------------------------------------+
//| Persistent state (survives restarts)                             |
//+------------------------------------------------------------------+
void SaveState()
{
   GlobalVariableSet(GVName("active"), g_active ? 1 : 0);
   GlobalVariableSet(GVName("dir"), g_firstDir);
   GlobalVariableSet(GVName("Ps"), g_Ps);
   GlobalVariableSet(GVName("Pb"), g_Pb);
   GlobalVariableSet(GVName("H"), g_H);
   GlobalVariableSet(GVName("scale"), g_lotScale);
   GlobalVariableSet(GVName("level"), g_level);
   GlobalVariableSet(GVName("cascade"), g_cascade ? 1 : 0);
}

void ClearState()
{
   string k[] = {"active", "dir", "Ps", "Pb", "H", "scale", "level", "cascade"};
   for(int i = 0; i < ArraySize(k); i++) GlobalVariableDel(GVName(k[i]));
}

void RecoverState()
{
   ulong tk[]; int lv[];
   int n = CollectPositions(tk, lv);
   if(!GlobalVariableCheck(GVName("active")) || GlobalVariableGet(GVName("active")) < 1)
   {
      if(n > 0) Print("Open positions found but no saved cycle state. Leaving them untouched; manage manually.");
      return;
   }
   g_firstDir = (int)GlobalVariableGet(GVName("dir"));
   g_Ps       = GlobalVariableGet(GVName("Ps"));
   g_Pb       = GlobalVariableGet(GVName("Pb"));
   g_H        = GlobalVariableGet(GVName("H"));
   g_lotScale = GlobalVariableGet(GVName("scale"));
   g_level    = (int)GlobalVariableGet(GVName("level"));
   g_cascade  = GlobalVariableGet(GVName("cascade")) > 0;
   g_active   = true;
   g_lastCount = n;
   PrintFormat("Recovered cycle: level %d, %d open positions.", g_level, n);
   if(n == 0) { DeleteAllPending(); EndCycle("recovered with no positions"); }
}

//+------------------------------------------------------------------+
void ShowStatus()
{
   string s = "HedgeLadderEA\n";
   if(g_active)
      s += StringFormat("Cycle: %s first | level %d/%d | H=%.2f | Ps=%.3f Pb=%.3f%s",
                        g_firstDir > 0 ? "BUY" : "SELL", g_level, InpMaxLevels, g_H, g_Ps, g_Pb, g_cascade ? " | CASCADE" : "");
   else
      s += "Waiting for filters (hours, ADX, spread)";
   Comment(s);
}
//+------------------------------------------------------------------+
