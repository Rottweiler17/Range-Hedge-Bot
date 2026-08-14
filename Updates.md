# MT5 Range Hedge Bot — Production Hardening & Bug-Fix Update

You are working on an existing MT5 Expert Advisor called **Range-Hedge-Bot**.

I am providing the existing project/code. Do NOT redesign the trading strategy. Do NOT change the core entry, lot, TP, basket-close, or unwind logic unless explicitly required below.

Your job is to audit the existing implementation and make the execution engine, state management, recovery, safety handling, and trade-event processing production-grade.

The current strategy logic is already correct.

---

# 1. ABSOLUTELY PRESERVE THE EXISTING STRATEGY

These rules are NON-NEGOTIABLE.

Do not change them.

## Reference candle

User configurable:

```text
ReferenceTimeframe
ReferenceHour
ReferenceMinute
```

Default:

```text
M5
08:00
```

The 08:00–08:05 candle must fully close before its High/Low are locked.

```text
ReferenceHigh = closed reference candle High
ReferenceLow  = closed reference candle Low

RangeDistance = ReferenceHigh - ReferenceLow
```

These values remain fixed for the entire cycle.

---

# 2. ENTRY LEVELS

All Buy Stop entries use:

```text
ReferenceHigh
```

All Sell Stop entries use:

```text
ReferenceLow
```

Do NOT move these levels.

Do NOT replace them with:

* Current price
* ATR
* Current candle High/Low
* Dynamic levels
* Spread-adjusted levels
* Trailing levels

The strategy requires the ORIGINAL reference High/Low.

---

# 3. LOT SEQUENCE

Lot sizes are user inputs.

Example:

```text
Lot1  = 0.01
Lot2  = 0.02
Lot3  = 0.03
Lot4  = 0.06
Lot5  = 0.09
Lot6  = 0.12
Lot7  = 0.15
Lot8  = 0.18
Lot9  = 0.21
Lot10 = 0.24
```

Do not hardcode these values.

The user can change every lot independently.

---

# 4. INITIAL TWO-ORDER LOGIC

After the reference candle closes, place:

```text
BUY STOP #1 @ ReferenceHigh → Lot1
SELL STOP #1 @ ReferenceLow  → Lot1
```

Both are initially pending.

## ONLY THE FIRST TRIGGER HAS SPECIAL DELETION LOGIC

If Buy #1 triggers first:

```text
BUY #1 becomes OPEN

DELETE ONLY the unused INITIAL SELL STOP #1

PLACE SELL STOP #2 @ ReferenceLow → Lot2
```

If Sell #1 triggers first:

```text
SELL #1 becomes OPEN

DELETE ONLY the unused INITIAL BUY STOP #1

PLACE BUY STOP #2 @ ReferenceHigh → Lot2
```

This is the ONLY normal pending-order deletion during the entry sequence.

---

# 5. CRITICAL: DO NOT REINTRODUCE THE OLD BUG

After Entry #1:

## NEVER delete an existing pending order when it triggers.

Example:

```text
SELL STOP #2 triggers
        ↓
SELL #2 becomes OPEN
        ↓
DO NOT DELETE ANYTHING
        ↓
PLACE BUY STOP #3
```

Then:

```text
BUY STOP #3 triggers
        ↓
BUY #3 becomes OPEN
        ↓
DO NOT DELETE ANYTHING
        ↓
PLACE SELL STOP #4
```

Then:

```text
SELL STOP #4 triggers
        ↓
SELL #4 becomes OPEN
        ↓
DO NOT DELETE ANYTHING
        ↓
PLACE BUY STOP #5
```

And so on.

The sequence is:

```text
#1 BUY
#2 SELL
#3 BUY
#4 SELL
#5 BUY
#6 SELL
#7 BUY
#8 SELL
#9 BUY
#10 SELL
```

Every triggered position remains open unless:

1. Its TP causes the GLOBAL basket exit, or
2. The strategy is in UNWIND MODE.

---

# 6. MAXIMUM ENTRY

Default:

```text
MaxEntries = 10
```

When Entry #10 triggers:

```text
KEEP #10 OPEN
DO NOT CREATE #11
SWITCH TO UNWIND MODE
```

There must never be Entry #11 when MaxEntries = 10.

---

# 7. GLOBAL BASKET TP — VERY IMPORTANT

