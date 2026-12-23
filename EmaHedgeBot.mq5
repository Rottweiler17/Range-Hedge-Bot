//+------------------------------------------------------------------+
//|                                                  EmaHedgeBot.mq5 |
//|  EMA-direction entry + fixed hedge zone + staged TP + unwind SL  |
//+------------------------------------------------------------------+
#property copyright "Copyright 2026, Range Hedge Bot"
#property version   "2.00"
#property description "EMA 200 entry, alternating stop-order hedge between two fixed levels,"
#property description "basket TP that widens by entry count, step-by-step SL unwind after the last entry."

#include <Trade\Trade.mqh>

// HOW A CYCLE WORKS (sell-first example, buy-first is mirrored)
//
//   upper exit  = high level + TP distance   -> TP of every buy,  SL of every sell
//   high level  = first sell + hedge zone    -> every buy opens here  (2, 4, 6 ...)
//   low level   = first sell entry           -> every sell opens here (1, 3, 5 ...)
//   lower exit  = low level - TP distance    -> TP of every sell, SL of every buy
//
// The TP distance depends on how many entries have triggered. Entry 1 alone has
// its own TP, and an SL beyond the hedge level that only matters if the hedge is missing.
// Once the last entry triggers, the newest position's SL moves
// to the entry price of the one before it; when that SL is hit, the next newest
// gets the same treatment, and so on down. No new entries open while unwinding.

#define MAX_SEQ 16

enum ENUM_PHASE
{
   PHASE_IDLE    = 0, // No cycle: waiting for the EMA signal
   PHASE_BUILD   = 1, // Entries are being added
   PHASE_UNWIND  = 2, // Last entry triggered: stepping the SL down
   PHASE_CLOSING = 3, // Cycle over: removing whatever is left
   PHASE_HALT    = 4  // Unknown trades found: needs the user
};

enum ENUM_DISTANCE_MODE
{
   DISTANCE_FIXED = 0, // Fixed: use the distances below as they are
   DISTANCE_ATR   = 1  // ATR: hedge zone = ATR x multiplier, TPs keep their proportions
};

enum ENUM_TICKET_STATE
{
   TICKET_UNKNOWN   = 0, // Terminal has not caught up yet: wait
   TICKET_PENDING   = 1,
   TICKET_OPEN      = 2,
   TICKET_CLOSED    = 3,
   TICKET_CANCELLED = 4
};

//+------------------------------------------------------------------+
//| INPUTS - distances are PRICE distances (5.0 = $5 on XAUUSD)      |
//+------------------------------------------------------------------+
input group "=== Entry Signal ==="
input ENUM_TIMEFRAMES InpEmaTimeframe = PERIOD_CURRENT; // EMA timeframe
input int             InpEmaPeriod    = 200;            // EMA period

input group "=== Distance Mode ==="
input ENUM_DISTANCE_MODE InpDistanceMode = DISTANCE_ATR; // Fixed or ATR-based distances
input ENUM_TIMEFRAMES InpAtrTimeframe = PERIOD_H1;      // ATR timeframe
input int             InpAtrPeriod    = 24;             // ATR period
input double          InpAtrMultiplier = 3.0;           // Hedge zone = ATR x this

input group "=== Distances (price units; in ATR mode only their proportions count) ==="
input double InpHedgeZone   = 5.0;   // Hedge zone: gap between buy and sell levels
input double InpTpStage1    = 5.0;   // TP distance: entry 1 only
input double InpTpStage2    = 10.0;  // TP distance: stage 2
input double InpTpStage3    = 12.5;  // TP distance: stage 3
input double InpTpStage4    = 15.0;  // TP distance: stage 4
input double InpTpStage5    = 17.5;  // TP distance: stage 5 (up to the last entry)

input group "=== Which entries use which stage ==="
input int    InpStage2Last  = 4;     // Stage 2 = entry 2 up to this entry
input int    InpStage3Last  = 8;     // Stage 3 ends at this entry
input int    InpStage4Last  = 12;    // Stage 4 ends at this entry
input int    InpMaxEntries  = 8;     // Last entry; the SL unwind starts here (2-16)

input group "=== Lot Sizes ==="
input double InpLot1  = 0.01;        // Lot 1
input double InpLot2  = 0.02;        // Lot 2
input double InpLot3  = 0.03;        // Lot 3
input double InpLot4  = 0.05;        // Lot 4
input double InpLot5  = 0.07;        // Lot 5
input double InpLot6  = 0.10;        // Lot 6
input double InpLot7  = 0.14;        // Lot 7
input double InpLot8  = 0.20;        // Lot 8
input double InpLot9  = 0.27;        // Lot 9
input double InpLot10 = 0.36;        // Lot 10
input double InpLot11 = 0.51;        // Lot 11
input double InpLot12 = 0.72;        // Lot 12
input double InpLot13 = 0.93;        // Lot 13
input double InpLot14 = 1.20;        // Lot 14
input double InpLot15 = 1.62;        // Lot 15
input double InpLot16 = 2.19;        // Lot 16

