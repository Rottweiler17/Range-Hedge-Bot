//+------------------------------------------------------------------+
//|                                                RangeHedgeBot.mq5 |
//|                                  Copyright 2026, Range Hedge Bot |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Copyright 2026, Range Hedge Bot"
#property link      "https://www.mql5.com"
#property version   "2.00"
#property description "MT5 Range Hedge Bot - Production Hardened Accumulating Range Hedge EA"

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\OrderInfo.mqh>

//+------------------------------------------------------------------+
//| ENUMERATIONS                                                     |
//+------------------------------------------------------------------+

enum ENUM_REF_MODE
{
   REF_MODE_SESSION_TIMES = 0, // Scheduled Daily Sessions (e.g. 08:00, 13:30, 00:00, 18:00)
   REF_MODE_CONTINUOUS    = 1  // Continuous (Use Next Closed Candle after Cycle Complete)
};

enum ENUM_SAFETY_ACTION
{
   SAFETY_CLOSE_ALL_AND_HALT = 0, // Close all positions & halt EA
   SAFETY_HALT_ONLY          = 1  // Halt EA without closing open positions
};

enum ENUM_FIRST_TRIGGER
{
   FIRST_TRIGGER_UNDECIDED  = 0, // No initial order triggered yet
   FIRST_TRIGGER_BUY        = 1, // Buy Stop #1 triggered first
   FIRST_TRIGGER_SELL       = 2, // Sell Stop #1 triggered first
   FIRST_TRIGGER_DUAL_ERROR = 3  // Both initial orders triggered (Abnormal)
};