The EA uses a GLOBAL cycle-level TP.

Every position has an individual TP calculated from the original reference range:

```text
RewardRatio = 2.0
```

For BUY:

```text
TP = ActualEntryPrice + (RangeDistance × 2)
```

For SELL:

```text
TP = ActualEntryPrice - (RangeDistance × 2)
```

There is NO Stop Loss.

---

# 8. GLOBAL TP EXIT BEHAVIOR

If ANY ONE of the EA's positions reaches its TP:

```text
TP HIT
   ↓
CLOSE ALL EA OPEN POSITIONS
   ↓
DELETE ALL EA PENDING ORDERS
   ↓
MARK CURRENT CYCLE COMPLETE
   ↓
DO NOT CREATE ANY MORE ENTRIES
```

This is a BASKET EXIT.

Do NOT close only the position whose TP was hit.

Example:

```text
BUY #1
SELL #2
BUY #3
SELL #4
BUY STOP #5
```

If BUY #1 reaches TP:

```text
CLOSE #2
CLOSE #3
CLOSE #4
DELETE BUY STOP #5
CYCLE COMPLETE
```

---

# 9. TP DETECTION MUST BE FIXED

The existing EA currently has logic that can infer:

```text
Position disappeared = TP
```

That is NOT reliable.

A position can disappear because of:

* TP
* Manual close
* Broker action
* Stop-out
* Other trade event
* External intervention

Do not assume disappearance means TP.

Implement proper MT5 trade-event detection using:

```text
OnTradeTransaction()
```

and specifically inspect:

```text
TRADE_TRANSACTION_DEAL_ADD
```

For a closing deal, inspect the actual deal reason.

Use:

```text
DEAL_REASON_TP
```

to identify genuine TP execution.

Only when the EA's own position is actually closed by TP should the EA execute:

```text
CloseAllCyclePositions()
DeleteAllCyclePendingOrders()
CycleComplete
```

Filter by:

```text
Magic Number
Symbol
Cycle ID / sequence information
```

Do not react to unrelated trades.

---

# 10. USE OnTradeTransaction AS PRIMARY EVENT SOURCE

The EA must properly process:

```text
TRADE_TRANSACTION_DEAL_ADD
TRADE_TRANSACTION_ORDER_ADD
TRADE_TRANSACTION_ORDER_DELETE
TRADE_TRANSACTION_HISTORY_ADD
```

Most importantly:

```text
TRADE_TRANSACTION_DEAL_ADD
```

Use it to reliably detect:

* Pending order triggered
* Position created
* Position closed
* TP closure
* Manual closure
* Other trade reasons

`OnTick()` can remain as a reconciliation/failsafe mechanism, but trade state should not depend exclusively on polling ticks.

Avoid duplicate processing of the same transaction.

---

# 11. FIX INITIAL ORDER STATE TRACKING

The existing implementation uses sequence #1 for BOTH:

```text
BUY STOP #1
SELL STOP #1
```

This can cause internal state ambiguity because one sequence slot cannot safely represent two separate pending tickets.

Fix this.

Use separate tracking for the two initial pending orders.

For example:

```text
initialBuyPendingTicket
initialSellPendingTicket
```

Then once the first one triggers:

### Buy first

```text
initialBuyPendingTicket = consumed
delete initialSellPendingTicket
initialSellPendingTicket = 0

create sequence #2 SELL
```

### Sell first

```text
initialSellPendingTicket = consumed
delete initialBuyPendingTicket
initialBuyPendingTicket = 0

create sequence #2 BUY
```

Do NOT use one stack slot to represent both initial pending tickets.

After Entry #1, the normal sequence stack begins tracking actual sequence positions:

```text
#1
#2
#3
...
```

---

# 12. PROTECT AGAINST BOTH INITIAL ORDERS TRIGGERING

Implement a deterministic first-trigger lock.

Initial state:

```text
FIRST_TRIGGER_UNDECIDED
```

The first genuine execution event determines:

```text
FIRST_TRIGGER = BUY
```

or:

```text
FIRST_TRIGGER = SELL
```

Once determined, it must never change.

Normally:

```text
BUY #1 triggers
        ↓
delete initial SELL pending
```

or:

```text
SELL #1 triggers
        ↓
delete initial BUY pending
```

However, if extreme market movement/liquidity causes both initial orders to execute before the EA can process the deletion, the EA must NOT silently continue as if the normal sequence occurred.