input group "=== Protection (0 = off) ==="
input double InpMaxCycleLoss = 1000.0;// Close the whole cycle at this loss (account currency)
input double InpMaxDailyLoss = 1000.0;// No new cycle today after losing this much
input double InpMaxSpreadPct = 5.0;   // Entry 1 only: max spread as % of the hedge zone
input bool   InpCheckMargin  = true;  // Start only if free margin covers every entry

input group "=== Trading Hours for entry 1 (server time) ==="
input int    InpStartHour    = 0;     // From this hour
input int    InpEndHour      = 24;    // Until this hour (24 = all day)
input int    InpFridayEnd    = 24;    // On Friday, until this hour

input group "=== Execution ==="
input ulong  InpMagicNumber = 200200; // Magic number (unique per chart)
input ulong  InpDeviation   = 30;     // Max slippage for market orders (points)

//+------------------------------------------------------------------+
//| STATE                                                            |
//+------------------------------------------------------------------+
CTrade     g_trade;
int        g_emaHandle = INVALID_HANDLE;
int        g_atrHandle = INVALID_HANDLE;
string     g_blocked   = "";          // Why entry 1 is being held back
double     g_lots[MAX_SEQ + 1];

// Saved to terminal global variables so a restart resumes the cycle
ENUM_PHASE g_phase     = PHASE_IDLE;
bool       g_firstBuy  = false;       // Direction of entry 1
int        g_count     = 0;           // Entries triggered so far
int        g_top       = 0;           // Newest position still open while unwinding
double     g_low       = 0.0;         // Sell level
double     g_high      = 0.0;         // Buy level
ulong      g_ticket[MAX_SEQ + 1];     // Order ticket = position ticket, by entry number
double     g_scale     = 1.0;         // Distance scale, fixed for the whole cycle
double     g_realized  = 0.0;         // Result of positions already closed while unwinding
double     g_dayResult = 0.0;         // Result of the cycles finished on g_day
int        g_day       = 0;           // Day number of g_dayResult

// Retry throttles, so a rejected request is not resent on every tick
ulong      g_nextPlaceMs  = 0;
ulong      g_nextModifyMs = 0;
ulong      g_nextCloseMs  = 0;
ulong      g_nextWarnMs   = 0;
ulong      g_settleMs     = 0;

//+------------------------------------------------------------------+
//| INIT / DEINIT / TICK                                             |
//+------------------------------------------------------------------+
int OnInit()
{
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   {
      Alert("[EHB] A hedging account is required.");
      return INIT_FAILED;
   }

   LoadLots();
   if(!ValidateInputs())
      return INIT_PARAMETERS_INCORRECT;

   g_trade.SetExpertMagicNumber(InpMagicNumber);
   g_trade.SetDeviationInPoints(InpDeviation);
   g_trade.SetTypeFillingBySymbol(_Symbol);

   g_emaHandle = iMA(_Symbol, InpEmaTimeframe, InpEmaPeriod, 0, MODE_EMA, PRICE_CLOSE);
   if(g_emaHandle == INVALID_HANDLE)
   {
      Print("[EHB] Could not create the EMA. Error ", GetLastError());
      return INIT_FAILED;
   }

   if(InpDistanceMode == DISTANCE_ATR)
   {
      g_atrHandle = iATR(_Symbol, InpAtrTimeframe, InpAtrPeriod);
      if(g_atrHandle == INVALID_HANDLE)
      {
         Print("[EHB] Could not create the ATR. Error ", GetLastError());
         return INIT_FAILED;
      }
   }

   ResetCycle();
   if(LoadState())
      Print("[EHB] Resumed cycle: ", PhaseName(), ", entries triggered ", g_count);

   PrintExitTable();
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(g_emaHandle != INVALID_HANDLE)
      IndicatorRelease(g_emaHandle);
   if(g_atrHandle != INVALID_HANDLE)
      IndicatorRelease(g_atrHandle);
   Comment("");
}

void OnTick()
{
   if((g_phase == PHASE_BUILD || g_phase == PHASE_UNWIND) && CycleLossReached())
      EndCycle();

   switch(g_phase)
   {
      case PHASE_IDLE:    ProcessIdle();    break;
      case PHASE_BUILD:   ProcessBuild();   break;
      case PHASE_UNWIND:  ProcessUnwind();  break;
      case PHASE_CLOSING: ProcessClosing(); break;
      case PHASE_HALT:    break;
   }
   ShowStatus();
}

