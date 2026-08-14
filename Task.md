# MT5 Alternating Hedge Range Bot — Complete Development Specification

## 1. OBJECTIVE

Create a production-quality MetaTrader 5 Expert Advisor implementing the following strategy:

1. At a user-configurable time, identify one reference candle on a user-configurable timeframe.
2. Wait until that reference candle completely closes.
3. Record its High and Low.
4. Use those fixed High/Low levels for the entire trading cycle.
5. Place an initial Buy Stop and Sell Stop using the same initial lot size.
6. When the FIRST of those two initial pending orders triggers:

   * The other unused initial pending order is deleted.
   * A NEW pending order is immediately placed on the opposite side using the NEXT configured lot size.
7. From that point onward, **NO pending order is deleted during the entry sequence.**
8. Every time the current pending order triggers, the EA simply places the next opposite pending order using the next lot size.
9. Continue this alternating sequence until the configured maximum number of entries is reached.
10. Default maximum = 10 entries.
11. Once Entry #10 triggers, the EA must NOT create Entry #11.
12. After Entry #10, the EA switches into a special UNWIND MODE.
13. In UNWIND MODE, price movement back and forth between the original reference High and Low closes the most recently opened remaining position one by one.
14. The EA must never recreate a consumed/closed sequence entry.
15. No Stop Loss is ever placed.
16. The reference candle range is used ONLY for calculating Take Profit.

This is an **alternating accumulating hedge strategy**, NOT a normal delete-and-replace grid.

---

# 2. ACCOUNT REQUIREMENT

This EA requires an MT5 HEDGING account.

The EA must detect the account mode.

If the account is a NETTING account:

* Do not trade.
* Display a clear error.
* Log that a hedging account is required.

The EA must support multiple simultaneous positions on the same symbol.

---

# 3. USER INPUTS

Create the following inputs.

## Reference Candle

```text
ReferenceTimeframe
ReferenceHour
ReferenceMinute
```

Defaults:

```text
ReferenceTimeframe = M5
ReferenceHour      = 08
ReferenceMinute    = 00
```

Example:

If:

```text
ReferenceTimeframe = M5
ReferenceHour      = 08
ReferenceMinute    = 00
```

the reference candle is:

```text
08:00 → 08:05
```

The EA must use the CLOSED 08:00–08:05 candle.

Never use an incomplete candle.

---

# 4. REFERENCE CANDLE

When the reference candle closes:

```text
ReferenceHigh = Candle High
ReferenceLow  = Candle Low
```

Calculate:

```text
RangeDistance = ReferenceHigh - ReferenceLow
```

This range is LOCKED for the entire trading cycle.

Example:

```text
Reference High = 4005.00
Reference Low  = 4000.00

RangeDistance = 5.00
```

Even if later candles move to:

```text
High = 4015
Low  = 3990
```

the EA must continue using:

```text
RangeDistance = 5.00
```

for all TP calculations.

Do NOT recalculate the range from later candles.

---

# 5. BUY AND SELL ENTRY LEVELS

The original reference candle High and Low are the only entry levels.

## Buy Stop level

```text
BuyStopPrice = ReferenceHigh
```

## Sell Stop level

```text
SellStopPrice = ReferenceLow
```

The levels never move during the cycle.

Do not use:

* Current candle High/Low
* ATR
* Moving averages
* Dynamic grid levels
* New highs/lows
* Trailing levels

The entry levels remain fixed.

---

# 6. INITIAL LOT

Create:

```text
Lot1
Lot2
Lot3
Lot4
Lot5
Lot6
Lot7
Lot8
Lot9
Lot10
```

All lot sizes must be user-configurable.

Example defaults:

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

Do NOT hardcode these values.

The user must be able to change every lot independently.

The EA must normalize every lot according to:

* Broker minimum volume
* Broker maximum volume
* Broker volume step

---

# 7. INITIAL SETUP

After the reference candle closes, place TWO pending orders.

## Initial Buy Stop

```text
Order Type = BUY STOP
Price      = ReferenceHigh
Lot        = Lot1
SL         = NONE
TP         = calculated using RangeDistance
```

