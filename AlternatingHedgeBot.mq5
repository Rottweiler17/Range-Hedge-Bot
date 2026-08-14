//+------------------------------------------------------------------+
//|                                        AlternatingHedgeBot.mq5   |
//|                                  Copyright 2026, Range Hedge Bot |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Copyright 2026, Range Hedge Bot"
#property link      "https://www.mql5.com"
#property version   "1.00"
#property description "MT5 Alternating Hedge Range Bot - Accumulating Range Hedge EA"

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\OrderInfo.mqh>

//+------------------------------------------------------------------+
//| ENUMERATIONS                                                     |
//+------------------------------------------------------------------+
enum ENUM_INITIAL_DIR
{
   INITIAL_BUY_FIRST  = 0, // Buy First
   INITIAL_SELL_FIRST = 1  // Sell First
};

enum ENUM_NEW_CYCLE_POLICY
{
   POLICY_WAIT_FOR_PREVIOUS    = 0, // Wait for previous cycle to finish
   POLICY_FORCE_CLOSE_PREVIOUS = 1, // Force close previous cycle
   POLICY_ALLOW_MULTIPLE       = 2  // Allow multiple cycles
};

enum ENUM_EA_STATE
{
   STATE_WAITING_FOR_REFERENCE, // Waiting for reference candle to close
   STATE_REFERENCE_LOCKED,      // Reference High/Low locked
   STATE_INITIAL_ORDERS_PLACED, // Initial Buy & Sell stop orders placed
   STATE_ENTRY_SEQUENCE,        // Entry sequence active (entries 1..N)
   STATE_MAX_ENTRY_REACHED,     // Max entries triggered
   STATE_UNWIND_MODE,           // Unwind mode active
   STATE_CYCLE_COMPLETE,        // Current cycle complete
   STATE_ERROR                  // Critical error / halt
};

enum ENUM_ENTRY_STATUS
{
   STATUS_NONE          = 0,
   STATUS_PENDING       = 1,
   STATUS_OPEN          = 2,
   STATUS_CLOSED_TP     = 3,
   STATUS_CLOSED_UNWIND = 4,
   STATUS_CANCELLED     = 5
};

//+------------------------------------------------------------------+
//| STRUCTURES                                                       |
//+------------------------------------------------------------------+
struct SequenceEntry
{
   int               sequenceNum;    // Sequence index 1..MaxEntries
   ENUM_POSITION_TYPE direction;     // POSITION_TYPE_BUY or POSITION_TYPE_SELL
   double            lot;            // Lot size
   double            entryPrice;     // Planned entry price (RefHigh or RefLow)
   double            tpPrice;        // Calculated TP price
   ulong             positionTicket; // Open position ticket (0 if none)
   ulong             pendingTicket;  // Pending order ticket (0 if none)
   ENUM_ENTRY_STATUS status;         // Current status
   datetime          refCandleTime;  // Reference candle timestamp
};

//+------------------------------------------------------------------+
//| INPUT PARAMETERS                                                 |
//+------------------------------------------------------------------+
input group "=== Reference Candle Settings ==="
input ENUM_TIMEFRAMES InpRefTimeframe  = PERIOD_M5;   // Reference Timeframe
input int             InpRefHour       = 8;           // Reference Hour (0-23)
input int             InpRefMinute     = 0;           // Reference Minute (0-59)

input group "=== Configurable Lot Sizes (1 - 10) ==="
input double          InpLot1          = 0.01;        // Lot 1
input double          InpLot2          = 0.02;        // Lot 2
input double          InpLot3          = 0.03;        // Lot 3
input double          InpLot4          = 0.06;        // Lot 4
input double          InpLot5          = 0.09;        // Lot 5
input double          InpLot6          = 0.12;        // Lot 6
input double          InpLot7          = 0.15;        // Lot 7
input double          InpLot8          = 0.18;        // Lot 8
input double          InpLot9          = 0.21;        // Lot 9
input double          InpLot10         = 0.24;        // Lot 10

input group "=== Strategy Parameters ==="
input int                   InpMaxEntries          = 10;                // Max Entries (Default 10)
input double                InpRewardRatio         = 2.0;               // Reward Ratio (TP = Range * RewardRatio)
input bool                  InpCloseAllOnAnyTP     = true;              // Close ALL Running Positions whenever ANY trade hits TP (1..10)
input bool                  InpCloseAllOnMaxEntryTP= true;              // Close All Running Positions when TP is hit after MaxEntries
input ENUM_INITIAL_DIR      InpInitialDirection    = INITIAL_BUY_FIRST; // Initial Sequence Direction
input ulong                 InpMagicNumber         = 123456;            // EA Magic Number
input ENUM_NEW_CYCLE_POLICY InpNewCyclePolicy      = POLICY_WAIT_FOR_PREVIOUS; // New Cycle Policy

input group "=== Execution & Spread Filters ==="
input bool            InpEnableSpreadFilter = false;       // Enable Spread Filter
input int             InpMaxSpreadPoints    = 30;          // Max Spread (Points)
input ulong           InpMaxDeviationPoints = 10;          // Max Slippage/Deviation (Points)

input group "=== Risk & Safety Controls ==="
input double          InpMaxFloatingLoss    = 0.0;         // Max Floating Loss ($/Account Currency, 0=Disabled)
input double          InpMaxDrawdownPercent = 0.0;         // Max Drawdown % (0=Disabled)
input double          InpMaxTotalLots       = 0.0;         // Max Combined Open Lots (0=Disabled)
input bool            InpAllowManualIntervention = false;  // Allow Manual Intervention

//+------------------------------------------------------------------+
//| GLOBAL VARIABLES                                                 |
//+------------------------------------------------------------------+
CTrade            g_trade;
CPositionInfo     g_posInfo;
COrderInfo        g_orderInfo;

ENUM_EA_STATE     g_state = STATE_WAITING_FOR_REFERENCE;
datetime          g_refCandleTime = 0;
double            g_refHigh       = 0.0;
double            g_refLow        = 0.0;
double            g_rangeDistance = 0.0;
string            g_cycleID       = "";