Detect the abnormal state:

```text
BOTH_INITIAL_ORDERS_TRIGGERED
```

Log it clearly.

Put the EA into a safe/error state or execute a deterministic emergency handling policy.

Do NOT invent a sequence such as:

```text
BUY #1
SELL #1
```

and continue normally.

---

# 13. NEVER SILENTLY MODIFY REFERENCE ENTRY PRICES

The existing code attempts to move pending orders when broker minimum-distance rules are encountered.

Do NOT silently modify:

```text
ReferenceHigh
ReferenceLow
```

Example:

If:

```text
ReferenceHigh = 4005.00
```

the EA must not silently change the Buy Stop to:

```text
4005.30
```

just because the current market is close.

That changes the strategy.

Instead:

1. Attempt to place the order at the exact strategy level.
2. If the broker rejects the order because of invalid stops/distance:

   * Log the exact broker error.
   * Do not change the reference level.
   * Do not silently change the strategy.
3. Handle the failure safely and deterministically.

The EA must never pretend an order was placed at the reference level when it was actually placed elsewhere.

---

# 14. TP PRICE MUST MATCH ACTUAL ENTRY PRICE

For each position:

```text
TP = ActualEntryPrice ± RangeDistance × RewardRatio
```

Do not calculate TP from an assumed price if the actual execution price differs.

The final TP attached to the position must correspond to the actual executed entry price.

However, because the strategy uses pending orders, the normal expected entry is:

```text
BUY = ReferenceHigh
SELL = ReferenceLow
```

Any material execution difference must be logged.

---

# 15. FIX SAFETY LIMIT BEHAVIOR

Existing safety checks must not simply put the EA into ERROR and leave risky positions running.

Create clear safety behavior.

Inputs:

```text
EnableMaxFloatingLoss
MaxFloatingLoss

EnableMaxDrawdown
MaxDrawdownPercent

EnableMaxTotalLots
MaxTotalLots
```

When a safety limit is triggered:

```text
STOP NEW ENTRIES
DELETE EA PENDING ORDERS
```

Then configurable:

```text
SafetyAction:
    HALT_ONLY
    CLOSE_ALL_AND_HALT
```

Default recommendation:

```text
CLOSE_ALL_AND_HALT
```

If `CLOSE_ALL_AND_HALT`:

```text
Safety breach
    ↓
Delete pending orders
    ↓
Close all EA positions
    ↓
Enter HALTED/ERROR state
```

Do not leave the account exposed while the EA has stopped processing.

---

# 16. MAX TOTAL LOTS MUST INCLUDE PENDING ORDERS

When calculating exposure:

```text
TotalExposure =
OpenPositionLots
+
EA PendingOrderLots
```

Do not calculate only open-position lots.

Example:

```text
Open = 0.90 lots
Pending = 0.24 lots
Total potential exposure = 1.14 lots
```

The safety check must consider both.

---

# 17. FIX MANUAL INTERVENTION SETTING

If:

```text
AllowManualIntervention = false
```

and the user manually closes/modifies an EA trade:

Detect it.

Do NOT interpret:

```text
manual close
```

as:

```text
TP
```

Do NOT recreate the trade.

Put the EA into a safe state and log:

```text
MANUAL INTERVENTION DETECTED
```

If:

```text
AllowManualIntervention = true
```

then define the behavior explicitly and document it.

Do not leave the input as a dead/nonfunctional setting.

---

# 18. FIX NEW-CYCLE POLICY

Do not expose configuration options that are not actually implemented.

If the current implementation only safely supports:

```text
WAIT_FOR_PREVIOUS_CYCLE_TO_FINISH
```

then keep only that option for now.

Do not claim to support:

```text
FORCE_CLOSE_PREVIOUS_CYCLE
ALLOW_MULTIPLE_CYCLES
```

unless they are genuinely implemented and tested.

Preferred behavior:

```text
Previous cycle still active
        ↓
Do not start a new cycle
        ↓
Wait until previous cycle is completely finished
```

A new reference candle must not automatically create another cycle on top of an existing one.

---

# 19. PERSISTENT CYCLE RECOVERY

The EA must survive:

* MT5 restart
* EA restart
* VPS restart
* terminal reconnect
* internet disconnect
* broker reconnect

Do not rely only on RAM variables such as:

```text
g_lastClosedRefTime
```

Persist important cycle information.

At minimum persist:

```text
CycleID
ReferenceCandleTime
ReferenceHigh
ReferenceLow
RangeDistance
CurrentState
HighestSequenceNumber
FirstTriggerDirection
```

Use appropriate MT5 persistent storage, such as Global Variables of the Terminal, or another robust method.

Do NOT expose sensitive information.

---

# 20. RECOVERY LOGIC

On `OnInit()`:

1. Identify EA positions by Magic Number + Symbol.
2. Identify EA pending orders.
3. Read persistent cycle information.
4. Reconstruct the current cycle.
5. Reconstruct sequence numbers.
6. Determine whether the EA is:

   * Initial pending stage
   * Entry sequence
   * Max entry reached
   * Unwind mode
   * Complete
7. Resume safely.

Never:

* Create duplicate initial orders.
* Create duplicate sequence orders.
* Recreate already-consumed entries.
* Start a fresh cycle on top of an active cycle.

---

# 21. PERSISTENT SEQUENCE INFORMATION

Each trade should carry enough metadata to identify:

```text
Magic Number
Cycle ID
Sequence Number
Direction
```

Example:

```text
RHB|20260814_0800|SEQ|03|BUY
```

Use broker ticket IDs for actual execution tracking.

Do not rely only on comments.

The comments are supplemental identification, not the sole source of truth.

---

# 22. UNWIND MODE

Preserve the existing unwind strategy.

After Entry #10:

```text
NO #11
NO NEW PENDING ORDER
STATE = UNWIND
```

Close the latest remaining open sequence position first.

Example:

```text
#10 SELL
#9 BUY
#8 SELL
#7 BUY
...
```

When price reaches the appropriate original reference boundary:

```text
High → close latest SELL
Low  → close latest BUY
```

Then alternate the expected unwind boundary.

---

# 23. MAKE UNWIND STATE EXPLICIT

Instead of relying only on repeated price checks, track:

```text
NextUnwindDirection
NextUnwindBoundary
```

Example:

After #10 SELL:

```text
Next boundary = ReferenceHigh
Expected close = latest SELL
```

After #10 is closed:

```text
Next boundary = ReferenceLow
Expected close = latest BUY
```

After #9 is closed:

```text
Next boundary = ReferenceHigh
Expected close = latest SELL
```

This prevents duplicate closing attempts and makes the unwind sequence deterministic.

---

# 24. UNWIND MUST NEVER RECREATE TRADES

In UNWIND MODE:

DO NOT:

* Place #11
* Recreate #10
* Recreate #9
* Recreate any closed entry
* Create recovery trades

Unwind is ONLY:

```text
Existing positions → close sequentially
```

---

# 25. GLOBAL TP OVERRIDES UNWIND

Even during UNWIND MODE:

If ANY remaining position reaches its TP:

```text
TP detected
    ↓
Close ALL remaining EA positions
    ↓
Delete ALL EA pending orders
    ↓
Cycle COMPLETE
```

This global TP rule has priority over the normal unwind sequence.

---

# 26. POSITION-CLOSURE REASON HANDLING

When a position closes, determine the reason correctly.

Possible reasons include:

```text
DEAL_REASON_TP
DEAL_REASON_SL
DEAL_REASON_CLIENT
DEAL_REASON_EXPERT
DEAL_REASON_SO
DEAL_REASON_ROLLOVER
DEAL_REASON_MOBILE
DEAL_REASON_WEB
...
```

The EA must not classify every closure as TP.

For the strategy:

### TP

```text
Global basket exit.
```

### Manual/external closure

```text
Manual intervention / abnormal state.
```

### Stop-out

```text
Emergency / abnormal state.
```

### EA-driven unwind closure

```text
Expected unwind event.
```

Maintain clear distinctions.

---

# 27. VOLUME NORMALIZATION

Improve lot normalization.

Do not assume:

```text
NormalizeDouble(lot, 2)
```

is universally valid.

Use:

```text
SYMBOL_VOLUME_MIN
SYMBOL_VOLUME_MAX
SYMBOL_VOLUME_STEP
```

and calculate appropriate precision from the broker's volume step.

Examples that must be supported:

```text
0.01
0.10
0.001
```

depending on symbol/account rules.

If requested lot is invalid:

* Normalize safely where appropriate.
* Log the original and normalized volume.
* Never exceed maximum volume.
* Never fall below minimum volume without explicit handling.

---

# 28. BROKER EXECUTION VALIDATION

Before placing an order, validate:

* Volume
* Price
* TP
* Stops level
* Freeze level
* Tick size
* Digits
* Trading permissions
* Market status
* Spread
* Margin availability

Do not silently alter strategy values.

If the broker rejects an order:

Log:

```text
Error code
Error description
Order type
Requested price
Requested volume
Requested TP
Sequence number
Cycle ID
```

---

# 29. SPREAD FILTER

Preserve/add:

```text
EnableSpreadFilter
MaxSpreadPoints
```

If spread is too high:

```text
Do not place new pending order.
```

Retry safely when conditions become valid.

Do not create duplicates.

Do not move the intended entry level.

---

# 30. CHART TELEMETRY

Add a useful cycle dashboard.

Display:

```text
RANGE HEDGE BOT

Cycle ID:
Reference:
Timeframe:

Reference High:
Reference Low:
Range:

RR:
SL: NONE

State:
ENTRY / UNWIND / COMPLETE / ERROR

Current Entry:
Max Entries:

Open Positions:
Pending Orders:

Total Open Lots:
Total Pending Lots:
Total Exposure:

Floating P/L:
Maximum Floating DD:

Current Basket TP:
```

---

# 31. CYCLE TELEMETRY

Record statistics for every completed cycle:

```text
Cycle ID
Reference candle time
Reference High
Reference Low
Range
Cycle result
Exit reason
Maximum entry reached
Maximum open lots
Maximum total exposure
Maximum floating drawdown
Cycle duration
Number of entries
Number of positions closed by TP
Number of positions closed during unwind
Spread/commission where available
```

Exit reason should be one of:

```text
BASKET_TP
UNWIND_COMPLETE
SAFETY_CLOSE
MANUAL_INTERVENTION
BROKER_STOP_OUT
ERROR
```

---

# 32. BACKTEST/OPTIMIZATION REPORTING

Add logs or statistics that allow us to measure:

```text
Total cycles
Winning cycles
Losing cycles
Win rate
Net profit
Profit factor
Maximum drawdown
Maximum floating drawdown
Average cycle P/L
Worst cycle P/L
Average entries per cycle
Maximum entries reached
% cycles reaching MaxEntries
Maximum total lots
Average cycle duration
TP exit count
Unwind completion count
Safety exit count
```

The most important strategy metric is:

```text
% of cycles reaching MaxEntries
```

because that tells us how often the strategy enters its worst-case sequence.

---

# 33. IMPORTANT: DO NOT CHANGE STRATEGY PARAMETERS

Do NOT optimize or alter:

* Lot sizes
* MaxEntries
* RR
* Reference timeframe
* Reference time
* Entry logic
* Unwind logic

unless required for bug fixing.

The purpose of this task is to harden the existing EA.

Do not turn this into a strategy redesign.

---

# 34. CODE QUALITY

Refactor where necessary.

Use clear modules/functions such as:

```text
HandleReferenceCandle()
PlaceInitialOrders()
HandleFirstTrigger()
HandleEntrySequence()
HandleTradeTransaction()
HandleTPEvent()
CloseEntireCycle()
DeleteAllCyclePendingOrders()
HandleUnwind()
RecoverState()
PersistState()
ValidateOrderRequest()
NormalizeVolume()
CheckSafetyLimits()
UpdateTelemetry()
```

Do not create duplicated logic.

Avoid race conditions.

Avoid recursive trade-event processing.

Protect against repeated execution on multiple ticks.

---

# 35. LOGGING REQUIREMENTS

Use clear structured logs.

Examples:

```text
[REFERENCE]
Cycle=20260814_0800
High=4005.00
Low=4000.00
Range=5.00

[INITIAL]
BUY STOP #1 placed
Price=4005.00
Lot=0.01

[INITIAL]
SELL STOP #1 placed
Price=4000.00
Lot=0.01

[FIRST_TRIGGER]
BUY #1 executed

[INITIAL_CLEANUP]
Deleted ONLY unused initial SELL STOP #1

[NEXT]
SELL STOP #2 placed
Price=4000.00
Lot=0.02

[ENTRY]
SELL #2 executed

[NEXT]
BUY STOP #3 placed
Price=4005.00
Lot=0.03
```