## Initial Sell Stop

```text
Order Type = SELL STOP
Price      = ReferenceLow
Lot        = Lot1
SL         = NONE
TP         = calculated using RangeDistance
```

Therefore the initial setup is:

```text
BUY STOP  #1 @ ReferenceHigh
SELL STOP #1 @ ReferenceLow
```

Both use Lot1.

IMPORTANT:

At this point there are two pending orders.

---

# 8. TP CALCULATION

There is NEVER a Stop Loss.

The reference candle range is used ONLY to calculate TP.

Create:

```text
RewardRatio = 2.0
```

Default:

```text
1:2
```

## Buy TP

For every BUY position:

```text
BuyTP = ActualEntryPrice + (RangeDistance × RewardRatio)
```

## Sell TP

For every SELL position:

```text
SellTP = ActualEntryPrice - (RangeDistance × RewardRatio)
```

Example:

```text
ReferenceHigh = 4005
ReferenceLow  = 4000
RangeDistance = 5
RewardRatio   = 2
```

If Buy #1 executes at:

```text
4005
```

then:

```text
TP = 4005 + (5 × 2)
TP = 4015
```

If Sell #2 executes at:

```text
4000
```

then:

```text
TP = 4000 - (5 × 2)
TP = 3990
```

IMPORTANT:

The opposite reference boundary is NOT the SL.

There is:

```text
SL = 0
```

for every position.

---

# 9. CRITICAL INITIAL TRIGGER LOGIC

This is the most important part of the EA.

Initially:

```text
BUY STOP #1 @ High
SELL STOP #1 @ Low
```

Suppose price reaches the HIGH first.

The Buy Stop triggers:

```text
BUY #1
```

At this exact point:

### ONLY NOW:

Delete the still-pending initial Sell Stop #1.

Then immediately place:

```text
SELL STOP #2 @ ReferenceLow
Lot = Lot2
```

So the state becomes:

```text
BUY #1              = OPEN
SELL STOP #2        = WAITING
```

There is NO other pending order.

---

# 10. AFTER THE FIRST TRIGGER — NO MORE DELETIONS

This rule must be implemented exactly.

Once the first initial opposite order has been deleted and the next pending order has been placed:

**DO NOT DELETE THE PENDING ORDER WHEN THE NEXT ENTRY TRIGGERS.**

Instead, when Sell Stop #2 triggers:

```text
SELL #2 = OPEN
```

simply place:

```text
BUY STOP #3 @ ReferenceHigh
Lot = Lot3
```

Do NOT delete anything.

The state becomes:

```text
BUY #1          OPEN
SELL #2         OPEN
BUY STOP #3     WAITING
```

Then when Buy Stop #3 triggers:

```text
BUY #3 = OPEN
```

simply place:

```text
SELL STOP #4 @ ReferenceLow
Lot = Lot4
```

Again:

**DO NOT DELETE ANY EXISTING PENDING ORDER.**

At this point:

```text
BUY #1          OPEN
SELL #2         OPEN
BUY #3          OPEN
SELL STOP #4    WAITING
```

This continues for every subsequent entry.

---

# 11. EXACT ENTRY SEQUENCE

Assume:

```text
ReferenceHigh = H
ReferenceLow  = L
```

The sequence must work exactly as follows.

### Initial

```text
BUY STOP #1 @ H → Lot1
SELL STOP #1 @ L → Lot1
```

---

### If Buy #1 triggers first

```text
BUY #1 OPEN

DELETE ONLY the initial SELL STOP #1

PLACE SELL STOP #2 @ L → Lot2
```

---

### If Sell #2 triggers

```text
SELL #2 OPEN

PLACE BUY STOP #3 @ H → Lot3
```

NO deletion.

---

### If Buy #3 triggers

```text
BUY #3 OPEN

PLACE SELL STOP #4 @ L → Lot4
```

NO deletion.

---

### If Sell #4 triggers

```text
SELL #4 OPEN

PLACE BUY STOP #5 @ H → Lot5
```