enum ENUM_EA_STATE
{
   STATE_WAITING_FOR_REFERENCE = 0, // Waiting for reference candle to close
   STATE_REFERENCE_LOCKED      = 1, // Reference High/Low locked
   STATE_INITIAL_ORDERS_PLACED = 2, // Initial Buy & Sell stop orders placed
   STATE_ENTRY_SEQUENCE        = 3, // Entry sequence active (entries 1..N)
   STATE_MAX_ENTRY_REACHED     = 4, // Max entries triggered
   STATE_UNWIND_MODE           = 5, // Unwind mode active
   STATE_CYCLE_COMPLETE        = 6, // Current cycle complete
   STATE_ERROR                 = 7  // Critical error / halt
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
input ENUM_TIMEFRAMES InpRefTimeframe     = PERIOD_M5;              // Reference Timeframe
input ENUM_REF_MODE   InpRefMode          = REF_MODE_SESSION_TIMES; // Reference Candle Mode
input color           InpRefCandleColor   = clrGold;                // Reference Candle Highlight Color
input bool            InpKeepVisualHistory= true;                   // Keep Reference Candle & Level Markings on Chart

input group "--- Reference Session 1 ---"
input bool            InpEnableSession1= true;        // Enable Session 1
input int             InpRefHour1      = 8;           // Session 1 Hour (0-23)
input int             InpRefMinute1    = 0;           // Session 1 Minute (0-59)

input group "--- Reference Session 2 ---"
input bool            InpEnableSession2= true;        // Enable Session 2
input int             InpRefHour2      = 13;          // Session 2 Hour (0-23)
input int             InpRefMinute2    = 30;          // Session 2 Minute (0-59)

input group "--- Reference Session 3 ---"
input bool            InpEnableSession3= false;       // Enable Session 3
input int             InpRefHour3      = 0;           // Session 3 Hour (0-23)
input int             InpRefMinute3    = 0;           // Session 3 Minute (0-59)

input group "--- Reference Session 4 ---"
input bool            InpEnableSession4= false;       // Enable Session 4
input int             InpRefHour4      = 18;          // Session 4 Hour (0-23)
input int             InpRefMinute4    = 0;           // Session 4 Minute (0-59)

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
input bool                  InpCloseAllOnAnyTP     = true;              // Close ALL Positions whenever ANY trade hits TP
input bool                  InpCloseAllOnMaxEntryTP= true;              // Close All Positions when TP is hit after MaxEntries
input bool                  InpWaitForPreviousCycle= true;              // Wait for Previous Cycle to Finish Before Starting New Cycle
input ulong                 InpMagicNumber         = 123456;            // EA Magic Number

input group "=== Execution & Spread Filters ==="
input bool            InpEnableSpreadFilter = false;       // Enable Spread Filter
input int             InpMaxSpreadPoints    = 30;          // Max Spread (Points)
input ulong           InpMaxDeviationPoints = 10;          // Max Slippage/Deviation (Points)

input group "=== Risk & Safety Controls ==="
input bool            InpEnableMaxFloatingLoss  = false;                  // Enable Max Floating Loss Filter
input double          InpMaxFloatingLoss        = 0.0;                    // Max Floating Loss ($ / Account Currency)
input bool            InpEnableMaxDrawdown      = false;                  // Enable Max Drawdown Filter
input double          InpMaxDrawdownPercent     = 0.0;                    // Max Drawdown %
input bool            InpEnableMaxTotalLots     = false;                  // Enable Max Total Exposure Filter
input double          InpMaxTotalLots           = 0.0;                    // Max Total Exposure Lots (Open + Pending)
input ENUM_SAFETY_ACTION InpSafetyAction        = SAFETY_CLOSE_ALL_AND_HALT; // Action when safety limit breached
input bool            InpAllowManualIntervention= false;                  // Allow Manual Intervention

//+------------------------------------------------------------------+
//| GLOBAL VARIABLES                                                 |
//+------------------------------------------------------------------+
CTrade            g_trade;
CPositionInfo     g_posInfo;
COrderInfo        g_orderInfo;

ENUM_EA_STATE     g_state               = STATE_WAITING_FOR_REFERENCE;
ENUM_FIRST_TRIGGER g_firstTrigger       = FIRST_TRIGGER_UNDECIDED;
datetime          g_refCandleTime       = 0;
double            g_refHigh             = 0.0;
double            g_refLow              = 0.0;
double            g_rangeDistance       = 0.0;
string            g_cycleID             = "";

ulong             g_initialBuyTicket    = 0;
ulong             g_initialSellTicket   = 0;

SequenceEntry     g_stack[];
int               g_stackSize           = 0;
datetime          g_lastClosedRefTime   = 0;
datetime          g_lastSpreadLogTime   = 0;
double            g_maxFloatingDD       = 0.0;
datetime          g_cycleStartTime      = 0;

const string      PREFIX_HLINE_HIGH     = "RHB_RefHigh_";
const string      PREFIX_HLINE_LOW      = "RHB_RefLow_";
const string      PREFIX_BOX_REF        = "RHB_RefBox_";
const string      PREFIX_LABEL_REF      = "RHB_RefLabel_";
const string      GV_PREFIX             = "RHB_";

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
void PersistState();
void ClearPersistentState();
double CalculateTotalExposure();

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   // 1. Account Mode Validation (Must be HEDGING)
   ENUM_ACCOUNT_MARGIN_MODE marginMode = (ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE);
   if(marginMode != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   {
      Alert("[RHB ERROR] MT5 Range Hedge Bot REQUIRES a Hedging account! Netting/Exchange accounts are not supported.");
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

   // 5. Attempt Restart State Recovery (From Persistent Storage & Broker)
   Print("[RHB] Initializing Range Hedge Bot on ", _Symbol, ". Magic=", InpMagicNumber, ". Checking state...");
   bool recovered = RecoverState();

   if(recovered)
   {
      Print("[RHB RECOVERY] Successfully recovered active cycle: ", g_cycleID, 
            " State: ", EnumToString(g_state), 
            " FirstTrigger: ", EnumToString(g_firstTrigger));
   }
   else
   {
      g_state = STATE_WAITING_FOR_REFERENCE;
      g_firstTrigger = FIRST_TRIGGER_UNDECIDED;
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
   if(reason == REASON_REMOVE && !InpKeepVisualHistory)
   {
      ObjectsDeleteAll(0, PREFIX_HLINE_HIGH);
      ObjectsDeleteAll(0, PREFIX_HLINE_LOW);
      ObjectsDeleteAll(0, PREFIX_BOX_REF);
      ObjectsDeleteAll(0, PREFIX_LABEL_REF);
      if(g_state == STATE_CYCLE_COMPLETE)
         ClearPersistentState();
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
         PersistState();
         Print("[RHB] Entry #", InpMaxEntries, " reached. Switching to UNWIND MODE.");
         ProcessUnwindMode();
         break;

      case STATE_UNWIND_MODE:
         ProcessUnwindMode();
         break;

      case STATE_CYCLE_COMPLETE:
         ProcessCycleComplete();
         break;

      case STATE_ERROR:
         // EA halted due to safety breach or abnormal state
         break;
   }

   // 3. Keep visual dashboard & persistent telemetry refreshed
   UpdateChartDashboard();
}

//+------------------------------------------------------------------+
//| Trade Transaction Event Handling                                 |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction& trans,
                        const MqlTradeRequest& request,
                        const MqlTradeResult& result)
{
   // Filter by symbol
   if(trans.symbol != _Symbol && trans.symbol != "") return;

   // 1. Inspect Deal Additions for Genuine TP Execution & Manual Closure
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD)
   {
      if(HistoryDealSelect(trans.deal))
      {
         ulong dealMagic = HistoryDealGetInteger(trans.deal, DEAL_MAGIC);
         if(dealMagic == InpMagicNumber)
         {
            ENUM_DEAL_ENTRY dealEntry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
            ENUM_DEAL_REASON dealReason = (ENUM_DEAL_REASON)HistoryDealGetInteger(trans.deal, DEAL_REASON);

            if(dealEntry == DEAL_ENTRY_OUT || dealEntry == DEAL_ENTRY_OUT_BY || dealEntry == DEAL_ENTRY_INOUT)
            {
               double dealPrice = HistoryDealGetDouble(trans.deal, DEAL_PRICE);
               Print("[TRANSACTION DEAL] Deal #", trans.deal, " Position #", trans.position, " Price=", dealPrice, " Entry=", EnumToString(dealEntry), " Reason=", EnumToString(dealReason));

               // Check if deal price matches TP of any sequence position
               bool isTPClose = (dealReason == DEAL_REASON_TP);
               if(!isTPClose)
               {
                  for(int i = 0; i < g_stackSize; i++)
                  {
                     if(g_stack[i].tpPrice > 0 && MathAbs(dealPrice - g_stack[i].tpPrice) <= (50 * _Point))
                     {
                        isTPClose = true;
                        break;
                     }
                  }
               }

               // Genuine Take Profit Execution
               if(isTPClose)
               {
                  Print("[TRANSACTION TP] Genuine Take Profit deal detected on position #", trans.position, "! Triggering Basket Close...");
                  CloseAllCyclePositions("Genuine Deal TP Execution (Ticket #" + (string)trans.deal + ")");
                  return;
               }

               // Manual Position Closure Detection (Only in Live/Demo mode when deal is NOT at TP)
               if(!MQLInfoInteger(MQL_TESTER) && (dealReason == DEAL_REASON_CLIENT || dealReason == DEAL_REASON_MOBILE || dealReason == DEAL_REASON_WEB))
               {
                  if(!InpAllowManualIntervention)
                  {
                     Print("[MANUAL INTERVENTION DETECTED] EA Position #", trans.position, " was manually closed outside EA. Halting EA safely.");
                     g_state = STATE_ERROR;
                     PersistState();
                     return;
                  }
                  else
                  {
                     Print("[MANUAL INTERVENTION LOG] Position #", trans.position, " manually closed. AllowManualIntervention is TRUE. Syncing stack.");
                  }
               }

               // Stop Out Detection
               if(dealReason == DEAL_REASON_SO)
               {
                  Print("[STOP OUT DETECTED] Position #", trans.position, " was closed by Broker Stop Out! Halting EA.");
                  CloseAllCyclePositions("Broker Stop Out Event");
                  g_state = STATE_ERROR;
                  PersistState();
                  return;
               }
            }
         }
      }
   }

   // 2. Sync internal stack state on order additions, deletions, or history additions
   if(trans.type == TRADE_TRANSACTION_ORDER_ADD || 
      trans.type == TRADE_TRANSACTION_ORDER_DELETE ||
      trans.type == TRADE_TRANSACTION_HISTORY_ADD)
   {
      SyncStackWithBroker();
   }
}

//+------------------------------------------------------------------+
//| STATE 1: WAITING FOR REFERENCE CANDLE                            |
//+------------------------------------------------------------------+
void ProcessWaitingForReference()
{
   datetime times[];
   ArraySetAsSeries(times, true);
   if(CopyTime(_Symbol, InpRefTimeframe, 0, 10, times) <= 0) return;

   MqlRates rates[];
   ArraySetAsSeries(rates, true);
   if(CopyRates(_Symbol, InpRefTimeframe, 1, 5, rates) <= 0) return;

   int openCount = 0;
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      if(g_posInfo.SelectByIndex(p) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
         openCount++;
   }

   for(int i = 0; i < ArraySize(rates); i++)
   {
      bool isRefTime = false;

      if(InpRefMode == REF_MODE_SESSION_TIMES)
      {
         MqlDateTime dt;
         TimeToStruct(rates[i].time, dt);
         if(InpEnableSession1 && dt.hour == InpRefHour1 && dt.min == InpRefMinute1) isRefTime = true;
         if(InpEnableSession2 && dt.hour == InpRefHour2 && dt.min == InpRefMinute2) isRefTime = true;
         if(InpEnableSession3 && dt.hour == InpRefHour3 && dt.min == InpRefMinute3) isRefTime = true;
         if(InpEnableSession4 && dt.hour == InpRefHour4 && dt.min == InpRefMinute4) isRefTime = true;
      }
      else if(InpRefMode == REF_MODE_CONTINUOUS)
      {
         // In continuous mode, any closed candle newer than g_lastClosedRefTime is a valid reference candle
         isRefTime = true;
      }

      if(isRefTime)
      {
         // If set to wait for previous cycle, do not start a new cycle while positions are open
         if(InpWaitForPreviousCycle && openCount > 0)
         {
            Print("[RHB POLICY] Reference time reached, but an active position is currently running. Waiting for cycle to finish.");
            return;
         }

         if(rates[i].time <= g_lastClosedRefTime)
            continue;

         // Clear untriggered initial pending orders from previous session
         if(openCount == 0 && g_state != STATE_WAITING_FOR_REFERENCE)
         {
            Print("[NEW REFERENCE SESSION] Clearing untriggered initial pending orders from previous session...");
            for(int o = OrdersTotal() - 1; o >= 0; o--)
            {
               if(g_orderInfo.SelectByIndex(o) && g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
                  g_trade.OrderDelete(g_orderInfo.Ticket());
            }
            ResetStack();
         }

         g_refCandleTime     = rates[i].time;
         g_lastClosedRefTime = rates[i].time;
         g_refHigh           = NormalizePrice(rates[i].high);
         g_refLow            = NormalizePrice(rates[i].low);
         g_rangeDistance     = NormalizePrice(g_refHigh - g_refLow);

         if(g_rangeDistance <= 0)
         {
            Print("[RHB WARNING] Invalid reference candle range (High == Low). Waiting for next candle.");
            return;
         }

         g_cycleID = TimeToString(g_refCandleTime, TIME_DATE|TIME_MINUTES);
         StringReplace(g_cycleID, ".", "");
         StringReplace(g_cycleID, ":", "");
         StringReplace(g_cycleID, " ", "_");

         g_cycleStartTime = TimeCurrent();
         g_firstTrigger   = FIRST_TRIGGER_UNDECIDED;
         g_maxFloatingDD  = 0.0;

         Print("[REFERENCE] Candle Closed at ", TimeToString(g_refCandleTime), 
               " | High=", DoubleToString(g_refHigh, _Digits), 
               " | Low=", DoubleToString(g_refLow, _Digits), 
               " | Range=", DoubleToString(g_rangeDistance, _Digits),
               " | Mode=", (InpRefMode == REF_MODE_CONTINUOUS ? "CONTINUOUS" : "SESSION_TIMES"));

         g_state = STATE_REFERENCE_LOCKED;
         PersistState();
         UpdateChartVisuals();
         return;
      }
   }
}

//+------------------------------------------------------------------+
//| STATE 2: REFERENCE LOCKED -> PLACE INITIAL ORDERS                |
//+------------------------------------------------------------------+
void ProcessReferenceLocked()
{
   if(!CheckSpreadFilter()) return;

   // Only initialize sequence plan if not already setup
   if(g_stack[0].status == STATUS_NONE)
   {
      ResetStack();
      SetupSequencePlan();
      g_initialBuyTicket  = 0;
      g_initialSellTicket = 0;
   }

   Print("[INITIAL] Placing Initial Orders #1 (Buy Stop @ High & Sell Stop @ Low)...");

   // 1. Place / verify Initial Buy Stop #1 @ RefHigh
   bool buyPlaced = (g_initialBuyTicket > 0 || (g_stack[0].status == STATUS_OPEN && g_stack[0].direction == POSITION_TYPE_BUY));
   if(!buyPlaced)
   {
      buyPlaced = PlacePendingOrder(1, POSITION_TYPE_BUY);
      if(buyPlaced && g_stack[0].pendingTicket > 0)
         g_initialBuyTicket = g_stack[0].pendingTicket;
      else if(buyPlaced && g_stack[0].positionTicket > 0)
         g_initialBuyTicket = g_stack[0].positionTicket;
   }

   // 2. Place / verify Initial Sell Stop #1 @ RefLow
   bool sellPlaced = (g_initialSellTicket > 0 || (g_stack[0].status == STATUS_OPEN && g_stack[0].direction == POSITION_TYPE_SELL));
   if(!sellPlaced)
   {
      double lot = GetConfiguredLot(1);
      double price = g_refLow;
      double tp = NormalizePrice(price - (g_rangeDistance * InpRewardRatio));
      string comment = BuildOrderComment(1, POSITION_TYPE_SELL);

      double currentBid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      long stopsLevel   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
      double minDistance = stopsLevel * _Point;

      if(currentBid <= price)
      {
         Print("[MARKET EXECUTION] Price (", currentBid, ") has broken below Ref Low (", price, "). Opening SELL Market #1");
         if(g_trade.Sell(lot, _Symbol, currentBid, 0.0, tp, comment))
         {
            g_initialSellTicket = g_trade.ResultOrder();
            sellPlaced = true;
         }
      }
      else
      {
         double validPrice = price;
         if(validPrice >= currentBid - minDistance)
            validPrice = NormalizePrice(currentBid - minDistance - (2 * _Point));

         if(g_trade.OrderOpen(_Symbol, ORDER_TYPE_SELL_STOP, lot, 0.0, validPrice, 0.0, tp, ORDER_TIME_GTC, 0, comment))
         {
            g_initialSellTicket = g_trade.ResultOrder();
            sellPlaced = true;
            Print("[ORDER SUCCESS] Initial Sell Stop #1 placed successfully. Ticket=", g_initialSellTicket);
         }
         else
         {
            Print("[ORDER ERROR] Broker rejected Sell Stop #1. Code=", g_trade.ResultRetcode(), " Desc=", g_trade.ResultRetcodeDescription());
         }
      }
   }

   if(buyPlaced && sellPlaced)
   {
      g_state = STATE_INITIAL_ORDERS_PLACED;
      PersistState();
      Print("[INITIAL] Both Buy Stop #1 and Sell Stop #1 placed successfully.");
   }
   else
   {
      Print("[RHB WARNING] Retrying initial order placement on next tick...");
   }
}

//+------------------------------------------------------------------+
//| STATE 3: INITIAL ORDERS PLACED -> WAIT FOR FIRST TRIGGER         |
//+------------------------------------------------------------------+
void ProcessInitialOrdersPlaced()
{
   SyncStackWithBroker();

   ulong buyPosTicket  = 0;
   ulong sellPosTicket = 0;

   // Check if Buy #1 position exists
   if(g_stack[0].direction == POSITION_TYPE_BUY && g_stack[0].positionTicket > 0)
      buyPosTicket = g_stack[0].positionTicket;
   
   // Scan broker positions matching sequence #1
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      if(g_posInfo.SelectByIndex(p) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
      {
         int seq = ParseCommentSeqNum(g_posInfo.Comment());
         if(seq == 1)
         {
            if(g_posInfo.PositionType() == POSITION_TYPE_BUY) buyPosTicket = g_posInfo.Ticket();
            if(g_posInfo.PositionType() == POSITION_TYPE_SELL) sellPosTicket = g_posInfo.Ticket();
         }
      }
   }

   // DUAL-TRIGGER ABNORMALITY PROTECTION
   if(buyPosTicket > 0 && sellPosTicket > 0)
   {
      Print("[CRITICAL DUAL TRIGGER] Both initial Buy Stop #1 and Sell Stop #1 executed! Halting EA for safety.");
      g_firstTrigger = FIRST_TRIGGER_DUAL_ERROR;
      g_state        = STATE_ERROR;
      PersistState();
      return;
   }

   ulong triggeredPosTicket = 0;
   ENUM_POSITION_TYPE triggeredDir = POSITION_TYPE_BUY;

   if(buyPosTicket > 0)
   {
      triggeredPosTicket = buyPosTicket;
      triggeredDir       = POSITION_TYPE_BUY;
   }
   else if(sellPosTicket > 0)
   {
      triggeredPosTicket = sellPosTicket;
      triggeredDir       = POSITION_TYPE_SELL;
   }

   if(triggeredPosTicket > 0)
   {
      g_firstTrigger = (triggeredDir == POSITION_TYPE_BUY) ? FIRST_TRIGGER_BUY : FIRST_TRIGGER_SELL;
      Print("[FIRST TRIGGER] Initial Entry #1 Triggered! Direction=", EnumToString(triggeredDir), " Ticket=", triggeredPosTicket);

      // Rule 6: Delete ONLY the unused initial opposite pending order!
      ENUM_POSITION_TYPE oppositeDir = (triggeredDir == POSITION_TYPE_BUY) ? POSITION_TYPE_SELL : POSITION_TYPE_BUY;
      
      for(int o = OrdersTotal() - 1; o >= 0; o--)
      {
         if(g_orderInfo.SelectByIndex(o) && g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
         {
            int seq = ParseCommentSeqNum(g_orderInfo.Comment());
            if(seq == 1)
            {
               Print("[INITIAL-CLEANUP] Deleting initial unused pending order #1 ticket=", g_orderInfo.Ticket());
               g_trade.OrderDelete(g_orderInfo.Ticket());
            }
         }
      }

      g_stack[0].status         = STATUS_OPEN;
      g_stack[0].positionTicket = triggeredPosTicket;
      g_stack[0].direction      = triggeredDir;

      // CRITICAL: Recalculate tpPrice based on ACTUAL triggered direction
      // SetupSequencePlan always pre-fills g_stack[0] as BUY. If SELL triggered,
      // tpPrice would be wrong (BUY TP above entry instead of SELL TP below entry)
      if(PositionSelectByTicket(triggeredPosTicket))
      {
         double actualEntry = g_posInfo.PriceOpen();
         g_stack[0].entryPrice = actualEntry;
         if(triggeredDir == POSITION_TYPE_BUY)
            g_stack[0].tpPrice = NormalizePrice(actualEntry + (g_rangeDistance * InpRewardRatio));
         else
            g_stack[0].tpPrice = NormalizePrice(actualEntry - (g_rangeDistance * InpRewardRatio));
         Print("[FIRST TRIGGER] Updated Entry #1 tpPrice=", DoubleToString(g_stack[0].tpPrice, _Digits), " based on actual entry=", DoubleToString(actualEntry, _Digits), " dir=", EnumToString(triggeredDir));
      }

      // Immediately place NEXT pending order #2 on opposite side
      if(InpMaxEntries >= 2)
      {
         Print("[NEXT] Placing Pending Order #2...");
         PlacePendingOrder(2, oppositeDir);
      }

      g_state = STATE_ENTRY_SEQUENCE;
      PersistState();
   }
}

//+------------------------------------------------------------------+
//| STATE 4: ENTRY SEQUENCE (Entries 2..MaxEntries)                  |
//+------------------------------------------------------------------+
void ProcessEntrySequence()
{
   SyncStackWithBroker();

   // CRITICAL GUARD: If SyncStackWithBroker triggered a basket close (TP detected),
   // state has changed to WAITING_FOR_REFERENCE. Do NOT continue executing.
   if(g_state != STATE_ENTRY_SEQUENCE)
      return;

   // Check if ANY open position reaches Take Profit price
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
               Print("[TP BASKET CLOSE] BUY Entry #", g_stack[i].sequenceNum, " reached TP level (", DoubleToString(currentBid, _Digits), " >= ", DoubleToString(g_stack[i].tpPrice, _Digits), "). Closing ALL positions!");
               CloseAllCyclePositions("TP Reached on BUY #" + (string)g_stack[i].sequenceNum);
               return;
            }
            else if(g_stack[i].direction == POSITION_TYPE_SELL && currentAsk <= g_stack[i].tpPrice)
            {
               Print("[TP BASKET CLOSE] SELL Entry #", g_stack[i].sequenceNum, " reached TP level (", DoubleToString(currentAsk, _Digits), " <= ", DoubleToString(g_stack[i].tpPrice, _Digits), "). Closing ALL positions!");
               CloseAllCyclePositions("TP Reached on SELL #" + (string)g_stack[i].sequenceNum);
               return;
            }
         }
      }