//+------------------------------------------------------------------+
//| PHASE: IDLE - open entry 1 on the EMA side                       |
//+------------------------------------------------------------------+
void ProcessIdle()
{
   if(CountOwnTrades() > 0)
   {
      // A request can fill even though its reply was lost: pick entry 1 back up.
      ulong first = FindOwnTicket(1);
      if(first > 0 && CountOwnTrades() == 1 && PositionSelectByTicket(first))
      {
         g_firstBuy  = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
         g_ticket[1] = first;
         SetPhase(PHASE_BUILD);
         return;
      }
      Alert("[EHB] Trades with magic ", InpMagicNumber, " exist but no saved cycle matches them. ",
            "EA halted: close them, then re-attach the EA.");
      g_phase = PHASE_HALT; // Not saved: a restart checks again
      return;
   }

   if(GetTickCount64() < g_nextPlaceMs) return;

   // Last closed candle against the EMA of that same candle
   double ema[1], close[1];
   if(BarsCalculated(g_emaHandle) <= InpEmaPeriod) return;
   if(CopyBuffer(g_emaHandle, 0, 1, 1, ema) != 1) return;
   if(CopyClose(_Symbol, InpEmaTimeframe, 1, 1, close) != 1) return;
   if(close[0] == ema[0]) return;
   if(!UpdateScale() || !EntryAllowed()) return;

   g_firstBuy = (close[0] > ema[0]);
   Print("[EHB] Signal: close ", DoubleToString(close[0], _Digits), (g_firstBuy ? " above" : " below"),
         " EMA ", DoubleToString(ema[0], _Digits), " -> ", (g_firstBuy ? "BUY" : "SELL"), " #1");

   double price = g_firstBuy ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double tp    = g_firstBuy ? price + TpDistance(1) : price - TpDistance(1);
   ulong ticket = SendMarket(1, 0.0, tp);
   if(ticket > 0)
   {
      g_ticket[1] = ticket;
      SetPhase(PHASE_BUILD);
   }
}

//+------------------------------------------------------------------+
//| PHASE: BUILD - add alternating entries at the two levels         |
//+------------------------------------------------------------------+
void ProcessBuild()
{
   // 1. Has the waiting entry triggered?
   int next = g_count + 1;
   if(next <= InpMaxEntries && g_ticket[next] > 0)
   {
      long reason = 0;
      ENUM_TICKET_STATE state = GetTicketState(g_ticket[next], reason);

      if(state == TICKET_UNKNOWN) { WarnUnknown(next); return; }

      if(state == TICKET_CANCELLED)
      {
         Print("[EHB] Entry #", next, " was cancelled before triggering.");
         g_ticket[next] = 0;
         if(next == 1) { SetPhase(PHASE_IDLE); return; }
         SaveState();
      }
      else if(state == TICKET_OPEN || state == TICKET_CLOSED)
      {
         g_count = next;
         if(next == 1 && state == TICKET_OPEN)
         {
            PositionSelectByTicket(g_ticket[1]);
            double entry = PositionGetDouble(POSITION_PRICE_OPEN);
            g_low  = NormalizeDouble(g_firstBuy ? entry - HedgeZone() : entry, _Digits);
            g_high = NormalizeDouble(g_firstBuy ? entry : entry + HedgeZone(), _Digits);
            Print("[EHB] Levels set: buys at ", DoubleToString(g_high, _Digits),
                  ", sells at ", DoubleToString(g_low, _Digits));
         }
         Print("[EHB] Entry #", next, " triggered. TP distance is now ", DoubleToString(TpDistance(g_count), _Digits));
         SaveState();
      }
   }
   if(g_count == 0) return;

   // 2. Any closed position ends the cycle: a TP/SL was hit, or it was closed by hand
   if(AnyClosed(g_count) || ExitReached())
   {
      EndCycle();
      return;
   }

   // 3. Last entry is in: start unwinding
   if(g_count >= InpMaxEntries)
   {
      g_top = g_count;
      SetPhase(PHASE_UNWIND);
      ProcessUnwind();
      return;
   }

   // 4. Hedge first, then update TP/SL on everything already open
   if(g_ticket[g_count + 1] == 0)
      PlaceHedge(g_count + 1);
   SyncStops(g_count);
}