NO deletion.

---

Continue:

```text
BUY #5 triggers
    ↓
PLACE SELL STOP #6 @ L

SELL #6 triggers
    ↓
PLACE BUY STOP #7 @ H

BUY #7 triggers
    ↓
PLACE SELL STOP #8 @ L

SELL #8 triggers
    ↓
PLACE BUY STOP #9 @ H

BUY #9 triggers
    ↓
PLACE SELL STOP #10 @ L

SELL #10 triggers
    ↓
STOP
```

No Entry #11.

---

# 12. VERY IMPORTANT — NO DELETE AFTER ENTRY #1

The developer MUST NOT implement logic such as:

```text
Delete Sell Stop #2 when Sell #2 triggers
```

That is WRONG.

Sell Stop #2 is already triggered and has become Sell position #2.

There is nothing to delete.

The correct behavior is:

```text
SELL #2 triggers
        ↓
SELL #2 remains OPEN
        ↓
PLACE BUY STOP #3
```

Likewise:

```text
BUY #3 triggers
        ↓
BUY #3 remains OPEN
        ↓
PLACE SELL STOP #4
```

This is the core mechanism.

---

# 13. POSITION ACCUMULATION

During the entry phase, positions accumulate.

Example after 4 entries:

```text
BUY #1   OPEN
SELL #2  OPEN
BUY #3   OPEN
SELL #4  OPEN
BUY STOP #5 WAITING
```

The EA must NOT close:

* #1
* #2
* #3
* #4

just because the opposite side triggers.

All positions remain open unless:

1. Their TP is reached, OR
2. The EA enters UNWIND MODE after the maximum entry.

---

# 14. MAXIMUM ENTRIES

Create:

```text
MaxEntries = 10
```

The user must be able to change this.

When Entry #10 triggers:

```text
Entry #10 = OPEN
```

The EA must NOT place:

```text
Entry #11
```

No additional pending order is allowed.

The EA now switches to:

```text
UNWIND MODE
```

---

# 15. UNWIND MODE

After Entry #10 has triggered, the strategy changes.

There is no new pending order.

The EA now closes existing positions one by one as price reverses through the original reference boundaries.

The latest/highest sequence entry is always the first position to be closed.

---

# 16. UNWIND EXAMPLE

Assume:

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

All are still open.

Entry #10 was triggered at the ReferenceLow.

Now price moves upward toward ReferenceHigh.

When the ReferenceHigh is reached:

```text
CLOSE SELL #10
```

Do NOT create BUY #11.