      // Direct check on open broker positions in case comment was modified
      for(int p = PositionsTotal() - 1; p >= 0; p--)
      {
         if(g_posInfo.SelectByIndex(p) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
         {
            double tp = g_posInfo.TakeProfit();
            if(tp > 0)
            {
               if(g_posInfo.PositionType() == POSITION_TYPE_BUY && currentBid >= tp)
               {
                  Print("[TP BASKET CLOSE] BUY Position Ticket #", g_posInfo.Ticket(), " reached TP level (", currentBid, " >= ", tp, "). Closing ALL positions!");
                  CloseAllCyclePositions("TP Reached on BUY Position Ticket #" + (string)g_posInfo.Ticket());
                  return;
               }
               else if(g_posInfo.PositionType() == POSITION_TYPE_SELL && currentAsk <= tp)
               {
                  Print("[TP BASKET CLOSE] SELL Position Ticket #", g_posInfo.Ticket(), " reached TP level (", currentAsk, " <= ", tp, "). Closing ALL positions!");
                  CloseAllCyclePositions("TP Reached on SELL Position Ticket #" + (string)g_posInfo.Ticket());
                  return;
               }
            }
         }
      }
   }

   int highestOpenSeq    = 0;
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

   // CRITICAL GUARD: If no open positions exist (stack was reset mid-function or
   // all positions closed), do NOT attempt to place new orders (would cause
   // array out-of-bounds on g_stack[highestOpenSeq - 1] when highestOpenSeq == 0)
   if(highestOpenSeq <= 0)
      return;