//+------------------------------------------------------------------+
//| PHASE: UNWIND - newest position's SL = previous entry price      |
//+------------------------------------------------------------------+
void ProcessUnwind()
{
   if(AnyClosed(g_top - 1)) { EndCycle(); return; }

   long reason = 0;
   ENUM_TICKET_STATE state = GetTicketState(g_ticket[g_top], reason);
   if(state == TICKET_UNKNOWN) { WarnUnknown(g_top); return; }
   if(state == TICKET_CLOSED)
   {
      if(reason == DEAL_REASON_TP || g_top == 1) { EndCycle(); return; }
      Print("[EHB] Unwind: entry #", g_top, " closed, moving SL of entry #", g_top - 1);
      g_realized += ClosedResult(g_top);
      g_top--;
      SaveState();
   }

   if(ExitReached()) { EndCycle(); return; }

   // Price already beyond the new SL (gap): the broker would reject it, so close now
   if(g_top > 1)
   {
      double sl     = EntryPrice(g_top - 1);
      bool   passed = IsBuy(g_top) ? SymbolInfoDouble(_Symbol, SYMBOL_BID) <= sl
                                   : SymbolInfoDouble(_Symbol, SYMBOL_ASK) >= sl;
      if(passed && sl > 0)
      {
         if(GetTickCount64() < g_nextCloseMs) return;
         Print("[EHB] Unwind: price is already past the SL of entry #", g_top, ", closing at market");
         if(!g_trade.PositionClose(g_ticket[g_top]) || !TradeAccepted())
         {
            LogTradeError("close entry", g_top);
            g_nextCloseMs = GetTickCount64() + 1000;
         }
         return;
      }
   }
   SyncStops(g_top);
}

//+------------------------------------------------------------------+
//| PHASE: CLOSING - delete pending orders, close what remains       |
//+------------------------------------------------------------------+
void EndCycle()
{
   Print("[EHB] Cycle finished after ", g_count, " entries. Clearing remaining trades.");
   SetPhase(PHASE_CLOSING);
   ProcessClosing();
}

void ProcessClosing()
{
   if(CountOwnTrades() == 0)
   {
      // Give the terminal up to 10 seconds to report every closing deal
      long reason = 0;
      bool complete = true;
      for(int seq = 1; seq <= MAX_SEQ; seq++)
         if(g_ticket[seq] > 0 && GetTicketState(g_ticket[seq], reason) == TICKET_UNKNOWN) complete = false;
      if(g_settleMs == 0) g_settleMs = GetTickCount64() + 10000;
      if(!complete && GetTickCount64() < g_settleMs) return;

      double result = 0.0;
      for(int seq = 1; seq <= MAX_SEQ; seq++)
         result += ClosedResult(seq);
      AddDayResult(result);
      Print("[EHB] Cycle result ", DoubleToString(result, 2), ", today ", DoubleToString(g_dayResult, 2));
      ResetCycle();
      SaveState();
      return;
   }
   if(GetTickCount64() < g_nextCloseMs) return;

   bool failed = false;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0 || !IsOwnOrder()) continue;
      if(!g_trade.OrderDelete(ticket)) { LogTradeError("delete order", 0); failed = true; }
   }
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !IsOwnPosition()) continue;
      if(!g_trade.PositionClose(ticket) || !TradeAccepted()) { LogTradeError("close position", 0); failed = true; }
   }
   if(failed) g_nextCloseMs = GetTickCount64() + 1000;
}

//+------------------------------------------------------------------+
//| STRATEGY RULES                                                   |
//+------------------------------------------------------------------+
bool IsBuy(int seq)
{
   return (seq % 2 == 1) ? g_firstBuy : !g_firstBuy;
}

double HedgeZone() { return InpHedgeZone * g_scale; }

double TpDistance(int count)
{
   double distance = InpTpStage5;
   if(count <= 1)                  distance = InpTpStage1;
   else if(count <= InpStage2Last) distance = InpTpStage2;
   else if(count <= InpStage3Last) distance = InpTpStage3;
   else if(count <= InpStage4Last) distance = InpTpStage4;
   return distance * g_scale;
}

double UpperExit(int count) { return NormalizeDouble(g_high + TpDistance(count), _Digits); }
double LowerExit(int count) { return NormalizeDouble(g_low  - TpDistance(count), _Digits); }

// Buys and sells leave at the same level but on different sides of the spread,
// so the broker closes one side first. Treat the first touch as the exit for the
// whole basket; otherwise the other side could be left open without its hedge.
bool ExitReached()
{
   int open = (g_phase == PHASE_UNWIND) ? g_top : g_count;
   if(open < 2) return false; // A single position is left to its own TP/SL
   return SymbolInfoDouble(_Symbol, SYMBOL_BID) <= LowerExit(g_count) ||
          SymbolInfoDouble(_Symbol, SYMBOL_ASK) >= UpperExit(g_count);
}