The remaining positions are:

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
```

---

# 17. SECOND UNWIND

Now suppose price moves back down to ReferenceLow.

When ReferenceLow is reached:

```text
CLOSE BUY #9
```

Do NOT create SELL #10.

Now:

```text
BUY #1
SELL #2
BUY #3
SELL #4
BUY #5
SELL #6
BUY #7
SELL #8
```

---

# 18. CONTINUE UNWINDING

If price moves back to ReferenceHigh:

```text
CLOSE SELL #8
```

If price moves back to ReferenceLow:

```text
CLOSE BUY #7
```

Then:

```text
ReferenceHigh → CLOSE SELL #6
ReferenceLow  → CLOSE BUY #5
ReferenceHigh → CLOSE SELL #4
ReferenceLow  → CLOSE BUY #3
ReferenceHigh → CLOSE SELL #2
ReferenceLow  → CLOSE BUY #1
```

The sequence therefore unwinds:

```text
#10
#9
#8
#7
#6
#5
#4
#3
#2
#1
```

---

# 19. NEVER RECREATE CLOSED ENTRIES

This is mandatory.

Example:

```text
#10 triggered
```

Then:

```text
ReferenceHigh reached
→ CLOSE #10
```

If price returns to ReferenceLow:

DO NOT create Sell #10 again.

Instead:

```text
CLOSE #9
```

Likewise:

```text
#9 closed
```

must never be recreated.

The EA must maintain a permanent sequence history for the current cycle.

---

# 20. POSITION STACK

Implement an internal sequence stack.

Each entry must contain at minimum:

```text
SequenceNumber
Direction
Lot
EntryPrice
TP
PositionTicket
ReferenceCandleTime
Status
```

Example:

```text
#1 BUY  0.01
#2 SELL 0.02
#3 BUY  0.03
#4 SELL 0.06
...
#10 SELL 0.24
```

The EA must know which is the latest remaining active sequence entry.

---

# 21. TP CLOSURES

Every position has its own TP.

If a position reaches TP before Entry #10:

* The broker closes that position.
* The EA detects the closure.
* The sequence must NOT reset.
* The EA must NOT recreate that position.
* The EA must NOT treat the TP closure as a new entry trigger.
* The currently waiting pending order remains active.

Example:

```text
BUY #1 → TP hit → BUY #1 closes
```

The EA does NOT create another Buy #1.

If:

```text
SELL STOP #2
```

is still waiting, it remains waiting.

The next market trigger determines the next sequence event.

---

# 22. TP AND UNWIND INTERACTION

If some earlier positions have already closed by TP before Entry #10, the unwind system must work only with positions that are still open.

Example:

```text
#1 CLOSED BY TP
#2 OPEN
#3 OPEN
#4 OPEN
...
#10 OPEN
```

When unwind starts:

```text
Close #10
Close #9
Close #8
...
```

If #1 is already closed, simply skip #1.

Never attempt to close a position that no longer exists.

---

# 23. INITIAL DIRECTION

Create:

```text
InitialDirection
```

Options:

```text
BUY_FIRST
SELL_FIRST
```

Default:

```text
BUY_FIRST
```

If `BUY_FIRST`:

Initial:

```text
BUY STOP #1 @ High
SELL STOP #1 @ Low
```

If Buy triggers first, follow the sequence:

```text
BUY #1
SELL #2
BUY #3
SELL #4
...
```

If `SELL_FIRST` is selected, the mirrored sequence must be used:

```text
SELL #1
BUY #2
SELL #3
BUY #4
...
```

The same rules apply.

---

# 24. IMPORTANT PRICE LEVEL RULE

The entry levels are always:

```text
BUY = ORIGINAL REFERENCE HIGH
SELL = ORIGINAL REFERENCE LOW
```

Never move these levels.

Example:

```text
ReferenceHigh = 4050
ReferenceLow  = 4040
```

Then:

```text
BUY #1  @ 4050
SELL #2 @ 4040
BUY #3  @ 4050
SELL #4 @ 4040
BUY #5  @ 4050
...
```

Every Buy Stop uses the same High.

Every Sell Stop uses the same Low.

---

# 25. NO STOP LOSS

This requirement is absolute.

Every pending order and every market position must have:

```text
SL = 0
```

The EA must never accidentally assign:

```text
Buy SL = ReferenceLow
Sell SL = ReferenceHigh
```

The opposite boundary is NOT a Stop Loss.

It is:

* The next pending-entry level during ENTRY MODE.
* The reversal/closing boundary during UNWIND MODE.

---

# 26. MAGIC NUMBER

Create:

```text
MagicNumber
```

The EA must manage ONLY its own:

* Positions
* Pending orders

identified by:

```text
MagicNumber + Symbol
```

Never modify or close:

* Manual trades
* Other EA trades
* Other symbols
* Other Magic Numbers

---

# 27. UNIQUE CYCLE

Each reference candle creates one trading cycle.

Use the reference candle timestamp as part of the cycle identification.

The EA must never create duplicate cycles from multiple ticks.

For example:

```text
Cycle ID = 20260814_0800
```

All positions/orders from that cycle must be identifiable.

---

# 28. EA RESTART / MT5 RESTART

The EA must recover its state after:

* MT5 restart
* EA restart
* VPS restart
* Terminal reconnect
* Internet interruption
* Broker reconnect

On initialization, the EA must inspect existing:

* Positions
* Pending orders
* Magic Number
* Symbol
* Comments
* Sequence information

and reconstruct the current cycle.

It must NOT start a duplicate sequence.

---

# 29. TRADE TRANSACTION HANDLING

Use `OnTradeTransaction()` where appropriate to reliably detect:

* Pending order execution
* Position creation
* Position closure
* TP closure
* Pending order deletion
* Trade-server rejection

Do not rely exclusively on `OnTick()` for detecting executions.

The EA must be protected against duplicate processing of the same transaction.

---

# 30. DUPLICATE ORDER PROTECTION

The EA must never create:

```text
BUY STOP #5
BUY STOP #5
```

or:

```text
SELL STOP #6
SELL STOP #6
```

Only one next pending order may exist during ENTRY MODE.

After the first trigger:

```text
one open position + one waiting pending order
```

After every subsequent trigger:

```text
additional open position + next waiting pending order
```

There must never be duplicate pending orders for the same sequence number.

---

# 31. PENDING ORDER LOGIC — EXACTLY

During ENTRY MODE:

### Initial

```text
BUY STOP #1
SELL STOP #1
```

### First trigger

If Buy #1 triggers:

```text
DELETE initial SELL STOP #1
PLACE SELL STOP #2
```

OR

If Sell #1 triggers:

```text
DELETE initial BUY STOP #1
PLACE BUY STOP #2
```

### From Entry #2 onward

When Sell #2 triggers:

```text
DO NOT DELETE ANYTHING
PLACE BUY STOP #3
```

When Buy #3 triggers:

```text
DO NOT DELETE ANYTHING
PLACE SELL STOP #4
```

When Sell #4 triggers:

```text
DO NOT DELETE ANYTHING
PLACE BUY STOP #5
```

This exact behavior must continue until MaxEntries.

---

# 32. VISUAL EXAMPLE

Assume:

```text
High = 4005
Low  = 4000
```

Initial:

```text
BUY STOP #1  @ 4005
SELL STOP #1 @ 4000
```

Price → 4005:

```text
BUY #1 OPEN
```

Only initial Sell Stop is deleted.

Then:

```text
SELL STOP #2 @ 4000
```

Price → 4000:

```text
SELL #2 OPEN
```

Do NOT delete anything.

Then:

```text
BUY STOP #3 @ 4005
```

Price → 4005:

```text
BUY #3 OPEN
```

Do NOT delete anything.

Then:

```text
SELL STOP #4 @ 4000
```

Price → 4000:

```text
SELL #4 OPEN
```

Do NOT delete anything.

Then:

```text
BUY STOP #5 @ 4005
```

Continue exactly like this.

---

# 33. FULL 10-ENTRY EXAMPLE

Using:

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

and:

```text
High = 4005
Low  = 4000
```

Sequence:

```text
INITIAL:

BUY STOP #1  @ 4005 → 0.01
SELL STOP #1 @ 4000 → 0.01
```

Price reaches 4005:

```text
BUY #1 @ 4005 → 0.01
```

Delete ONLY initial Sell Stop #1.

Place:

```text
SELL STOP #2 @ 4000 → 0.02
```

Price reaches 4000:

```text
SELL #2 @ 4000 → 0.02
```

Place:

```text
BUY STOP #3 @ 4005 → 0.03
```

Price reaches 4005:

```text
BUY #3 @ 4005 → 0.03
```

Place:

```text
SELL STOP #4 @ 4000 → 0.06
```

Price reaches 4000:

```text
SELL #4 @ 4000 → 0.06
```

Place:

```text
BUY STOP #5 @ 4005 → 0.09
```

Then:

```text
BUY #5
→ PLACE SELL STOP #6

SELL #6
→ PLACE BUY STOP #7

BUY #7
→ PLACE SELL STOP #8

SELL #8
→ PLACE BUY STOP #9

BUY #9
→ PLACE SELL STOP #10

SELL #10
→ STOP CREATING NEW ORDERS
```

At Entry #10:

```text
#1 OPEN
#2 OPEN
#3 OPEN
#4 OPEN
#5 OPEN
#6 OPEN
#7 OPEN
#8 OPEN
#9 OPEN
#10 OPEN
```

No #11.

---

# 34. UNWIND EXAMPLE

After #10:

```text
SELL #10 is the latest position.
```

Price moves upward to ReferenceHigh.

Close:

```text
SELL #10
```

Do not create BUY #11.

Then price moves downward to ReferenceLow.

Close:

```text
BUY #9
```

Then price moves upward:

```text
Close SELL #8
```

Then downward:

```text
Close BUY #7
```

Continue:

```text
#10 → close
#9  → close
#8  → close
#7  → close
#6  → close
#5  → close
#4  → close
#3  → close
#2  → close
#1  → close
```

The strategy ends when no EA positions remain.

---

# 35. UNWIND MODE MUST NOT OPEN TRADES

Once MaxEntries is reached:

```text
STATE = UNWIND
```

The EA must NOT:

* Place #11
* Recreate #10
* Recreate #9
* Recreate any closed position
* Add additional hedge positions

UNWIND MODE is strictly for closing the remaining sequence positions.

---

# 36. RANGE BOUNDARY DETECTION

The EA must correctly detect price reaching/crossing:

```text
ReferenceHigh
ReferenceLow
```

Do not require a tick to equal the level exactly.

Markets can move across a level between ticks.

Use appropriate Bid/Ask logic.

For Buy Stop execution:

* MT5 broker handles actual pending execution.
* EA detects the resulting position.

For Sell Stop execution:

* MT5 broker handles actual pending execution.
* EA detects the resulting position.

For UNWIND:

Use the correct executable market price:

* Closing a BUY uses Bid.
* Closing a SELL uses Ask.

The EA must account for spread.

---

# 37. SYMBOL AND BROKER REQUIREMENTS

The EA must correctly handle:

* Digits
* Point size
* Tick size
* Volume step
* Minimum lot
* Maximum lot
* Stops level
* Freeze level

Normalize all order prices and volumes correctly.

---

# 38. SPREAD FILTER

Create:

```text
EnableSpreadFilter
MaxSpreadPoints
```

If enabled and spread exceeds the configured maximum:

* Do not create a new pending order.
* Log the reason.
* Retry safely when spread becomes acceptable.

Do not duplicate the pending order during retry.

---

# 39. SLIPPAGE / DEVIATION

Create:

```text
MaxDeviationPoints
```

Use it for market execution when closing positions.

---

# 40. CHART DISPLAY

Display the following on the chart:

```text
MT5 ALTERNATING HEDGE EA