   if(highestOpenSeq >= InpMaxEntries)
   {
      Print("[MAX ENTRIES] Entry #", highestOpenSeq, " triggered. Switching to UNWIND MODE.");
      g_state = STATE_MAX_ENTRY_REACHED;
      PersistState();
      return;
   }

   int nextSeqToPlace = highestOpenSeq + 1;
   if(nextSeqToPlace <= InpMaxEntries && waitingPendingSeq != nextSeqToPlace)
   {
      bool alreadyPending = false;
      for(int o = OrdersTotal() - 1; o >= 0; o--)
      {
         if(g_orderInfo.SelectByIndex(o) && g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
         {
            if(ParseCommentSeqNum(g_orderInfo.Comment()) == nextSeqToPlace)
            {
               alreadyPending = true;
               break;
            }
         }
      }

      if(!alreadyPending)
      {
         if(!CheckSpreadFilter()) return;

         ENUM_POSITION_TYPE lastOpenDir    = g_stack[highestOpenSeq - 1].direction;
         ENUM_POSITION_TYPE nextPendingDir = (lastOpenDir == POSITION_TYPE_BUY) ? POSITION_TYPE_SELL : POSITION_TYPE_BUY;

         Print("[NEXT] Entry #", highestOpenSeq, " triggered. Placing Next Pending Order #", nextSeqToPlace, " (NO deletion of existing positions)...");
         PlacePendingOrder(nextSeqToPlace, nextPendingDir);
         PersistState();
      }
   }
}

//+------------------------------------------------------------------+
//| STATE 5: UNWIND MODE                                             |
//+------------------------------------------------------------------+
void ProcessUnwindMode()
{
   SyncStackWithBroker();

   double currentBid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double currentAsk = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   // Global TP overrides Unwind
   if(InpCloseAllOnAnyTP || InpCloseAllOnMaxEntryTP)
   {
      for(int i = 0; i < g_stackSize; i++)
      {
         if(g_stack[i].status == STATUS_OPEN && g_stack[i].positionTicket > 0 && g_stack[i].tpPrice > 0)
         {
            if(g_stack[i].direction == POSITION_TYPE_BUY && currentBid >= g_stack[i].tpPrice)
            {
               Print("[MAX ENTRY TP] BUY Entry #", g_stack[i].sequenceNum, " reached TP level during Unwind. Closing ALL positions!");
               CloseAllCyclePositions("Unwind TP Reached (BUY #" + (string)g_stack[i].sequenceNum + ")");
               return;
            }
            else if(g_stack[i].direction == POSITION_TYPE_SELL && currentAsk <= g_stack[i].tpPrice)
            {
               Print("[MAX ENTRY TP] SELL Entry #", g_stack[i].sequenceNum, " reached TP level during Unwind. Closing ALL positions!");
               CloseAllCyclePositions("Unwind TP Reached (SELL #" + (string)g_stack[i].sequenceNum + ")");
               return;
            }
         }
      }
   }

   // Find the highest sequence entry currently OPEN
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

   if(highestOpenIdx == -1)
   {
      Print("[UNWIND COMPLETE] All sequence positions closed. Cycle complete.");
      g_state = STATE_CYCLE_COMPLETE;
      PersistState();
      return;
   }

   SequenceEntry highestEntry = g_stack[highestOpenIdx];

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
            Print("[UNWIND SUCCESS] Position SELL #", highestEntry.sequenceNum, " closed.");
            PersistState();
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
            Print("[UNWIND SUCCESS] Position BUY #", highestEntry.sequenceNum, " closed.");
            PersistState();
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

   Print("[CYCLE COMPLETE TELEMETRY]");
   Print(" Cycle ID            : ", g_cycleID);
   Print(" Cycle Duration      : ", (TimeCurrent() - g_cycleStartTime), " seconds");
   Print(" Max Floating DD     : ", DoubleToString(g_maxFloatingDD, 2));

   ClearPersistentState();
   g_state   = STATE_WAITING_FOR_REFERENCE;
   g_cycleID = "";
   ResetStack();
}

//+------------------------------------------------------------------+
//| HELPER: Setup Sequence Plan                                      |
//+------------------------------------------------------------------+
void SetupSequencePlan()
{
   ENUM_POSITION_TYPE currentDir = POSITION_TYPE_BUY;

   for(int i = 0; i < g_stackSize; i++)
   {
      g_stack[i].sequenceNum    = i + 1;
      g_stack[i].direction      = currentDir;
      g_stack[i].lot            = GetConfiguredLot(i + 1);
      g_stack[i].entryPrice     = (currentDir == POSITION_TYPE_BUY) ? g_refHigh : g_refLow;
      
      if(currentDir == POSITION_TYPE_BUY)
         g_stack[i].tpPrice     = NormalizePrice(g_stack[i].entryPrice + (g_rangeDistance * InpRewardRatio));
      else
         g_stack[i].tpPrice     = NormalizePrice(g_stack[i].entryPrice - (g_rangeDistance * InpRewardRatio));

      g_stack[i].positionTicket = 0;
      g_stack[i].pendingTicket  = 0;
      g_stack[i].status         = STATUS_NONE;
      g_stack[i].refCandleTime  = g_refCandleTime;

      currentDir = (currentDir == POSITION_TYPE_BUY) ? POSITION_TYPE_SELL : POSITION_TYPE_BUY;
   }
}

//+------------------------------------------------------------------+
//| HELPER: Place Pending Order (Exact Strategy Price Validation)    |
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