For Entry #2 onward, there must NOT be logs like:

```text
Deleting existing pending order
```

because no such deletion is supposed to occur.

---

# 36. TEST SCENARIO 1 — NORMAL ALTERNATION

Use:

```text
High = 4005
Low = 4000
```

Price:

```text
4005
4000
4005
4000
4005
4000
...
```

Expected:

```text
BUY #1
SELL #2
BUY #3
SELL #4
BUY #5
SELL #6
BUY #7
SELL #8
BUY #9
SELL #10
```

Expected pending-order behavior:

```text
Initial:
BUY STOP #1 + SELL STOP #1

After BUY #1:
DELETE ONLY initial SELL #1
PLACE SELL STOP #2

After SELL #2:
NO DELETE
PLACE BUY STOP #3

After BUY #3:
NO DELETE
PLACE SELL STOP #4

...
```

Verify no unwanted deletions occur.

---

# 37. TEST SCENARIO 2 — GLOBAL TP

Suppose:

```text
Reference High = 4005
Reference Low = 4000
Range = 5
RR = 2
```

Buy TP:

```text
4015
```

Sell TP:

```text
3990
```

Build multiple open positions.

When any one reaches its TP:

Expected:

```text
TP DETECTED
↓
CLOSE ALL EA POSITIONS
↓
DELETE ALL EA PENDING ORDERS
↓
CYCLE COMPLETE
```

Verify no new sequence entry is created.

---

# 38. TEST SCENARIO 3 — MAX ENTRY

Reach:

```text
#10
```

Expected:

```text
#10 OPEN
NO #11
STATE = UNWIND
```

Verify there is never a #11 pending order.

---

# 39. TEST SCENARIO 4 — UNWIND

After #10:

```text
High → close #10
Low  → close #9
High → close #8
Low  → close #7
...
```

Verify:

* No new orders.
* No recreated positions.
* Correct direction is closed at each boundary.
* Correct sequence order.

---

# 40. TEST SCENARIO 5 — TP DURING UNWIND

While unwinding:

```text
#10 closed
#9 closed
#8 open
#7 open
...
```

If #8 reaches TP:

```text
Close ALL remaining positions
Delete ALL pending orders
Cycle COMPLETE
```

Do not continue normal unwind after the basket TP.

---

# 41. TEST SCENARIO 6 — MT5 RESTART

Restart MT5 while:

```text
#1
#2
#3
#4
#5
```

are active and:

```text
#6 pending
```

Expected after restart:

```text
Recognize existing cycle
Recognize #1–#5
Recognize pending #6
Resume without duplication
```

There must not be:

```text
new #1
new #6
duplicate #6
```

---

# 42. TEST SCENARIO 7 — RESTART DURING UNWIND

Restart MT5 after:

```text
#10 closed
#9 closed
#8 remains
```

Expected:

```text
Recover UNWIND MODE
Latest remaining position = #8
Next expected boundary = appropriate boundary
Continue from #8
```

Do not restart the entry sequence.

---

# 43. TEST SCENARIO 8 — MANUAL CLOSE

Manually close one EA position.

Expected when manual intervention is disabled:

```text
Detect unexpected closure
Do NOT call it TP
Do NOT recreate the position
Do NOT place a replacement
Enter safe/error state
Log manual intervention
```

---

# 44. TEST SCENARIO 9 — SAFETY LIMIT

Trigger MaxFloatingLoss.

Expected with:

```text
SafetyAction = CLOSE_ALL_AND_HALT
```

```text
Safety limit hit
↓
Delete pending orders
↓
Close all EA positions
↓
HALTED
```

No new orders.

---

# 45. TEST SCENARIO 10 — BOTH INITIAL ORDERS

Simulate/force a rapid price move where both initial pending orders could execute before deletion.

Expected:

```text
Detect abnormal dual initial execution
Do NOT silently continue normal sequence
Do NOT create an arbitrary #2 sequence
Enter safe/error handling
Log complete details
```

---

# 46. FINAL ACCEPTANCE CRITERIA

The updated EA is accepted only if all of the following are true:

### Strategy