Reference Timeframe: M5
Reference Time: 08:00

Reference High: xxxx
Reference Low: xxxx
Range: xxxx

RR: 1:2
SL: NONE

Current Cycle: xxxx

Mode:
ENTRY / UNWIND / COMPLETE

Current Entry: #x
Max Entries: 10

Open Positions: x
Total Lots: x.xx
Floating P/L: xxxx
```

Also draw horizontal lines for:

```text
ReferenceHigh
ReferenceLow
```

---

# 41. LOGGING

Provide clear logs such as:

```text
[REFERENCE]
Reference candle closed.
High = 4005.00
Low = 4000.00
Range = 5.00

[INITIAL]
Buy Stop #1 placed.
Lot = 0.01
Price = 4005.00

[INITIAL]
Sell Stop #1 placed.
Lot = 0.01
Price = 4000.00

[TRIGGER]
BUY #1 triggered.

[INITIAL-CLEANUP]
Initial Sell Stop #1 deleted.

[NEXT]
Sell Stop #2 placed.
Lot = 0.02
Price = 4000.00

[TRIGGER]
SELL #2 triggered.

[NEXT]
Buy Stop #3 placed.
Lot = 0.03
Price = 4005.00
```

For Entry #2 onward, logs must NOT say:

```text
Deleting existing pending order
```

because there is no such deletion.

Instead:

```text
[TRIGGER]
SELL #2 triggered.