//+------------------------------------------------------------------+
//| PROTECTION                                                       |
//+------------------------------------------------------------------+
// Distances are sized once, before entry 1, and never change during a cycle
bool UpdateScale()
{
   g_scale = 1.0;
   if(InpDistanceMode == DISTANCE_FIXED) return true;

   double atr[1];
   if(BarsCalculated(g_atrHandle) <= InpAtrPeriod) return false;
   if(CopyBuffer(g_atrHandle, 0, 1, 1, atr) != 1 || atr[0] <= 0.0) return false;
   g_scale = atr[0] * InpAtrMultiplier / InpHedgeZone;
   return true;
}

// Filters for entry 1 only. Hedge orders are never held back by any of these.
bool EntryAllowed()
{
   string why = "";
   MqlDateTime now;
   TimeToStruct(TimeCurrent(), now);
   AddDayResult(0.0); // Rolls over to a new day

   double spread  = SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double minimum = MathMax(MinStopDistance(), _Point);
   double nearest = MathMin(HedgeZone(), TpDistance(1));
   for(int n = 2; n <= InpMaxEntries; n++)
      nearest = MathMin(nearest, TpDistance(n));

   if(now.hour < InpStartHour || now.hour >= InpEndHour || (now.day_of_week == 5 && now.hour >= InpFridayEnd))
      why = "outside trading hours";
   else if(InpMaxDailyLoss > 0.0 && g_dayResult <= -InpMaxDailyLoss)
      why = "daily loss limit reached";
   else if(InpMaxSpreadPct > 0.0 && spread > HedgeZone() * InpMaxSpreadPct / 100.0 + _Point / 100)
      why = "spread too high for the hedge zone";
   else if(nearest <= minimum + spread)
      why = "distances are below the broker minimum";
   else if(InpCheckMargin && !MarginCoversLadder())
      why = "free margin does not cover all entries";

   if(why != g_blocked)
   {
      g_blocked = why;
      if(why != "") Print("[EHB] Entry 1 on hold: ", why);
   }
   return why == "";
}

// A hedge refused for margin is what breaks this strategy, so check up front that
// the larger side of the full ladder, plus the allowed loss, fits in free margin.
bool MarginCoversLadder()
{
   double odd = 0.0, even = 0.0, margin = 0.0;
   for(int n = 1; n <= InpMaxEntries; n++)
      if(n % 2 == 1) odd += g_lots[n]; else even += g_lots[n];
   if(!OrderCalcMargin(ORDER_TYPE_BUY, _Symbol, MathMax(odd, even), SymbolInfoDouble(_Symbol, SYMBOL_ASK), margin))
      return false;
   return AccountInfoDouble(ACCOUNT_MARGIN_FREE) >= margin + InpMaxCycleLoss;
}

bool CycleLossReached()
{
   if(InpMaxCycleLoss <= 0.0) return false;
   double result = g_realized;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(PositionGetTicket(i) > 0 && IsOwnPosition())
         result += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   if(result > -InpMaxCycleLoss) return false;
   Print("[EHB] Cycle loss limit reached: ", DoubleToString(result, 2));
   return true;
}

// Profit, swap and commission of one closed entry
double ClosedResult(int seq)
{
   double result = 0.0;
   if(g_ticket[seq] == 0 || !HistorySelectByPosition((long)g_ticket[seq])) return 0.0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
   {
      ulong deal = HistoryDealGetTicket(i);
      result += HistoryDealGetDouble(deal, DEAL_PROFIT) + HistoryDealGetDouble(deal, DEAL_SWAP) +
                HistoryDealGetDouble(deal, DEAL_COMMISSION);
   }
   return result;
}

void AddDayResult(double result)
{
   int today = (int)(TimeCurrent() / 86400);
   if(today != g_day) { g_day = today; g_dayResult = 0.0; }
   g_dayResult += result;
}

//+------------------------------------------------------------------+
//| ORDER PLACEMENT                                                  |
//+------------------------------------------------------------------+
void PlaceHedge(int seq)
{
   if(GetTickCount64() < g_nextPlaceMs) return;

   // Already at the broker (reply was lost earlier)? Adopt it instead of doubling up.
   ulong existing = FindOwnTicket(seq);
   if(existing > 0)
   {
      g_ticket[seq] = existing;
      SaveState();
      return;
   }

   bool   buy   = IsBuy(seq);
   double level = buy ? g_high : g_low;
   double tp    = buy ? UpperExit(seq) : LowerExit(seq);
   double sl    = buy ? LowerExit(g_count) : UpperExit(g_count); // Current TP of the other side
   double ask   = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid   = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   ulong ticket = 0;

   if(buy ? ask >= level : bid <= level)
   {
      // Price jumped over the level before the order was in place
      Print("[EHB] Price is already past the level of entry #", seq, ", entering at market");
      ticket = SendMarket(seq, sl, tp);
   }
   else
   {
      // Too close for a stop order: wait until price moves away or crosses the level
      double gap = buy ? level - ask : bid - level;
      if(gap < MinStopDistance()) return;

      bool ok = buy ? g_trade.BuyStop(g_lots[seq], level, _Symbol, sl, tp, ORDER_TIME_GTC, 0, OrderComment(seq))
                    : g_trade.SellStop(g_lots[seq], level, _Symbol, sl, tp, ORDER_TIME_GTC, 0, OrderComment(seq));
      if(ok && TradeAccepted())
         ticket = g_trade.ResultOrder();
      else
      {
         LogTradeError("place entry", seq);
         g_nextPlaceMs = GetTickCount64() + 1000;
      }
   }

   if(ticket > 0)
   {
      g_ticket[seq] = ticket;
      SaveState();
   }
}