   double currentAsk = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double currentBid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   long stopsLevel   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double minDistance = stopsLevel * _Point;

   string comment    = BuildOrderComment(seqNum, dir);

   // Instant Market Execution (STRICTLY FOR INITIAL ENTRY #1 ONLY if price closed past reference boundary)
   if(seqNum == 1 && dir == POSITION_TYPE_BUY && currentAsk >= price)
   {
      Print("[MARKET EXECUTION] Price (", currentAsk, ") has already broken above Ref High (", price, "). Opening BUY Market #", seqNum);
      if(g_trade.Buy(lot, _Symbol, currentAsk, sl, tp, comment))
      {
         ulong posTicket = g_trade.ResultOrder();
         g_stack[idx].positionTicket = posTicket;
         g_stack[idx].status         = STATUS_OPEN;
         g_stack[idx].direction      = dir;
         g_stack[idx].lot            = lot;
         g_stack[idx].entryPrice     = currentAsk;
         g_stack[idx].tpPrice        = NormalizePrice(currentAsk + (g_rangeDistance * InpRewardRatio));
         PersistState();
         return true;
      }
      return false;
   }

   if(seqNum == 1 && dir == POSITION_TYPE_SELL && currentBid <= price)
   {
      Print("[MARKET EXECUTION] Price (", currentBid, ") has already broken below Ref Low (", price, "). Opening SELL Market #", seqNum);
      if(g_trade.Sell(lot, _Symbol, currentBid, sl, tp, comment))
      {
         ulong posTicket = g_trade.ResultOrder();
         g_stack[idx].positionTicket = posTicket;
         g_stack[idx].status         = STATUS_OPEN;
         g_stack[idx].direction      = dir;
         g_stack[idx].lot            = lot;
         g_stack[idx].entryPrice     = currentBid;
         g_stack[idx].tpPrice        = NormalizePrice(currentBid - (g_rangeDistance * InpRewardRatio));
         PersistState();
         return true;
      }
      return false;
   }