[NEXT]
BUY STOP #3 placed.
```

---

# 42. STATE MACHINE

Use explicit states.

Recommended:

```text
WAITING_FOR_REFERENCE
REFERENCE_LOCKED
INITIAL_ORDERS_PLACED
ENTRY_SEQUENCE
MAX_ENTRY_REACHED
UNWIND_MODE
CYCLE_COMPLETE
ERROR
```

### WAITING_FOR_REFERENCE

Wait for the configured reference candle.

### REFERENCE_LOCKED

Candle closed and High/Low recorded.

### INITIAL_ORDERS_PLACED

Both initial pending orders exist.

### ENTRY_SEQUENCE

Alternating entries are being accumulated.

### MAX_ENTRY_REACHED

Entry #10 has triggered.

No further pending orders.

### UNWIND_MODE

Close latest remaining positions as price alternates between boundaries.

### CYCLE_COMPLETE

No positions and no pending orders remain.

---

# 43. NEW CYCLE

Create:

```text
NewCyclePolicy
```

Options:

```text
WAIT_FOR_PREVIOUS_CYCLE_TO_FINISH
FORCE_CLOSE_PREVIOUS_CYCLE
ALLOW_MULTIPLE_CYCLES
```

Default:

```text
WAIT_FOR_PREVIOUS_CYCLE_TO_FINISH
```

Do not blindly start another cycle if an existing cycle is still active.

---

# 44. SAFETY

Create optional inputs:

```text
MaxFloatingLoss
MaxDrawdownPercent
MaxTotalLots
```

If any safety limit is reached:

* Stop creating new entries.
* Do not create recovery entries.
* Log the reason.

Do not modify unrelated trades.

---

# 45. MANUAL INTERVENTION

Create:

```text
AllowManualIntervention = false
```

If the user manually closes or modifies an EA position while manual intervention is disabled:

* Detect the inconsistency.
* Do not automatically recreate the position.
* Do not blindly continue the sequence.
* Put the strategy into a safe state and log the event.

---

# 46. RESTART RECOVERY

After MT5/EA restart:

1. Identify EA positions using Magic Number + Symbol.
2. Identify EA pending orders.
3. Read sequence information.
4. Determine the current cycle.
5. Determine the highest sequence number already consumed.
6. Determine whether the EA is in ENTRY MODE or UNWIND MODE.
7. Resume from the existing state.
8. Never duplicate an already existing pending order.
9. Never recreate an already consumed position.

---

# 47. IMPORTANT IMPLEMENTATION DETAIL

The developer must distinguish between:

### Initial pending orders

```text
BUY STOP #1
SELL STOP #1
```

and:

### Subsequent sequence pending orders

```text
SELL STOP #2
BUY STOP #3
SELL STOP #4
BUY STOP #5
...
```

Only the unused initial opposite order is deleted after the first trigger.

After that:

**NO DELETE-AND-REPLACE MECHANISM.**

The process is:

```text
PENDING → TRIGGERED → POSITION REMAINS OPEN → PLACE NEXT OPPOSITE PENDING
```

not:

```text
PENDING → TRIGGERED → DELETE OPPOSITE → REPLACE
```

---

# 48. FINAL CORE ALGORITHM

The developer must implement this exact algorithm:

```text
1. Wait for configured reference candle to close.

2. Record:
   ReferenceHigh
   ReferenceLow
   RangeDistance

3. Place:
   Buy Stop #1 at ReferenceHigh using Lot1.
   Sell Stop #1 at ReferenceLow using Lot1.

4. Wait for the FIRST pending order to trigger.

5. If Buy #1 triggers first:
      Delete ONLY the initial Sell Stop #1.
      Place Sell Stop #2 at ReferenceLow using Lot2.

6. If Sell #1 triggers first:
      Delete ONLY the initial Buy Stop #1.
      Place Buy Stop #2 at ReferenceHigh using Lot2.

7. From Entry #2 onward:

      When current pending order triggers:
          Keep the triggered position OPEN.
          Do NOT delete any other pending order.
          Place the NEXT opposite pending order
          at the original reference boundary
          using the next lot size.

8. Continue until MaxEntries is reached.

9. When Entry #10 triggers:
      Keep Entry #10 OPEN.
      Do NOT place Entry #11.
      Enter UNWIND MODE.