ulong SendMarket(int seq, double sl, double tp)
{
   sl = NormalizeDouble(sl, _Digits);
   tp = NormalizeDouble(tp, _Digits);
   bool ok = IsBuy(seq) ? g_trade.Buy(g_lots[seq], _Symbol, 0.0, sl, tp, OrderComment(seq))
                        : g_trade.Sell(g_lots[seq], _Symbol, 0.0, sl, tp, OrderComment(seq));
   if(ok && TradeAccepted())
      return g_trade.ResultOrder();

   LogTradeError("open entry", seq);
   g_nextPlaceMs = GetTickCount64() + (seq == 1 ? 5000 : 1000);
   return 0;
}

// Bring TP/SL of entries 1..newest in line with the current stage
void SyncStops(int newest)
{
   if(GetTickCount64() < g_nextModifyMs) return;

   double upper   = UpperExit(g_count);
   double lower   = LowerExit(g_count);
   double minDist = MinStopDistance();

   for(int seq = newest; seq >= 1; seq--)
   {
      double sl = 0.0;
      double tp = IsBuy(seq) ? upper : lower;
      if(g_count > 1)
         sl = IsBuy(seq) ? lower : upper;
      else // Beyond the hedge level: only reached if the hedge order is missing
         sl = IsBuy(seq) ? LowerExit(2) : UpperExit(2);
      if(g_phase == PHASE_UNWIND && seq == newest && seq > 1)
         sl = NormalizeDouble(EntryPrice(seq - 1), _Digits);

      if(!PositionSelectByTicket(g_ticket[seq])) continue;
      if(MathAbs(PositionGetDouble(POSITION_SL) - sl) < _Point / 2 &&
         MathAbs(PositionGetDouble(POSITION_TP) - tp) < _Point / 2) continue;

      // Inside the broker's minimum distance: retry on a later tick
      double price = IsBuy(seq) ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(MathAbs(price - tp) < minDist || (sl > 0 && MathAbs(price - sl) < minDist)) continue;

      if(!g_trade.PositionModify(g_ticket[seq], sl, tp) || !TradeAccepted())
      {
         LogTradeError("update TP/SL of entry", seq);
         g_nextModifyMs = GetTickCount64() + 1000;
      }
   }
}

//+------------------------------------------------------------------+
//| BROKER STATE                                                     |
//+------------------------------------------------------------------+
ENUM_TICKET_STATE GetTicketState(ulong ticket, long &closeReason)
{
   if(PositionSelectByTicket(ticket)) return TICKET_OPEN;
   if(OrderSelect(ticket))            return TICKET_PENDING;

   if(HistorySelectByPosition((long)ticket))
   {
      for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
      {
         ulong deal  = HistoryDealGetTicket(i);
         long  entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
         if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
         {
            closeReason = HistoryDealGetInteger(deal, DEAL_REASON);
            return TICKET_CLOSED;
         }
      }
   }
   if(HistoryOrderSelect(ticket))
   {
      long state = HistoryOrderGetInteger(ticket, ORDER_STATE);
      if(state == ORDER_STATE_CANCELED || state == ORDER_STATE_REJECTED || state == ORDER_STATE_EXPIRED)
         return TICKET_CANCELLED;
   }
   return TICKET_UNKNOWN;
}

bool AnyClosed(int upTo)
{
   long reason = 0;
   for(int seq = 1; seq <= upTo; seq++)
      if(GetTicketState(g_ticket[seq], reason) == TICKET_CLOSED)
         return true;
   return false;
}

double EntryPrice(int seq)
{
   return PositionSelectByTicket(g_ticket[seq]) ? PositionGetDouble(POSITION_PRICE_OPEN) : 0.0;
}

bool IsOwnPosition()
{
   return PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == (long)InpMagicNumber;
}

bool IsOwnOrder()
{
   return OrderGetString(ORDER_SYMBOL) == _Symbol && OrderGetInteger(ORDER_MAGIC) == (long)InpMagicNumber;
}