SequenceEntry     g_stack[];
int               g_stackSize     = 0;
datetime          g_lastClosedRefTime = 0; // Remembers finished cycles
datetime          g_lastSpreadLogTime = 0;

const string      PREFIX_HLINE_HIGH = "RHB_RefHigh_";
const string      PREFIX_HLINE_LOW  = "RHB_RefLow_";

// Forward declarations
void ResetStack();
void SetupSequencePlan();
bool PlacePendingOrder(int seqNum, ENUM_POSITION_TYPE dir);
void SyncStackWithBroker();
bool RecoverState();
void ReconstructRefHighLow();
ulong FindPositionBySeqNum(int seqNum);
double GetConfiguredLot(int seqNum);
double NormalizeVolume(double lot);
double NormalizePrice(double price);
bool CheckSpreadFilter();
bool CheckSafetyLimits();
string BuildOrderComment(int seqNum, ENUM_POSITION_TYPE dir);
int ParseCommentSeqNum(string comment);
string ParseCommentCycleID(string comment);
void UpdateChartVisuals();
void UpdateChartDashboard();
void CloseAllCyclePositions(string reason);
void ProcessWaitingForReference();
void ProcessReferenceLocked();
void ProcessInitialOrdersPlaced();
void ProcessEntrySequence();
void ProcessUnwindMode();
void ProcessCycleComplete();

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   // 1. Account Mode Validation (Must be HEDGING)
   ENUM_ACCOUNT_MARGIN_MODE marginMode = (ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE);
   if(marginMode != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   {
      Alert("[RHB ERROR] MT5 Alternating Hedge Bot REQUIRES a Hedging account! Netting/Exchange accounts are not supported.");
      Print("[RHB ERROR] Account margin mode is ", EnumToString(marginMode), ". Initialization aborted.");
      return INIT_FAILED;
   }

   // 2. Validate Inputs
   if(InpMaxEntries < 1)
   {
      Alert("[RHB ERROR] MaxEntries must be at least 1.");
      return INIT_PARAMETERS_INCORRECT;
   }

   // 3. Configure CTrade instance
   g_trade.SetExpertMagicNumber(InpMagicNumber);
   g_trade.SetDeviationInPoints(InpMaxDeviationPoints);
   g_trade.SetTypeFillingBySymbol(_Symbol);

   // 4. Initialize Stack Structure
   g_stackSize = InpMaxEntries;
   ArrayResize(g_stack, g_stackSize);
   ResetStack();

   // 5. Attempt Restart State Recovery
   Print("[RHB] Initializing EA on ", _Symbol, ". Checking existing state...");
   bool recovered = RecoverState();

   if(recovered)
   {
      Print("[RHB] Successfully recovered active cycle: ", g_cycleID, " State: ", EnumToString(g_state));
   }
   else
   {
      g_state = STATE_WAITING_FOR_REFERENCE;
      Print("[RHB] No active cycle found. State set to WAITING_FOR_REFERENCE.");
   }

   UpdateChartVisuals();
   UpdateChartDashboard();
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   Comment("");
   // Clean up horizontal lines if cycle is complete or EA removed
   if(reason == REASON_REMOVE || g_state == STATE_CYCLE_COMPLETE)
   {
      ObjectsDeleteAll(0, PREFIX_HLINE_HIGH);
      ObjectsDeleteAll(0, PREFIX_HLINE_LOW);
   }
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
   // 1. Safety Controls Check
   if(!CheckSafetyLimits())
   {
      UpdateChartDashboard();
      return;
   }

   // 2. State Machine Processing
   switch(g_state)
   {
      case STATE_WAITING_FOR_REFERENCE:
         ProcessWaitingForReference();
         break;

      case STATE_REFERENCE_LOCKED:
         ProcessReferenceLocked();
         break;

      case STATE_INITIAL_ORDERS_PLACED:
         ProcessInitialOrdersPlaced();
         break;

      case STATE_ENTRY_SEQUENCE:
         ProcessEntrySequence();
         break;

      case STATE_MAX_ENTRY_REACHED:
         g_state = STATE_UNWIND_MODE;
         Print("[RHB] Transitioning to UNWIND MODE.");
         ProcessUnwindMode();
         break;

      case STATE_UNWIND_MODE:
         ProcessUnwindMode();
         break;

      case STATE_CYCLE_COMPLETE:
         ProcessCycleComplete();
         break;

      case STATE_ERROR:
         // Halted due to safety or manual intervention failure
         break;
   }

   // 3. Keep visual dashboard refreshed
   UpdateChartDashboard();
}

//+------------------------------------------------------------------+
//| Trade Transaction Event Handling                                 |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction& trans,
                        const MqlTradeRequest& request,
                        const MqlTradeResult& result)
{
   // Process transactions relevant to our Magic Number & Symbol
   if(trans.type == TRADE_TRANSACTION_ORDER_ADD || 
      trans.type == TRADE_TRANSACTION_ORDER_DELETE ||
      trans.type == TRADE_TRANSACTION_HISTORY_ADD)
   {
      // Sync state stack on trade transactions
      SyncStackWithBroker();
   }
}