10. In UNWIND MODE:
      Track the highest-numbered remaining open position.

11. If price reaches the opposite reference boundary:
      Close the latest remaining position.

12. On the next reversal:
      Close the next-highest remaining position.

13. Continue:
      #10 → #9 → #8 → #7 → ... → #1.

14. Never recreate a consumed or closed sequence number.

15. When no EA positions remain:
      Cycle complete.

16. Wait for the next valid reference cycle according to
    NewCyclePolicy.
```

---

# 49. NON-NEGOTIABLE RULES

The implementation must satisfy all of the following:

```text
RULE 1:
Reference candle is configurable.

RULE 2:
Reference candle must be CLOSED before its High/Low are used.

RULE 3:
Buy entries always use the original ReferenceHigh.

RULE 4:
Sell entries always use the original ReferenceLow.

RULE 5:
Reference High/Low never move during the cycle.

RULE 6:
Only the initial unused opposite pending order is deleted
after the FIRST entry triggers.

RULE 7:
After Entry #1, NO pending orders are deleted as part
of the normal entry sequence.

RULE 8:
Every triggered position remains open unless its TP is hit
or it is closed during UNWIND MODE.

RULE 9:
After every entry from #2 onward, simply place the next
opposite pending order.

RULE 10:
Lot sizes are user inputs.

RULE 11:
Every position has a 1:2 TP based on the ORIGINAL
reference candle range.

RULE 12:
NO Stop Loss is ever placed.

RULE 13:
Maximum entry is configurable, default 10.

RULE 14:
Entry #11 must never be created when MaxEntries = 10.

RULE 15:
After MaxEntries, switch to UNWIND MODE.

RULE 16:
UNWIND MODE closes positions in reverse sequence order.

RULE 17:
#10 closes first, then #9, then #8, etc.

RULE 18:
Closed entries must never be recreated.

RULE 19:
No duplicate orders.

RULE 20:
No duplicate sequence numbers.

RULE 21:
EA must work on MT5 hedging accounts.

RULE 22:
EA must recover correctly after MT5/EA restart.

RULE 23:
EA must never modify unrelated trades.

RULE 24:
Use Magic Number + Symbol for trade identification.

RULE 25:
Implement robust transaction/state handling using
OnTradeTransaction where appropriate.
```

---

# 50. DEVELOPMENT REQUIREMENT

Do not provide pseudocode or a simplified prototype.

Create the complete `.mq5` Expert Advisor.

The code must:

* Compile without errors.
* Compile without warnings where reasonably possible.
* Use clean modular architecture.
* Use proper MT5 trade classes/APIs.
* Handle trade-server errors.
* Handle rejected orders.
* Handle broker volume restrictions.
* Handle price normalization.
* Handle duplicate transaction events.
* Handle terminal restart.
* Handle VPS restart.
* Handle pending-order execution.
* Handle TP closure.
* Handle maximum-entry transition.
* Handle unwind mode.
* Handle cycle completion.

Before delivering the final EA, simulate the exact following scenario:

```text
Reference High = 4005
Reference Low  = 4000

Lots:
#1  = 0.01
#2  = 0.02
#3  = 0.03
#4  = 0.06
#5  = 0.09
#6  = 0.12
#7  = 0.15
#8  = 0.18
#9  = 0.21
#10 = 0.24
```

Price sequence:

```text
4005
4000
4005
4000
4005
4000
4005
4000
4005
4000
4005
4000
...
```

Verify that the EA produces:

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

with no Entry #11.

Then verify the unwind:

```text
High → close #10
Low  → close #9
High → close #8
Low  → close #7
High → close #6
Low  → close #5
High → close #4
Low  → close #3
High → close #2
Low  → close #1
```

The developer must specifically verify that:

**There is only ONE pending-order deletion in the entire normal 10-entry sequence: the deletion of the unused opposite initial order after the first trigger.**

After that, the EA simply accumulates alternating positions and creates the next opposite pending order.

This distinction is fundamental to the strategy and must not be changed during implementation.