   // Adjust valid order price if within broker stops level distance
   ENUM_ORDER_TYPE orderType = (dir == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY_STOP : ORDER_TYPE_SELL_STOP;
   double validPrice = price;

   if(dir == POSITION_TYPE_BUY && validPrice <= currentAsk + minDistance)
      validPrice = NormalizePrice(currentAsk + minDistance + (2 * _Point));
   else if(dir == POSITION_TYPE_SELL && validPrice >= currentBid - minDistance)
      validPrice = NormalizePrice(currentBid - minDistance - (2 * _Point));

   Print("[ORDER REQUEST] Placing ", EnumToString(orderType), " #", seqNum, " Lot=", lot, " Price=", validPrice, " TP=", tp, " SL=0 (Comment=", comment, ")");

   if(g_trade.OrderOpen(_Symbol, orderType, lot, 0.0, validPrice, sl, tp, ORDER_TIME_GTC, 0, comment))
   {
      ulong orderTicket = g_trade.ResultOrder();
      g_stack[idx].pendingTicket = orderTicket;
      g_stack[idx].status        = STATUS_PENDING;
      g_stack[idx].direction     = dir;
      g_stack[idx].lot           = lot;
      g_stack[idx].entryPrice    = price;
      g_stack[idx].tpPrice       = tp;

      Print("[ORDER SUCCESS] Pending order #", seqNum, " placed successfully. Ticket=", orderTicket);
      PersistState();
      return true;
   }
   else
   {
      Print("[ORDER ERROR] Broker rejected order #", seqNum, ". Code=", g_trade.ResultRetcode(), " Desc=", g_trade.ResultRetcodeDescription());
      return false;
   }
}

//+------------------------------------------------------------------+
//| HELPER: Sync Internal Stack with MT5 Broker                      |
//+------------------------------------------------------------------+
void SyncStackWithBroker()
{
   // Do not sync stack if EA is waiting for a new reference candle or halted in error
   if(g_state == STATE_WAITING_FOR_REFERENCE || g_state == STATE_ERROR)
      return;
   for(int i = 0; i < g_stackSize; i++)
   {
      if(g_stack[i].status == STATUS_PENDING && g_stack[i].pendingTicket > 0)
      {
         if(!OrderSelect(g_stack[i].pendingTicket))
         {
            ulong posTicket = FindPositionBySeqNum(g_stack[i].sequenceNum);
            if(posTicket > 0)
            {
               g_stack[i].status = STATUS_OPEN;
               g_stack[i].positionTicket = posTicket;
               g_stack[i].pendingTicket = 0;

               // Calculate actual TP attached to open position based on actual entry price
               if(PositionSelectByTicket(posTicket))
               {
                  double actualEntry = g_posInfo.PriceOpen();
                  g_stack[i].entryPrice = actualEntry;
                  if(g_stack[i].direction == POSITION_TYPE_BUY)
                     g_stack[i].tpPrice = NormalizePrice(actualEntry + (g_rangeDistance * InpRewardRatio));
                  else
                     g_stack[i].tpPrice = NormalizePrice(actualEntry - (g_rangeDistance * InpRewardRatio));
               }

               Print("[SYNC] Pending Order #", g_stack[i].sequenceNum, " converted to Open Position Ticket=", posTicket, " Entry=", g_stack[i].entryPrice);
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
            g_stack[i].status = STATUS_CLOSED_TP;
            Print("[SYNC] Position #", g_stack[i].sequenceNum, " ticket=", g_stack[i].positionTicket, " closed.");
            g_stack[i].positionTicket = 0;

            if(InpCloseAllOnAnyTP || (InpCloseAllOnMaxEntryTP && (g_state == STATE_MAX_ENTRY_REACHED || g_state == STATE_UNWIND_MODE || g_stack[i].sequenceNum >= InpMaxEntries)))
            {
               Print("[SYNC TP BASKET CLOSE] Entry #", g_stack[i].sequenceNum, " closed by TP. Closing ALL remaining running positions!");
               CloseAllCyclePositions("TP hit on Entry #" + (string)g_stack[i].sequenceNum);
               return;
            }
         }
      }
   }

   // Scan open positions
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      if(g_posInfo.SelectByIndex(p) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
      {
         int seqNum = ParseCommentSeqNum(g_posInfo.Comment());
         
         // Fallback matching by lot size if comment was modified by broker/tester
         if(seqNum <= 0)
         {
            double posVol = g_posInfo.Volume();
            for(int s = 1; s <= g_stackSize; s++)
            {
               if(MathAbs(posVol - GetConfiguredLot(s)) < 0.0001)
               {
                  seqNum = s;
                  break;
               }
            }
         }

         if(seqNum >= 1 && seqNum <= g_stackSize)
         {
            int idx = seqNum - 1;
            g_stack[idx].positionTicket = g_posInfo.Ticket();
            g_stack[idx].status         = STATUS_OPEN;
            g_stack[idx].direction      = g_posInfo.PositionType();
            g_stack[idx].lot            = g_posInfo.Volume();
            g_stack[idx].entryPrice     = g_posInfo.PriceOpen();

            if(g_stack[idx].tpPrice <= 0 && g_posInfo.TakeProfit() > 0)
               g_stack[idx].tpPrice = g_posInfo.TakeProfit();
            else if(g_stack[idx].tpPrice <= 0 && g_rangeDistance > 0)
            {
               if(g_stack[idx].direction == POSITION_TYPE_BUY)
                  g_stack[idx].tpPrice = NormalizePrice(g_stack[idx].entryPrice + (g_rangeDistance * InpRewardRatio));
               else
                  g_stack[idx].tpPrice = NormalizePrice(g_stack[idx].entryPrice - (g_rangeDistance * InpRewardRatio));
            }
         }
      }
   }

   // Scan pending orders
   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      if(g_orderInfo.SelectByIndex(o) && g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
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

//+------------------------------------------------------------------+
//| HELPER: State Recovery After Restart                             |
//+------------------------------------------------------------------+
bool RecoverState()
{
   // Read persistent global terminal variables
   string keyRefTime = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_RefTime";
   string keyRefHigh = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_RefHigh";
   string keyRefLow  = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_RefLow";
   string keyState   = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_State";
   string keyTrigger = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_FirstTrigger";

   bool gvFound = GlobalVariableCheck(keyRefTime);

   if(gvFound)
   {
      g_refCandleTime = (datetime)GlobalVariableGet(keyRefTime);
      g_refHigh       = GlobalVariableGet(keyRefHigh);
      g_refLow        = GlobalVariableGet(keyRefLow);
      g_rangeDistance = NormalizePrice(g_refHigh - g_refLow);
      g_state         = (ENUM_EA_STATE)(int)GlobalVariableGet(keyState);
      g_firstTrigger  = (ENUM_FIRST_TRIGGER)(int)GlobalVariableGet(keyTrigger);

      g_cycleID = TimeToString(g_refCandleTime, TIME_DATE|TIME_MINUTES);
      StringReplace(g_cycleID, ".", "");
      StringReplace(g_cycleID, ":", "");
      StringReplace(g_cycleID, " ", "_");
   }

   SyncStackWithBroker();

   int openCount = 0;
   int pendingCount = 0;
   int highestSeq = 0;

   for(int i = 0; i < g_stackSize; i++)
   {
      if(g_stack[i].status == STATUS_OPEN) openCount++;
      if(g_stack[i].status == STATUS_PENDING) pendingCount++;
      if((g_stack[i].status == STATUS_OPEN || g_stack[i].status == STATUS_PENDING) && g_stack[i].sequenceNum > highestSeq)
         highestSeq = g_stack[i].sequenceNum;
   }

   if(openCount == 0 && pendingCount == 0 && !gvFound)
      return false;

   if(!gvFound)
   {
      ReconstructRefHighLow();
      g_cycleID = "RECOVERED";
   }

   if(highestSeq >= InpMaxEntries && pendingCount == 0)
      g_state = STATE_UNWIND_MODE;
   else if(openCount > 0)
      g_state = STATE_ENTRY_SEQUENCE;
   else if(pendingCount > 0)
      g_state = STATE_INITIAL_ORDERS_PLACED;

   return true;
}

//+------------------------------------------------------------------+
//| HELPER: Terminal Persistent Storage                              |
//+------------------------------------------------------------------+
void PersistState()
{
   if(g_refCandleTime <= 0) return;

   string keyRefTime = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_RefTime";
   string keyRefHigh = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_RefHigh";
   string keyRefLow  = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_RefLow";
   string keyState   = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_State";
   string keyTrigger = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_FirstTrigger";

   GlobalVariableSet(keyRefTime, (double)g_refCandleTime);
   GlobalVariableSet(keyRefHigh, g_refHigh);
   GlobalVariableSet(keyRefLow, g_refLow);
   GlobalVariableSet(keyState, (double)g_state);
   GlobalVariableSet(keyTrigger, (double)g_firstTrigger);
}

void ClearPersistentState()
{
   string keyRefTime = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_RefTime";
   string keyRefHigh = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_RefHigh";
   string keyRefLow  = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_RefLow";
   string keyState   = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_State";
   string keyTrigger = GV_PREFIX + (string)InpMagicNumber + "_" + _Symbol + "_FirstTrigger";

   GlobalVariableDel(keyRefTime);
   GlobalVariableDel(keyRefHigh);
   GlobalVariableDel(keyRefLow);
   GlobalVariableDel(keyState);
   GlobalVariableDel(keyTrigger);
}

//+------------------------------------------------------------------+
//| HELPER: Reconstruct Reference High & Low                         |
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
      if(g_posInfo.SelectByIndex(p) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
      {
         if(ParseCommentSeqNum(g_posInfo.Comment()) == seqNum)
            return g_posInfo.Ticket();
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
//| HELPER: Volume Step Precision Normalization                      |
//+------------------------------------------------------------------+
double NormalizeVolume(double lot)
{
   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double stepLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   if(stepLot > 0)
   {
      int digits = (int)MathRound(-MathLog10(stepLot));
      if(digits < 0) digits = 0;
      lot = MathFloor(lot / stepLot + 0.000001) * stepLot;
      lot = NormalizeDouble(lot, digits);
   }

   if(lot < minLot) lot = minLot;
   if(lot > maxLot) lot = maxLot;

   return lot;
}

//+------------------------------------------------------------------+
//| HELPER: Calculate Total Exposure (Open Lots + Pending Lots)       |
//+------------------------------------------------------------------+
double CalculateTotalExposure()
{
   double total = 0.0;
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      if(g_posInfo.SelectByIndex(p) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
         total += g_posInfo.Volume();
   }
   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      if(g_orderInfo.SelectByIndex(o) && g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
         total += g_orderInfo.VolumeInitial();
   }
   return total;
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

   if(balance > 0)
   {
      double floatingPL = equity - balance;
      if(floatingPL < g_maxFloatingDD) g_maxFloatingDD = floatingPL;
   }

   // 1. Max Floating Loss
   if(InpEnableMaxFloatingLoss && InpMaxFloatingLoss > 0.0)
   {
      double floatingPL = equity - balance;
      if(floatingPL < -MathAbs(InpMaxFloatingLoss))
      {
         Print("[SAFETY BREACH] Max Floating Loss reached! Floating P/L = ", floatingPL, " Limit = -", InpMaxFloatingLoss);
         if(InpSafetyAction == SAFETY_CLOSE_ALL_AND_HALT)
            CloseAllCyclePositions("Safety Breach: Max Floating Loss");
         g_state = STATE_ERROR;
         PersistState();
         return false;
      }
   }

   // 2. Max Drawdown %
   if(InpEnableMaxDrawdown && InpMaxDrawdownPercent > 0.0 && balance > 0)
   {
      double drawdownPct = ((balance - equity) / balance) * 100.0;
      if(drawdownPct >= InpMaxDrawdownPercent)
      {
         Print("[SAFETY BREACH] Max Drawdown % reached! Drawdown = ", DoubleToString(drawdownPct, 2), "% Limit = ", InpMaxDrawdownPercent, "%");
         if(InpSafetyAction == SAFETY_CLOSE_ALL_AND_HALT)
            CloseAllCyclePositions("Safety Breach: Max Drawdown %");
         g_state = STATE_ERROR;
         PersistState();
         return false;
      }
   }

   // 3. Max Total Exposure (Open + Pending Lots)
   if(InpEnableMaxTotalLots && InpMaxTotalLots > 0.0)
   {
      double totalExposure = CalculateTotalExposure();
      if(totalExposure >= InpMaxTotalLots)
      {
         Print("[SAFETY BREACH] Max Total Exposure reached! Exposure = ", totalExposure, " Limit = ", InpMaxTotalLots);
         if(InpSafetyAction == SAFETY_CLOSE_ALL_AND_HALT)
            CloseAllCyclePositions("Safety Breach: Max Total Exposure");
         g_state = STATE_ERROR;
         PersistState();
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
   return StringFormat("RHB|%s|SEQ|%02d|%s", g_cycleID, seqNum, dirStr);
}

int ParseCommentSeqNum(string comment)
{
   int pos = StringFind(comment, "SEQ|");
   if(pos >= 0)
   {
      string seqStr = StringSubstr(comment, pos + 4, 2);
      return (int)StringToInteger(seqStr);
   }

   string parts[];
   int count = StringSplit(comment, '|', parts);
   if(count >= 4 && parts[0] == "RHB")
   {
      return (int)StringToInteger(parts[3]);
   }
   else if(count >= 3 && parts[0] == "RHB")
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
//| HELPER: Update Chart Visual Lines, Box & Candle Label            |
//+------------------------------------------------------------------+
void UpdateChartVisuals()
{
   if(g_refHigh <= 0 || g_refLow <= 0 || g_refCandleTime <= 0) return;

   string cycleTag     = (g_cycleID != "") ? g_cycleID : (string)g_refCandleTime;
   string lineHighName = PREFIX_HLINE_HIGH + (string)InpMagicNumber + "_" + cycleTag;
   string lineLowName  = PREFIX_HLINE_LOW + (string)InpMagicNumber + "_" + cycleTag;
   string boxName      = PREFIX_BOX_REF + (string)InpMagicNumber + "_" + cycleTag;
   string labelName    = PREFIX_LABEL_REF + (string)InpMagicNumber + "_" + cycleTag;

   datetime t1 = g_refCandleTime;
   datetime t2 = g_refCandleTime + PeriodSeconds(InpRefTimeframe);
   datetime rightTime = TimeCurrent() + PeriodSeconds(InpRefTimeframe) * 5;

   // 1. Draw/Update Reference Candle Highlight Box
   if(ObjectFind(0, boxName) < 0)
      ObjectCreate(0, boxName, OBJ_RECTANGLE, 0, t1, g_refHigh, t2, g_refLow);
   else
   {
      ObjectMove(0, boxName, 0, t1, g_refHigh);
      ObjectMove(0, boxName, 1, t2, g_refLow);
   }

   ObjectSetInteger(0, boxName, OBJPROP_COLOR, InpRefCandleColor);
   ObjectSetInteger(0, boxName, OBJPROP_WIDTH, 2);
   ObjectSetInteger(0, boxName, OBJPROP_STYLE, STYLE_SOLID);
   ObjectSetInteger(0, boxName, OBJPROP_BACK, true); // Render behind price bars
   ObjectSetInteger(0, boxName, OBJPROP_FILL, true); // Filled box
   ObjectSetString(0, boxName, OBJPROP_TEXT, "RHB Ref Candle " + TimeToString(g_refCandleTime, TIME_MINUTES));

   // 2. Draw/Update Ref High Horizontal Line
   if(ObjectFind(0, lineHighName) < 0)
      ObjectCreate(0, lineHighName, OBJ_TREND, 0, t1, g_refHigh, rightTime, g_refHigh);
   else
   {
      ObjectMove(0, lineHighName, 0, t1, g_refHigh);
      ObjectMove(0, lineHighName, 1, rightTime, g_refHigh);
   }

   ObjectSetInteger(0, lineHighName, OBJPROP_COLOR, clrDodgerBlue);
   ObjectSetInteger(0, lineHighName, OBJPROP_WIDTH, 2);
   ObjectSetInteger(0, lineHighName, OBJPROP_STYLE, STYLE_SOLID);
   ObjectSetInteger(0, lineHighName, OBJPROP_RAY_RIGHT, true);
   ObjectSetString(0, lineHighName, OBJPROP_TEXT, "RHB Ref High (" + DoubleToString(g_refHigh, _Digits) + ")");

   // 3. Draw/Update Ref Low Horizontal Line
   if(ObjectFind(0, lineLowName) < 0)
      ObjectCreate(0, lineLowName, OBJ_TREND, 0, t1, g_refLow, rightTime, g_refLow);
   else
   {
      ObjectMove(0, lineLowName, 0, t1, g_refLow);
      ObjectMove(0, lineLowName, 1, rightTime, g_refLow);
   }

   ObjectSetInteger(0, lineLowName, OBJPROP_COLOR, clrOrangeRed);
   ObjectSetInteger(0, lineLowName, OBJPROP_WIDTH, 2);
   ObjectSetInteger(0, lineLowName, OBJPROP_STYLE, STYLE_SOLID);
   ObjectSetInteger(0, lineLowName, OBJPROP_RAY_RIGHT, true);
   ObjectSetString(0, lineLowName, OBJPROP_TEXT, "RHB Ref Low (" + DoubleToString(g_refLow, _Digits) + ")");

   // 4. Draw Text Label pointing to Reference Candle
   if(ObjectFind(0, labelName) < 0)
      ObjectCreate(0, labelName, OBJ_TEXT, 0, t1, g_refHigh + (10 * _Point));
   else
      ObjectMove(0, labelName, 0, t1, g_refHigh + (10 * _Point));

   ObjectSetInteger(0, labelName, OBJPROP_COLOR, InpRefCandleColor);
   ObjectSetInteger(0, labelName, OBJPROP_FONTSIZE, 9);
   ObjectSetString(0, labelName, OBJPROP_FONT, "Arial Bold");
   ObjectSetString(0, labelName, OBJPROP_TEXT, "▲ REF CANDLE (" + TimeToString(g_refCandleTime, TIME_MINUTES) + ") High:" + DoubleToString(g_refHigh, _Digits) + " Low:" + DoubleToString(g_refLow, _Digits));

   ChartRedraw(0);
}

//+------------------------------------------------------------------+
//| HELPER: Update On-Screen Display (OSD) Dashboard                 |
//+------------------------------------------------------------------+
void UpdateChartDashboard()
{
   int openPositions = 0;
   int pendingOrders = 0;
   double openLots   = 0.0;
   double pendingLots= 0.0;
   double floatingPL = 0.0;
   int currentSeqNum = 0;

   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      if(g_posInfo.SelectByIndex(p) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
      {
         openPositions++;
         openLots   += g_posInfo.Volume();
         floatingPL += g_posInfo.Profit() + g_posInfo.Swap();
         int seq = ParseCommentSeqNum(g_posInfo.Comment());
         if(seq > currentSeqNum) currentSeqNum = seq;
      }
   }

   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      if(g_orderInfo.SelectByIndex(o) && g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
      {
         pendingOrders++;
         pendingLots += g_orderInfo.VolumeInitial();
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
      case STATE_ERROR:                 modeStr = "HALTED (SAFETY / ERROR)"; break;
   }

   string sessionsStr = "";
   if(InpEnableSession1) sessionsStr += StringFormat("%02d:%02d ", InpRefHour1, InpRefMinute1);
   if(InpEnableSession2) sessionsStr += StringFormat("%02d:%02d ", InpRefHour2, InpRefMinute2);
   if(InpEnableSession3) sessionsStr += StringFormat("%02d:%02d ", InpRefHour3, InpRefMinute3);
   if(InpEnableSession4) sessionsStr += StringFormat("%02d:%02d ", InpRefHour4, InpRefMinute4);
   if(sessionsStr == "") sessionsStr = "None";

   string text = "";
   text += "========================================\n";
   text += "          RANGE HEDGE BOT v2.0\n";
   text += "========================================\n";
   text += StringFormat(" Reference Mode     : %s\n", (InpRefMode == REF_MODE_CONTINUOUS ? "CONTINUOUS (Next Closed Candle)" : "SCHEDULED SESSIONS"));
   text += StringFormat(" Reference Timeframe : %s\n", EnumToString(InpRefTimeframe));
   if(InpRefMode == REF_MODE_SESSION_TIMES)
      text += StringFormat(" Reference Sessions  : %s\n", sessionsStr);
   text += StringFormat(" Reference High      : %s\n", (g_refHigh > 0) ? DoubleToString(g_refHigh, _Digits) : "N/A");
   text += StringFormat(" Reference Low       : %s\n", (g_refLow > 0) ? DoubleToString(g_refLow, _Digits) : "N/A");
   text += StringFormat(" Range Distance      : %s pts\n", (g_rangeDistance > 0) ? DoubleToString(g_rangeDistance / _Point, 0) : "N/A");
   text += StringFormat(" Reward Ratio (RR)   : 1:%.1f\n", InpRewardRatio);
   text += " Stop Loss (SL)      : NONE (0.0)\n";
   text += "----------------------------------------\n";
   text += StringFormat(" Cycle ID            : %s\n", (g_cycleID != "") ? g_cycleID : "None");
   text += StringFormat(" State               : %s\n", modeStr);
   text += StringFormat(" Active Entry        : #%d / %d\n", currentSeqNum, InpMaxEntries);
   text += StringFormat(" Open Positions      : %d (%.2f lots)\n", openPositions, openLots);
   text += StringFormat(" Pending Orders      : %d (%.2f lots)\n", pendingOrders, pendingLots);
   text += StringFormat(" Total Exposure      : %.2f lots\n", openLots + pendingLots);
   text += StringFormat(" Floating P/L        : %.2f %s\n", floatingPL, AccountInfoString(ACCOUNT_CURRENCY));
   text += StringFormat(" Max Floating DD     : %.2f %s\n", g_maxFloatingDD, AccountInfoString(ACCOUNT_CURRENCY));
   text += "========================================";

   Comment(text);
}

//+------------------------------------------------------------------+
//| HELPER: Close All Open Cycle Positions & Pending Orders          |
//+------------------------------------------------------------------+
void CloseAllCyclePositions(string reason)
{
   Print("[BASKET CLOSE] Reason: ", reason, " | Closing all open positions & pending orders for cycle ", g_cycleID);

   // 1. Delete all pending orders
   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      if(g_orderInfo.SelectByIndex(o) && g_orderInfo.Symbol() == _Symbol && g_orderInfo.Magic() == InpMagicNumber)
      {
         Print("[BASKET CLOSE] Deleting pending order ticket=", g_orderInfo.Ticket());
         g_trade.OrderDelete(g_orderInfo.Ticket());
      }
   }

   // 2. Close all open positions
   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      if(g_posInfo.SelectByIndex(p) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == InpMagicNumber)
      {
         ulong ticket = g_posInfo.Ticket();
         Print("[BASKET CLOSE] Closing open position ticket=", ticket);
         g_trade.PositionClose(ticket);
      }
   }

   // 3. Record last closed reference time to prevent re-triggering same candle
   g_lastClosedRefTime = g_refCandleTime;

   // 4. Reset internal sequence stack and clear persistent state
   ResetStack();
   ClearPersistentState();

   // 5. Freeze or delete chart visual lines & reference box
   string cycleTag     = (g_cycleID != "") ? g_cycleID : (string)g_refCandleTime;
   string lineHighName = PREFIX_HLINE_HIGH + (string)InpMagicNumber + "_" + cycleTag;
   string lineLowName  = PREFIX_HLINE_LOW + (string)InpMagicNumber + "_" + cycleTag;

   if(InpKeepVisualHistory)
   {
      if(ObjectFind(0, lineHighName) >= 0)
      {
         ObjectSetInteger(0, lineHighName, OBJPROP_RAY_RIGHT, false);
         ObjectMove(0, lineHighName, 1, TimeCurrent(), g_refHigh);
      }
      if(ObjectFind(0, lineLowName) >= 0)
      {
         ObjectSetInteger(0, lineLowName, OBJPROP_RAY_RIGHT, false);
         ObjectMove(0, lineLowName, 1, TimeCurrent(), g_refLow);
      }
   }
   else
   {
      ObjectsDeleteAll(0, PREFIX_HLINE_HIGH);
      ObjectsDeleteAll(0, PREFIX_HLINE_LOW);
      ObjectsDeleteAll(0, PREFIX_BOX_REF);
      ObjectsDeleteAll(0, PREFIX_LABEL_REF);
   }

   // 6. Transition state directly to WAITING FOR REFERENCE
   g_state         = STATE_WAITING_FOR_REFERENCE;
   g_cycleID       = "";
   g_refHigh       = 0.0;
   g_refLow        = 0.0;
   g_rangeDistance = 0.0;

   Print("[BASKET CLOSE] All positions and orders closed. EA reset to WAITING FOR REFERENCE.");
}
//+------------------------------------------------------------------+