//+------------------------------------------------------------------+
//| STATE 1: WAITING FOR REFERENCE CANDLE                            |
//+------------------------------------------------------------------+
void ProcessWaitingForReference()
{
   // Look for closed reference candle on InpRefTimeframe
   datetime times[];
   ArraySetAsSeries(times, true);
   if(CopyTime(_Symbol, InpRefTimeframe, 0, 10, times) <= 0) return;

   // Check closed bars (index >= 1)
   MqlRates rates[];
   ArraySetAsSeries(rates, true);
   if(CopyRates(_Symbol, InpRefTimeframe, 1, 5, rates) <= 0) return;

   for(int i = 0; i < ArraySize(rates); i++)
   {
      MqlDateTime dt;
      TimeToStruct(rates[i].time, dt);

      if(dt.hour == InpRefHour && dt.min == InpRefMinute)
      {
         // Verify it's a new reference candle we haven't processed yet
         if(rates[i].time <= g_lastClosedRefTime)
            continue;

         // Check NewCyclePolicy
         if(g_state == STATE_WAITING_FOR_REFERENCE)
         {
            g_refCandleTime = rates[i].time;
            g_refHigh       = NormalizePrice(rates[i].high);
            g_refLow        = NormalizePrice(rates[i].low);
            g_rangeDistance = NormalizePrice(g_refHigh - g_refLow);

            if(g_rangeDistance <= 0)
            {
               Print("[RHB WARNING] Invalid reference candle range (High == Low). Waiting for next candle.");
               return;
            }

            g_cycleID = TimeToString(g_refCandleTime, TIME_DATE|TIME_MINUTES);
            StringReplace(g_cycleID, ".", "");
            StringReplace(g_cycleID, ":", "");
            StringReplace(g_cycleID, " ", "_");

            Print("[REFERENCE] Candle Closed at ", TimeToString(g_refCandleTime), 
                  " | High=", DoubleToString(g_refHigh, _Digits), 
                  " | Low=", DoubleToString(g_refLow, _Digits), 
                  " | Range=", DoubleToString(g_rangeDistance, _Digits));

            g_state = STATE_REFERENCE_LOCKED;
            UpdateChartVisuals();
            return;
         }
      }
   }
}

//+------------------------------------------------------------------+
//| STATE 2: REFERENCE LOCKED -> PLACE INITIAL ORDERS                |
//+------------------------------------------------------------------+
void ProcessReferenceLocked()
{
   ResetStack();
   SetupSequencePlan();

   // Place initial Buy Stop #1 and Sell Stop #1
   if(!CheckSpreadFilter()) return;

   Print("[INITIAL] Placing Initial Pending Orders #1...");

   bool buyPlaced  = PlacePendingOrder(1, POSITION_TYPE_BUY);
   bool sellPlaced = PlacePendingOrder(1, POSITION_TYPE_SELL);

   if(buyPlaced && sellPlaced)
   {
      g_state = STATE_INITIAL_ORDERS_PLACED;
      Print("[INITIAL] Both Buy Stop #1 and Sell Stop #1 successfully placed.");
   }
   else
   {
      Print("[RHB ERROR] Failed to place both initial orders. Will retry on next tick.");
   }
}