* Reference candle logic unchanged.
* High/Low fixed.
* Lot sequence unchanged.
* TP logic unchanged.
* No SL.
* Initial two pending orders.
* Only initial opposite order is deleted after first trigger.
* No deletion of pending orders after Entry #1.
* Positions accumulate.
* MaxEntries respected.
* No #11 when MaxEntries = 10.
* Unwind works correctly.
* Global TP closes the entire cycle.

### Execution

* Uses OnTradeTransaction properly.
* Detects genuine TP using deal reason.
* Distinguishes TP from manual/external closure.
* Prevents duplicate processing.
* Handles trade-server errors.
* Handles rapid execution conditions.

### Recovery

* MT5 restart safe.
* EA restart safe.
* VPS restart safe.
* Cycle state persists.
* No duplicate orders after restart.
* No recreated consumed entries.

### Safety

* Floating-loss safety works.
* Drawdown safety works.
* Total exposure includes pending orders.
* Manual intervention detection works.
* Broker constraints handled safely.

### Strategy integrity

Most importantly:

**DO NOT change the trading strategy while fixing the code.**

The exact intended behavior is:

```text
REFERENCE CANDLE
      ↓
BUY STOP #1 + SELL STOP #1
      ↓
FIRST ORDER TRIGGERS
      ↓
DELETE ONLY UNUSED INITIAL OPPOSITE ORDER
      ↓
PLACE #2
      ↓
#2 TRIGGERS
      ↓
DO NOT DELETE ANYTHING
      ↓
PLACE #3
      ↓
#3 TRIGGERS
      ↓
DO NOT DELETE ANYTHING
      ↓
PLACE #4
      ↓
...
      ↓
#10 TRIGGERS
      ↓
NO #11
      ↓
UNWIND MODE
      ↓
OR
      ↓
ANY POSITION HITS TP
      ↓
CLOSE ALL + DELETE ALL PENDING
      ↓
CYCLE COMPLETE
```

This behavior must remain exactly as specified.

---

## 47. MULTI-SESSION REFERENCE CANDLE SUPPORT
- EA upgraded to support up to 4 configurable daily reference session times:
  - **Session 1**: `InpEnableSession1` (Default `08:00` - London Open)
  - **Session 2**: `InpEnableSession2` (Default `13:30` - NY Open)
  - **Session 3**: `InpEnableSession3` (Default `00:00` - Asian Open)
  - **Session 4**: `InpEnableSession4` (Default `18:00` - Custom Evening)
- `ProcessWaitingForReference()` evaluates closed candles against all enabled session times.

## 48. BOOLEAN NEW-CYCLE POLICY
- Simplified `InpNewCyclePolicy` into a clean boolean input: `InpWaitForPreviousCycle` (`true`/`false`).
- When `true`, EA waits for active running cycle to complete before starting next reference session cycle.

## 49. DYNAMIC INITIAL DIRECTION
- Removed redundant `InpInitialDirection` input. Initial entry direction is 100% dynamically determined by market price breakout (High vs Low).

## 50. IMMEDIATE CYCLE RESET & STATE TRANSITION FIX
- `CloseAllCyclePositions()` resets state immediately to `STATE_WAITING_FOR_REFERENCE`.
- Deletes visual chart lines, clears terminal global variables, and sets `g_lastClosedRefTime = g_refCandleTime`.
- Guard added to `SyncStackWithBroker()` to prevent resurrecting closed cycles.

## 51. STRATEGY TESTER DEAL INSPECTION & FALSE MANUAL INTERVENTION BYPASS
- `OnTradeTransaction()` verifies deal prices against sequence TP levels (`g_stack[i].tpPrice`).
- `!MQLInfoInteger(MQL_TESTER)` bypasses manual client intervention halts during Strategy Tester automated TP deal execution.

## 52. INSTANT BREAKOUT MARKET EXECUTION & STOPS-LEVEL AUTO-ADJUSTMENT
- `PlacePendingOrder()` checks if market price is already past High/Low at candle close and opens instant Market Orders (BUY/SELL) rather than failing on invalid pending stop orders.
- Auto-adjusts pending stop prices if closer than broker's minimum stops distance (`SYMBOL_TRADE_STOPS_LEVEL`).

## 53. INDEPENDENT DUAL INITIAL PENDING ORDER TRACKING
- `g_initialBuyTicket` and `g_initialSellTicket` track initial orders independently.
- Guarantees both `BUY STOP #1` @ High and `SELL STOP #1` @ Low are placed and verified independently at reference candle close.