int CountOwnTrades()
{
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(PositionGetTicket(i) > 0 && IsOwnPosition()) n++;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
      if(OrderGetTicket(i) > 0 && IsOwnOrder()) n++;
   return n;
}

string OrderComment(int seq)
{
   return StringFormat("EHB %02d", seq);
}

ulong FindOwnTicket(int seq)
{
   string wanted = OrderComment(seq);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket > 0 && IsOwnPosition() && PositionGetString(POSITION_COMMENT) == wanted) return ticket;
   }
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket > 0 && IsOwnOrder() && OrderGetString(ORDER_COMMENT) == wanted) return ticket;
   }
   return 0;
}

double MinStopDistance()
{
   return (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
}

bool TradeAccepted()
{
   uint code = g_trade.ResultRetcode();
   return code == TRADE_RETCODE_DONE || code == TRADE_RETCODE_PLACED ||
          code == TRADE_RETCODE_DONE_PARTIAL || code == TRADE_RETCODE_NO_CHANGES;
}

void LogTradeError(string action, int seq)
{
   Print("[EHB] FAILED to ", action, (seq > 0 ? " #" + IntegerToString(seq) : ""), ": ",
         g_trade.ResultRetcode(), " ", g_trade.ResultRetcodeDescription());
}

void WarnUnknown(int seq)
{
   if(GetTickCount64() < g_nextWarnMs) return;
   Print("[EHB] Waiting for the terminal to report the state of entry #", seq);
   g_nextWarnMs = GetTickCount64() + 30000;
}

//+------------------------------------------------------------------+
//| SAVED STATE                                                      |
//+------------------------------------------------------------------+
string Key(string name)
{
   return "EHB_" + IntegerToString((long)InpMagicNumber) + "_" + _Symbol + "_" + name;
}

void SetPhase(ENUM_PHASE phase)
{
   g_phase = phase;
   SaveState();
}

void SaveState()
{
   GlobalVariableSet(Key("FirstBuy"), g_firstBuy ? 1.0 : 0.0);
   GlobalVariableSet(Key("Count"), g_count);
   GlobalVariableSet(Key("Top"), g_top);
   GlobalVariableSet(Key("Low"), g_low);
   GlobalVariableSet(Key("High"), g_high);
   GlobalVariableSet(Key("Scale"), g_scale);
   GlobalVariableSet(Key("Realized"), g_realized);
   GlobalVariableSet(Key("Day"), g_day);
   GlobalVariableSet(Key("DayResult"), g_dayResult);
   for(int seq = 1; seq <= MAX_SEQ; seq++)
      GlobalVariableSet(Key("T" + IntegerToString(seq)), (double)g_ticket[seq]);
   GlobalVariableSet(Key("Phase"), (double)g_phase);
   GlobalVariablesFlush();
}

bool LoadState()
{
   if(!GlobalVariableCheck(Key("Phase"))) return false;
   if(GlobalVariableCheck(Key("Day")))
   {
      g_day       = (int)GlobalVariableGet(Key("Day"));
      g_dayResult = GlobalVariableGet(Key("DayResult"));
   }
   ENUM_PHASE phase = (ENUM_PHASE)(int)GlobalVariableGet(Key("Phase"));
   if(phase == PHASE_IDLE) return false;

   g_phase    = phase;
   g_firstBuy = GlobalVariableGet(Key("FirstBuy")) > 0.5;
   g_count    = (int)GlobalVariableGet(Key("Count"));
   g_top      = (int)GlobalVariableGet(Key("Top"));
   g_low      = GlobalVariableGet(Key("Low"));
   g_high     = GlobalVariableGet(Key("High"));
   g_scale    = GlobalVariableCheck(Key("Scale")) ? GlobalVariableGet(Key("Scale")) : 1.0; // 1.0 = cycle from v1
   g_realized = GlobalVariableCheck(Key("Realized")) ? GlobalVariableGet(Key("Realized")) : 0.0;
   for(int seq = 1; seq <= MAX_SEQ; seq++)
      g_ticket[seq] = (ulong)GlobalVariableGet(Key("T" + IntegerToString(seq)));
   return true;
}

void ResetCycle()
{
   g_phase = PHASE_IDLE;
   g_count = 0;
   g_top   = 0;
   g_low   = 0.0;
   g_high  = 0.0;
   g_scale    = 1.0;
   g_realized = 0.0;
   g_settleMs = 0;
   for(int seq = 0; seq <= MAX_SEQ; seq++)
      g_ticket[seq] = 0;
}

//+------------------------------------------------------------------+
//| INPUT CHECKS AND DISPLAY                                         |
//+------------------------------------------------------------------+
void LoadLots()
{
   g_lots[0]  = 0.0;
   g_lots[1]  = InpLot1;   g_lots[2]  = InpLot2;   g_lots[3]  = InpLot3;   g_lots[4]  = InpLot4;
   g_lots[5]  = InpLot5;   g_lots[6]  = InpLot6;   g_lots[7]  = InpLot7;   g_lots[8]  = InpLot8;
   g_lots[9]  = InpLot9;   g_lots[10] = InpLot10;  g_lots[11] = InpLot11;  g_lots[12] = InpLot12;
   g_lots[13] = InpLot13;  g_lots[14] = InpLot14;  g_lots[15] = InpLot15;  g_lots[16] = InpLot16;
}

bool ValidateInputs()
{
   if(InpMaxEntries < 2 || InpMaxEntries > MAX_SEQ)
   {
      Alert("[EHB] Last entry must be between 2 and ", MAX_SEQ);
      return false;
   }
   if(InpEmaPeriod < 1 || InpStage2Last < 2 || InpStage3Last < InpStage2Last || InpStage4Last < InpStage3Last)
   {
      Alert("[EHB] Check the EMA period, and that the stage end entries are in increasing order.");
      return false;
   }
   if(InpAtrPeriod < 1 || InpAtrMultiplier <= 0.0 || InpMaxCycleLoss < 0.0 || InpMaxDailyLoss < 0.0 ||
      InpMaxSpreadPct < 0.0 || InpStartHour < 0 || InpEndHour > 24 || InpStartHour >= InpEndHour)
   {
      Alert("[EHB] Check the ATR, protection and trading hour inputs.");
      return false;
   }
   double minDist = MathMax(MinStopDistance(), _Point);
   if(InpHedgeZone < minDist || InpTpStage1 < minDist || InpTpStage2 < minDist ||
      InpTpStage3 < minDist || InpTpStage4 < minDist || InpTpStage5 < minDist)
   {
      Alert("[EHB] Every distance must be at least the broker minimum of ", DoubleToString(minDist, _Digits));
      return false;
   }

   double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double step   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   for(int seq = 1; seq <= InpMaxEntries; seq++)
   {
      double lot = g_lots[seq];
      if(lot < minLot - 1e-8 || lot > maxLot + 1e-8 || MathAbs(lot / step - MathRound(lot / step)) > 1e-6)
      {
         Alert("[EHB] Lot ", seq, " = ", lot, " is not allowed (min ", minLot, ", max ", maxLot, ", step ", step, ")");
         return false;
      }
   }
   return true;
}

// What the basket makes if it exits on the newest entry's side, before spread,
// commission and swap. A negative line means the lots are too small for that step.
void PrintExitTable()
{
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize <= 0) return;

   double scale = g_scale;
   if(g_phase == PHASE_IDLE && !UpdateScale())
      Print("[EHB] ATR not ready yet: results below use the unscaled distances");

   double odd = 0.0, even = 0.0;
   for(int n = 1; n <= InpMaxEntries; n++)
   {
      if(n % 2 == 1) odd += g_lots[n]; else even += g_lots[n];
      double win    = (n % 2 == 1) ? odd : even;
      double lose   = (n % 2 == 1) ? even : odd;
      double tpDist = TpDistance(n);
      double result = (win * tpDist - lose * (HedgeZone() + tpDist)) / tickSize * tickValue;
      Print("[EHB] Exit at TP after entry #", n, ": lots open ", DoubleToString(odd + even, 2),
            ", result ", DoubleToString(result, 2), (result < 0 ? "  <-- LOSS, lots too small" : ""));
   }
   g_scale = scale;
}