//+------------------------------------------------------------------+
//| STATE 3: INITIAL ORDERS PLACED -> WAIT FOR FIRST TRIGGER         |
//+------------------------------------------------------------------+
void ProcessInitialOrdersPlaced()
{
   SyncStackWithBroker();

   // Check if either Entry #1 Buy or Entry #1 Sell has opened
   ulong openTicket = 0;
   ENUM_POSITION_TYPE triggeredDir = POSITION_TYPE_BUY;

   // Check Buy #1 position
   if(g_stack[0].positionTicket > 0 && PositionSelectByTicket(g_stack[0].positionTicket))
   {
      openTicket   = g_stack[0].positionTicket;
      triggeredDir = g_stack[0].direction;
   }
   // Also check if any position matching sequence 1 has opened
   if(openTicket == 0)
   {
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         if(g_posInfo.SelectByIndex(i))
         {
            if(g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
            {
               int seqNum = ParseCommentSeqNum(g_posInfo.Comment());
               if(seqNum == 1)
               {
                  openTicket   = g_posInfo.Ticket();
                  triggeredDir = g_posInfo.PositionType();
                  break;
               }
            }
         }
      }
   }

   if(openTicket > 0)
   {
      Print("[TRIGGER] First Initial Entry #1 Triggered! Position Ticket=", openTicket, " Dir=", EnumToString(triggeredDir));

      // Rule 6: Delete ONLY the unused initial opposite pending order!
      ENUM_POSITION_TYPE oppositeDir = (triggeredDir == POSITION_TYPE_BUY) ? POSITION_TYPE_SELL : POSITION_TYPE_BUY;
      
      // Find and delete initial opposite pending order #1
      for(int i = OrdersTotal() - 1; i >= 0; i--)
      {
         if(g_orderInfo.SelectByIndex(i))
         {
            if(g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
            {
               int seq = ParseCommentSeqNum(g_orderInfo.Comment());
               if(seq == 1)
               {
                  Print("[INITIAL-CLEANUP] Deleting initial unused pending order #1 ticket=", g_orderInfo.Ticket());
                  g_trade.OrderDelete(g_orderInfo.Ticket());
               }
            }
         }
      }

      // Mark sequence 1 as OPEN
      g_stack[0].status = STATUS_OPEN;
      g_stack[0].positionTicket = openTicket;

      // Immediately place NEXT pending order #2 on opposite side!
      if(InpMaxEntries >= 2)
      {
         Print("[NEXT] Placing Pending Order #2...");
         PlacePendingOrder(2, oppositeDir);
      }

      g_state = STATE_ENTRY_SEQUENCE;
   }
}

//+------------------------------------------------------------------+
//| STATE 4: ENTRY SEQUENCE (Entries 2..MaxEntries)                  |
//+------------------------------------------------------------------+
void ProcessEntrySequence()
{
   SyncStackWithBroker();

   // Check if ANY open position (e.g. 3rd trade, 5th trade) reaches its Take Profit price
   if(InpCloseAllOnAnyTP)
   {
      double currentBid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double currentAsk = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

      for(int i = 0; i < g_stackSize; i++)
      {
         if(g_stack[i].status == STATUS_OPEN && g_stack[i].positionTicket > 0 && g_stack[i].tpPrice > 0)
         {
            if(g_stack[i].direction == POSITION_TYPE_BUY && currentBid >= g_stack[i].tpPrice)
            {
               Print("[TP BASKET CLOSE] BUY Entry #", g_stack[i].sequenceNum, " reached TP level (", DoubleToString(currentBid, _Digits), " >= ", DoubleToString(g_stack[i].tpPrice, _Digits), "). Closing ALL running positions!");
               CloseAllCyclePositions("TP Reached on BUY #" + (string)g_stack[i].sequenceNum);
               return;
            }
            else if(g_stack[i].direction == POSITION_TYPE_SELL && currentAsk <= g_stack[i].tpPrice)
            {
               Print("[TP BASKET CLOSE] SELL Entry #", g_stack[i].sequenceNum, " reached TP level (", DoubleToString(currentAsk, _Digits), " <= ", DoubleToString(g_stack[i].tpPrice, _Digits), "). Closing ALL running positions!");
               CloseAllCyclePositions("TP Reached on SELL #" + (string)g_stack[i].sequenceNum);
               return;
            }
         }
      }
   }

   // Find highest sequence entry currently OPEN
   int highestOpenSeq = 0;
   int waitingPendingSeq = 0;

   for(int i = 0; i < g_stackSize; i++)
   {
      if(g_stack[i].status == STATUS_OPEN)
      {
         if(g_stack[i].sequenceNum > highestOpenSeq)
            highestOpenSeq = g_stack[i].sequenceNum;
      }
      if(g_stack[i].status == STATUS_PENDING && g_stack[i].pendingTicket > 0)
      {
         waitingPendingSeq = g_stack[i].sequenceNum;
      }
   }

   // Check if we hit MaxEntries
   if(highestOpenSeq >= InpMaxEntries)
   {
      Print("[MAX ENTRIES] Entry #", highestOpenSeq, " triggered. Maximum entry reached.");
      g_state = STATE_MAX_ENTRY_REACHED;
      return;
   }

   // If current pending order triggered, place next pending order WITHOUT deleting anything!
   // Example: If highest open is #2 and there is no pending order #3, place #3!
   int nextSeqToPlace = highestOpenSeq + 1;
   if(nextSeqToPlace <= InpMaxEntries && waitingPendingSeq != nextSeqToPlace)
   {
      // Ensure pending order for nextSeqToPlace does not already exist
      bool alreadyPending = false;
      for(int o = OrdersTotal() - 1; o >= 0; o--)
      {
         if(g_orderInfo.SelectByIndex(o))
         {
            if(g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
            {
               if(ParseCommentSeqNum(g_orderInfo.Comment()) == nextSeqToPlace)
               {
                  alreadyPending = true;
                  break;
               }
            }
         }
      }

      if(!alreadyPending)
      {
         if(!CheckSpreadFilter()) return;

         // Direction alternates from highest open position
         ENUM_POSITION_TYPE lastOpenDir = g_stack[highestOpenSeq - 1].direction;
         ENUM_POSITION_TYPE nextPendingDir = (lastOpenDir == POSITION_TYPE_BUY) ? POSITION_TYPE_SELL : POSITION_TYPE_BUY;

         Print("[NEXT] Entry #", highestOpenSeq, " triggered. Placing Next Pending Order #", nextSeqToPlace, " (NO deletion of existing positions)...");
         PlacePendingOrder(nextSeqToPlace, nextPendingDir);
      }
   }
}

//+------------------------------------------------------------------+
//| STATE 5: UNWIND MODE                                             |
//+------------------------------------------------------------------+
void ProcessUnwindMode()
{
   SyncStackWithBroker();

   // Find the highest sequence entry that is currently STATUS_OPEN
   int highestOpenIdx = -1;
   for(int i = g_stackSize - 1; i >= 0; i--)
   {
      if(g_stack[i].status == STATUS_OPEN && g_stack[i].positionTicket > 0)
      {
         if(PositionSelectByTicket(g_stack[i].positionTicket))
         {
            highestOpenIdx = i;
            break;
         }
      }
   }

   // If no positions remain OPEN, cycle is complete!
   if(highestOpenIdx == -1)
   {
      Print("[UNWIND] All sequence positions closed. Unwind complete.");
      g_state = STATE_CYCLE_COMPLETE;
      return;
   }

   // Boundary check for closing highest remaining open position
   SequenceEntry highestEntry = g_stack[highestOpenIdx];
   double currentBid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double currentAsk = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   // Check if 10th entry (or any open position) reaches its Take Profit price
   if(InpCloseAllOnMaxEntryTP)
   {
      for(int i = 0; i < g_stackSize; i++)
      {
         if(g_stack[i].status == STATUS_OPEN && g_stack[i].positionTicket > 0 && g_stack[i].tpPrice > 0)
         {
            if(g_stack[i].direction == POSITION_TYPE_BUY && currentBid >= g_stack[i].tpPrice)
            {
               Print("[MAX ENTRY TP] BUY Entry #", g_stack[i].sequenceNum, " reached TP level (", DoubleToString(currentBid, _Digits), " >= ", DoubleToString(g_stack[i].tpPrice, _Digits), "). Closing ALL running positions!");
               CloseAllCyclePositions("Max Entry TP Reached (BUY #" + (string)g_stack[i].sequenceNum + ")");
               return;
            }
            else if(g_stack[i].direction == POSITION_TYPE_SELL && currentAsk <= g_stack[i].tpPrice)
            {
               Print("[MAX ENTRY TP] SELL Entry #", g_stack[i].sequenceNum, " reached TP level (", DoubleToString(currentAsk, _Digits), " <= ", DoubleToString(g_stack[i].tpPrice, _Digits), "). Closing ALL running positions!");
               CloseAllCyclePositions("Max Entry TP Reached (SELL #" + (string)g_stack[i].sequenceNum + ")");
               return;
            }
         }
      }
   }

   // Closing a SELL uses Ask price (reaches ReferenceHigh)
   if(highestEntry.direction == POSITION_TYPE_SELL)
   {
      if(currentAsk >= g_refHigh)
      {
         Print("[UNWIND] Price reached ReferenceHigh (", DoubleToString(currentAsk, _Digits),
               " >= ", DoubleToString(g_refHigh, _Digits), "). Closing SELL #", highestEntry.sequenceNum, " Ticket=", highestEntry.positionTicket);

         if(g_trade.PositionClose(highestEntry.positionTicket))
         {
            g_stack[highestOpenIdx].status = STATUS_CLOSED_UNWIND;
            g_stack[highestOpenIdx].positionTicket = 0;
            Print("[UNWIND] Position SELL #", highestEntry.sequenceNum, " successfully closed.");
         }
      }
   }
   // Closing a BUY uses Bid price (reaches ReferenceLow)
   else if(highestEntry.direction == POSITION_TYPE_BUY)
   {
      if(currentBid <= g_refLow)
      {
         Print("[UNWIND] Price reached ReferenceLow (", DoubleToString(currentBid, _Digits),
               " <= ", DoubleToString(g_refLow, _Digits), "). Closing BUY #", highestEntry.sequenceNum, " Ticket=", highestEntry.positionTicket);

         if(g_trade.PositionClose(highestEntry.positionTicket))
         {
            g_stack[highestOpenIdx].status = STATUS_CLOSED_UNWIND;
            g_stack[highestOpenIdx].positionTicket = 0;
            Print("[UNWIND] Position BUY #", highestEntry.sequenceNum, " successfully closed.");
         }
      }
   }
}

//+------------------------------------------------------------------+
//| STATE 6: CYCLE COMPLETE                                          |
//+------------------------------------------------------------------+
void ProcessCycleComplete()
{
   g_lastClosedRefTime = g_refCandleTime;

   if(InpNewCyclePolicy == POLICY_WAIT_FOR_PREVIOUS)
   {
      Print("[CYCLE COMPLETE] Cycle ", g_cycleID, " finished. Waiting for next reference candle.");
      g_state = STATE_WAITING_FOR_REFERENCE;
      g_cycleID = "";
      ResetStack();
   }
   else if(InpNewCyclePolicy == POLICY_FORCE_CLOSE_PREVIOUS)
   {
      g_state = STATE_WAITING_FOR_REFERENCE;
      g_cycleID = "";
      ResetStack();
   }
   else if(InpNewCyclePolicy == POLICY_ALLOW_MULTIPLE)
   {
      g_state = STATE_WAITING_FOR_REFERENCE;
      g_cycleID = "";
      ResetStack();
   }
}

//+------------------------------------------------------------------+
//| HELPER: Setup Sequence Plan                                      |
//+------------------------------------------------------------------+
void SetupSequencePlan()
{
   ENUM_POSITION_TYPE currentDir = (InpInitialDirection == INITIAL_BUY_FIRST) ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;

   for(int i = 0; i < g_stackSize; i++)
   {
      g_stack[i].sequenceNum    = i + 1;
      g_stack[i].direction      = currentDir;
      g_stack[i].lot            = GetConfiguredLot(i + 1);
      g_stack[i].entryPrice     = (currentDir == POSITION_TYPE_BUY) ? g_refHigh : g_refLow;
      
      // TP Calculation: BuyTP = Entry + Range*RR | SellTP = Entry - Range*RR
      if(currentDir == POSITION_TYPE_BUY)
         g_stack[i].tpPrice     = NormalizePrice(g_stack[i].entryPrice + (g_rangeDistance * InpRewardRatio));
      else
         g_stack[i].tpPrice     = NormalizePrice(g_stack[i].entryPrice - (g_rangeDistance * InpRewardRatio));

      g_stack[i].positionTicket = 0;
      g_stack[i].pendingTicket  = 0;
      g_stack[i].status         = STATUS_NONE;
      g_stack[i].refCandleTime  = g_refCandleTime;

      // Alternate direction for next entry
      currentDir = (currentDir == POSITION_TYPE_BUY) ? POSITION_TYPE_SELL : POSITION_TYPE_BUY;
   }
}

//+------------------------------------------------------------------+
//| HELPER: Place Pending Order                                      |
//+------------------------------------------------------------------+
bool PlacePendingOrder(int seqNum, ENUM_POSITION_TYPE dir)
{
   int idx = seqNum - 1;
   if(idx < 0 || idx >= g_stackSize) return false;

   double lot       = GetConfiguredLot(seqNum);
   double price     = (dir == POSITION_TYPE_BUY) ? g_refHigh : g_refLow;
   double tp        = (dir == POSITION_TYPE_BUY) ? 
                      NormalizePrice(price + (g_rangeDistance * InpRewardRatio)) : 
                      NormalizePrice(price - (g_rangeDistance * InpRewardRatio));
   double sl        = 0.0; // STRICT RULE: NO STOP LOSS

   ENUM_ORDER_TYPE orderType = (dir == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY_STOP : ORDER_TYPE_SELL_STOP;
   string comment            = BuildOrderComment(seqNum, dir);

   // Verify current market distance to avoid INVALID_STOPS error
   double currentAsk = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double currentBid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   long stopsLevel   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double minDistance = stopsLevel * _Point;

   if(dir == POSITION_TYPE_BUY && price <= currentAsk + minDistance)
   {
      // If price has already passed boundary, adjust or execute
      price = NormalizePrice(currentAsk + minDistance + _Point);
   }
   else if(dir == POSITION_TYPE_SELL && price >= currentBid - minDistance)
   {
      price = NormalizePrice(currentBid - minDistance - _Point);
   }

   Print("[ORDER] Placing ", EnumToString(orderType), " #", seqNum, " Lot=", lot, " Price=", price, " TP=", tp, " SL=0 (Comment=", comment, ")");

   if(g_trade.OrderOpen(_Symbol, orderType, lot, 0.0, price, sl, tp, ORDER_TIME_GTC, 0, comment))
   {
      ulong orderTicket = g_trade.ResultOrder();
      g_stack[idx].pendingTicket = orderTicket;
      g_stack[idx].status        = STATUS_PENDING;
      g_stack[idx].direction     = dir;
      g_stack[idx].lot           = lot;
      g_stack[idx].entryPrice    = price;
      g_stack[idx].tpPrice       = tp;

      Print("[ORDER SUCCESS] Pending order #", seqNum, " placed successfully. Ticket=", orderTicket);
      return true;
   }
   else
   {
      Print("[ORDER FAILED] Error placing pending order #", seqNum, ". Code=", g_trade.ResultRetcode(), " Desc=", g_trade.ResultRetcodeDescription());
      return false;
   }
}

//+------------------------------------------------------------------+
//| HELPER: Sync Internal Stack with MT5 Broker                      |
//+------------------------------------------------------------------+
void SyncStackWithBroker()
{
   // 1. Mark missing tickets
   for(int i = 0; i < g_stackSize; i++)
   {
      if(g_stack[i].status == STATUS_PENDING && g_stack[i].pendingTicket > 0)
      {
         if(!OrderSelect(g_stack[i].pendingTicket))
         {
            // Pending order ticket no longer exists in pending orders list
            // Check if it converted into an open position
            ulong posTicket = FindPositionBySeqNum(g_stack[i].sequenceNum);
            if(posTicket > 0)
            {
               g_stack[i].status = STATUS_OPEN;
               g_stack[i].positionTicket = posTicket;
               g_stack[i].pendingTicket = 0;
               Print("[SYNC] Pending Order #", g_stack[i].sequenceNum, " converted to Open Position Ticket=", posTicket);
            }
            else
            {
               g_stack[i].pendingTicket = 0;
            }
         }
      }

      if(g_stack[i].status == STATUS_OPEN && g_stack[i].positionTicket > 0)
      {
         if(!PositionSelectByTicket(g_stack[i].positionTicket))
         {
            // Position closed by TP or manual
            g_stack[i].status = STATUS_CLOSED_TP;
            Print("[SYNC] Position #", g_stack[i].sequenceNum, " ticket=", g_stack[i].positionTicket, " closed (TP or broker execution).");
            g_stack[i].positionTicket = 0;

            // If TP hit close-all is enabled, close all remaining running positions immediately!
            if(InpCloseAllOnAnyTP || (InpCloseAllOnMaxEntryTP && (g_state == STATE_MAX_ENTRY_REACHED || g_state == STATE_UNWIND_MODE || g_stack[i].sequenceNum >= InpMaxEntries)))
            {
               Print("[SYNC TP BASKET CLOSE] Entry #", g_stack[i].sequenceNum, " closed by TP. Closing ALL remaining running positions and deleting pending orders!");
               CloseAllCyclePositions("TP hit on Entry #" + (string)g_stack[i].sequenceNum);
               return;
            }
         }
      }
   }

   // 2. Scan open positions on symbol with MagicNumber
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      if(g_posInfo.SelectByIndex(p))
      {
         if(g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
         {
            int seqNum = ParseCommentSeqNum(g_posInfo.Comment());
            if(seqNum >= 1 && seqNum <= g_stackSize)
            {
               int idx = seqNum - 1;
               g_stack[idx].positionTicket = g_posInfo.Ticket();
               g_stack[idx].status         = STATUS_OPEN;
               g_stack[idx].direction      = g_posInfo.PositionType();
               g_stack[idx].lot            = g_posInfo.Volume();
            }
         }
      }
   }

   // 3. Scan pending orders on symbol with MagicNumber
   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      if(g_orderInfo.SelectByIndex(o))
      {
         if(g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
         {
            int seqNum = ParseCommentSeqNum(g_orderInfo.Comment());
            if(seqNum >= 1 && seqNum <= g_stackSize)
            {
               int idx = seqNum - 1;
               if(g_stack[idx].status != STATUS_OPEN)
               {
                  g_stack[idx].pendingTicket = g_orderInfo.Ticket();
                  g_stack[idx].status        = STATUS_PENDING;
               }
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| HELPER: State Recovery After Restart                             |
//+------------------------------------------------------------------+
bool RecoverState()
{
   SyncStackWithBroker();

   int openCount = 0;
   int pendingCount = 0;
   int highestSeq = 0;
   string detectedCycleID = "";

   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      if(g_posInfo.SelectByIndex(p))
      {
         if(g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
         {
            openCount++;
            int seq = ParseCommentSeqNum(g_posInfo.Comment());
            if(seq > highestSeq) highestSeq = seq;
            if(detectedCycleID == "") detectedCycleID = ParseCommentCycleID(g_posInfo.Comment());
         }
      }
   }

   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      if(g_orderInfo.SelectByIndex(o))
      {
         if(g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
         {
            pendingCount++;
            int seq = ParseCommentSeqNum(g_orderInfo.Comment());
            if(seq > highestSeq) highestSeq = seq;
            if(detectedCycleID == "") detectedCycleID = ParseCommentCycleID(g_orderInfo.Comment());
         }
      }
   }

   if(openCount == 0 && pendingCount == 0)
      return false; // No active cycle to recover

   g_cycleID = (detectedCycleID != "") ? detectedCycleID : "RECOVERED";

   // Recover reference High/Low from open positions or chart
   ReconstructRefHighLow();

   if(highestSeq >= InpMaxEntries && pendingCount == 0)
   {
      g_state = STATE_UNWIND_MODE;
   }
   else if(openCount > 0)
   {
      g_state = STATE_ENTRY_SEQUENCE;
   }
   else if(pendingCount > 0)
   {
      g_state = STATE_INITIAL_ORDERS_PLACED;
   }

   return true;
}

//+------------------------------------------------------------------+
//| HELPER: Reconstruct Reference High & Low from positions          |
//+------------------------------------------------------------------+
void ReconstructRefHighLow()
{
   for(int i = 0; i < g_stackSize; i++)
   {
      if(g_stack[i].status == STATUS_OPEN || g_stack[i].status == STATUS_PENDING)
      {
         if(g_stack[i].direction == POSITION_TYPE_BUY && g_stack[i].entryPrice > 0)
            g_refHigh = g_stack[i].entryPrice;
         if(g_stack[i].direction == POSITION_TYPE_SELL && g_stack[i].entryPrice > 0)
            g_refLow = g_stack[i].entryPrice;
      }
   }

   if(g_refHigh > 0 && g_refLow > 0 && g_refHigh > g_refLow)
   {
      g_rangeDistance = NormalizePrice(g_refHigh - g_refLow);
      UpdateChartVisuals();
   }
}

//+------------------------------------------------------------------+
//| HELPER: Find position ticket by sequence number                  |
//+------------------------------------------------------------------+
ulong FindPositionBySeqNum(int seqNum)
{
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      if(g_posInfo.SelectByIndex(p))
      {
         if(g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
         {
            if(ParseCommentSeqNum(g_posInfo.Comment()) == seqNum)
               return g_posInfo.Ticket();
         }
      }
   }
   return 0;
}

//+------------------------------------------------------------------+
//| HELPER: Get Configured Lot for Sequence Number                   |
//+------------------------------------------------------------------+
double GetConfiguredLot(int seqNum)
{
   double lot = InpLot1;
   switch(seqNum)
   {
      case 1:  lot = InpLot1;  break;
      case 2:  lot = InpLot2;  break;
      case 3:  lot = InpLot3;  break;
      case 4:  lot = InpLot4;  break;
      case 5:  lot = InpLot5;  break;
      case 6:  lot = InpLot6;  break;
      case 7:  lot = InpLot7;  break;
      case 8:  lot = InpLot8;  break;
      case 9:  lot = InpLot9;  break;
      case 10: lot = InpLot10; break;
      default: lot = InpLot10; break;
   }
   return NormalizeVolume(lot);
}

//+------------------------------------------------------------------+
//| HELPER: Normalize Lot Size according to Broker Limits             |
//+------------------------------------------------------------------+
double NormalizeVolume(double lot)
{
   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double stepLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   if(stepLot > 0)
      lot = MathFloor(lot / stepLot + 0.000001) * stepLot;

   if(lot < minLot) lot = minLot;
   if(lot > maxLot) lot = maxLot;

   return NormalizeDouble(lot, 2);
}

//+------------------------------------------------------------------+
//| HELPER: Normalize Price                                          |
//+------------------------------------------------------------------+
double NormalizePrice(double price)
{
   return NormalizeDouble(price, _Digits);
}

//+------------------------------------------------------------------+
//| HELPER: Spread Filter Check                                      |
//+------------------------------------------------------------------+
bool CheckSpreadFilter()
{
   if(!InpEnableSpreadFilter) return true;

   long currentSpread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(currentSpread > InpMaxSpreadPoints)
   {
      if(TimeCurrent() - g_lastSpreadLogTime >= 30)
      {
         Print("[SPREAD FILTER] Current spread (", currentSpread, " points) exceeds MaxSpread (", InpMaxSpreadPoints, " points). Execution paused.");
         g_lastSpreadLogTime = TimeCurrent();
      }
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| HELPER: Safety Limits Check                                      |
//+------------------------------------------------------------------+
bool CheckSafetyLimits()
{
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);

   // Max Floating Loss
   if(InpMaxFloatingLoss > 0.0)
   {
      double floatingPL = equity - balance;
      if(floatingPL < -MathAbs(InpMaxFloatingLoss))
      {
         Print("[SAFETY] Max Floating Loss reached! Floating P/L = ", floatingPL, " Limit = ", -InpMaxFloatingLoss);
         g_state = STATE_ERROR;
         return false;
      }
   }

   // Max Drawdown %
   if(InpMaxDrawdownPercent > 0.0 && balance > 0)
   {
      double drawdownPct = ((balance - equity) / balance) * 100.0;
      if(drawdownPct >= InpMaxDrawdownPercent)
      {
         Print("[SAFETY] Max Drawdown % reached! Drawdown = ", DoubleToString(drawdownPct, 2), "% Limit = ", InpMaxDrawdownPercent, "%");
         g_state = STATE_ERROR;
         return false;
      }
   }

   // Max Total Lots
   if(InpMaxTotalLots > 0.0)
   {
      double totalLots = 0.0;
      for(int p = PositionsTotal() - 1; p >= 0; p--)
      {
         if(g_posInfo.SelectByIndex(p) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
            totalLots += g_posInfo.Volume();
      }
      if(totalLots >= InpMaxTotalLots)
      {
         Print("[SAFETY] Max Total Open Lots reached! Total Lots = ", totalLots, " Limit = ", InpMaxTotalLots);
         return false;
      }
   }

   return true;
}

//+------------------------------------------------------------------+
//| HELPER: Comment Encoding / Parsing                               |
//+------------------------------------------------------------------+
string BuildOrderComment(int seqNum, ENUM_POSITION_TYPE dir)
{
   string dirStr = (dir == POSITION_TYPE_BUY) ? "BUY" : "SELL";
   return StringFormat("RHB|%s|%d|%s", g_cycleID, seqNum, dirStr);
}

int ParseCommentSeqNum(string comment)
{
   // Format: RHB|<CycleID>|<SeqNum>|<Dir>
   string parts[];
   int count = StringSplit(comment, '|', parts);
   if(count >= 3 && parts[0] == "RHB")
   {
      return (int)StringToInteger(parts[2]);
   }
   return 0;
}

string ParseCommentCycleID(string comment)
{
   string parts[];
   int count = StringSplit(comment, '|', parts);
   if(count >= 2 && parts[0] == "RHB")
   {
      return parts[1];
   }
   return "";
}

//+------------------------------------------------------------------+
//| HELPER: Reset Internal Sequence Stack                            |
//+------------------------------------------------------------------+
void ResetStack()
{
   for(int i = 0; i < g_stackSize; i++)
   {
      g_stack[i].sequenceNum    = i + 1;
      g_stack[i].direction      = POSITION_TYPE_BUY;
      g_stack[i].lot            = GetConfiguredLot(i + 1);
      g_stack[i].entryPrice     = 0.0;
      g_stack[i].tpPrice        = 0.0;
      g_stack[i].positionTicket = 0;
      g_stack[i].pendingTicket  = 0;
      g_stack[i].status         = STATUS_NONE;
      g_stack[i].refCandleTime  = 0;
   }
}

//+------------------------------------------------------------------+
//| HELPER: Update Chart Visual Lines                                |
//+------------------------------------------------------------------+
void UpdateChartVisuals()
{
   if(g_refHigh <= 0 || g_refLow <= 0) return;

   string lineHighName = PREFIX_HLINE_HIGH + (string)InpMagicNumber;
   string lineLowName  = PREFIX_HLINE_LOW + (string)InpMagicNumber;

   if(ObjectFind(0, lineHighName) < 0)
      ObjectCreate(0, lineHighName, OBJ_HLINE, 0, 0, g_refHigh);
   else
      ObjectMove(0, lineHighName, 0, 0, g_refHigh);

   ObjectSetInteger(0, lineHighName, OBJPROP_COLOR, clrDodgerBlue);
   ObjectSetInteger(0, lineHighName, OBJPROP_WIDTH, 2);
   ObjectSetString(0, lineHighName, OBJPROP_TEXT, "RHB Ref High (" + DoubleToString(g_refHigh, _Digits) + ")");

   if(ObjectFind(0, lineLowName) < 0)
      ObjectCreate(0, lineLowName, OBJ_HLINE, 0, 0, g_refLow);
   else
      ObjectMove(0, lineLowName, 0, 0, g_refLow);

   ObjectSetInteger(0, lineLowName, OBJPROP_COLOR, clrOrangeRed);
   ObjectSetInteger(0, lineLowName, OBJPROP_WIDTH, 2);
   ObjectSetString(0, lineLowName, OBJPROP_TEXT, "RHB Ref Low (" + DoubleToString(g_refLow, _Digits) + ")");

   ChartRedraw(0);
}

//+------------------------------------------------------------------+
//| HELPER: Update On-Screen Display (OSD) Dashboard                 |
//+------------------------------------------------------------------+
void UpdateChartDashboard()
{
   int openPositions = 0;
   double totalLots  = 0.0;
   double floatingPL = 0.0;
   int currentSeqNum = 0;

   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      if(g_posInfo.SelectByIndex(p) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
      {
         openPositions++;
         totalLots  += g_posInfo.Volume();
         floatingPL += g_posInfo.Profit() + g_posInfo.Swap();
         int seq = ParseCommentSeqNum(g_posInfo.Comment());
         if(seq > currentSeqNum) currentSeqNum = seq;
      }
   }

   string modeStr = "WAITING";
   switch(g_state)
   {
      case STATE_WAITING_FOR_REFERENCE: modeStr = "WAITING FOR REFERENCE"; break;
      case STATE_REFERENCE_LOCKED:      modeStr = "REFERENCE LOCKED"; break;
      case STATE_INITIAL_ORDERS_PLACED: modeStr = "INITIAL ORDERS PLACED"; break;
      case STATE_ENTRY_SEQUENCE:        modeStr = "ENTRY SEQUENCE ACTIVE"; break;
      case STATE_MAX_ENTRY_REACHED:     modeStr = "MAX ENTRIES REACHED"; break;
      case STATE_UNWIND_MODE:           modeStr = "UNWIND MODE ACTIVE"; break;
      case STATE_CYCLE_COMPLETE:        modeStr = "CYCLE COMPLETE"; break;
      case STATE_ERROR:                 modeStr = "HALTED (SAFETY ERROR)"; break;
   }

   string text = "";
   text += "========================================\n";
   text += "   MT5 ALTERNATING HEDGE RANGE BOT\n";
   text += "========================================\n";
   text += StringFormat(" Reference Timeframe : %s\n", EnumToString(InpRefTimeframe));
   text += StringFormat(" Reference Time      : %02d:%02d\n", InpRefHour, InpRefMinute);
   text += StringFormat(" Reference High      : %s\n", (g_refHigh > 0) ? DoubleToString(g_refHigh, _Digits) : "N/A");
   text += StringFormat(" Reference Low       : %s\n", (g_refLow > 0) ? DoubleToString(g_refLow, _Digits) : "N/A");
   text += StringFormat(" Range Distance      : %s points\n", (g_rangeDistance > 0) ? DoubleToString(g_rangeDistance / _Point, 0) : "N/A");
   text += StringFormat(" Reward Ratio (RR)   : 1:%.1f\n", InpRewardRatio);
   text += StringFormat(" Stop Loss (SL)      : NONE (0.0)\n");
   text += "----------------------------------------\n";
   text += StringFormat(" Current Cycle ID    : %s\n", (g_cycleID != "") ? g_cycleID : "None");
   text += StringFormat(" EA Mode             : %s\n", modeStr);
   text += StringFormat(" Active Entry        : #%d / %d\n", currentSeqNum, InpMaxEntries);
   text += StringFormat(" Open Positions      : %d\n", openPositions);
   text += StringFormat(" Total Volume (Lots) : %.2f\n", totalLots);
   text += StringFormat(" Floating P/L        : %.2f %s\n", floatingPL, AccountInfoString(ACCOUNT_CURRENCY));
   text += "========================================";

   Comment(text);
}

//+------------------------------------------------------------------+
//| HELPER: Close All Open Cycle Positions & Pending Orders          |
//+------------------------------------------------------------------+
void CloseAllCyclePositions(string reason)
{
   Print("[BASKET CLOSE] Reason: ", reason, " | Closing all open positions & pending orders for cycle ", g_cycleID);

   // 1. Delete all remaining pending orders for this MagicNumber + Symbol
   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      if(g_orderInfo.SelectByIndex(o))
      {
         if(g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
         {
            Print("[BASKET CLOSE] Deleting pending order ticket=", g_orderInfo.Ticket());
            g_trade.OrderDelete(g_orderInfo.Ticket());
         }
      }
   }

   // 2. Close all remaining open positions for this MagicNumber + Symbol
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      if(g_posInfo.SelectByIndex(p))
      {
         if(g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
         {
            ulong ticket = g_posInfo.Ticket();
            Print("[BASKET CLOSE] Closing open position ticket=", ticket);
            g_trade.PositionClose(ticket);
         }
      }
   }

   // 3. Mark internal stack items as closed
   for(int i = 0; i < g_stackSize; i++)
   {
      if(g_stack[i].status == STATUS_OPEN || g_stack[i].status == STATUS_PENDING)
         g_stack[i].status = STATUS_CLOSED_TP;
      g_stack[i].positionTicket = 0;
      g_stack[i].pendingTicket  = 0;
   }

   g_state = STATE_CYCLE_COMPLETE;
   Print("[BASKET CLOSE] All positions and orders closed. Cycle ", g_cycleID, " complete.");
}
//+------------------------------------------------------------------+