string PhaseName()
{
   switch(g_phase)
   {
      case PHASE_IDLE:    return "waiting for signal";
      case PHASE_BUILD:   return "adding entries";
      case PHASE_UNWIND:  return "unwinding";
      case PHASE_CLOSING: return "closing";
      case PHASE_HALT:    return "HALTED - see alert";
   }
   return "";
}

void ShowStatus()
{
   if(MQLInfoInteger(MQL_TESTER) && !MQLInfoInteger(MQL_VISUAL_MODE)) return;

   string text = "EMA Hedge Bot: " + PhaseName();
   if(g_phase == PHASE_IDLE && g_blocked != "")
      text += "\nOn hold: " + g_blocked;
   text += "\nToday: " + DoubleToString(g_dayResult, 2);
   if(g_count > 0)
      text += "\nEntries triggered: " + IntegerToString(g_count) + " / " + IntegerToString(InpMaxEntries) +
              "\nBuy level: "  + DoubleToString(g_high, _Digits) + "   Sell level: " + DoubleToString(g_low, _Digits) +
              "\nUpper exit: " + DoubleToString(UpperExit(g_count), _Digits) +
              "   Lower exit: " + DoubleToString(LowerExit(g_count), _Digits);
   Comment(text);
}
//+------------------------------------------------------------------+
