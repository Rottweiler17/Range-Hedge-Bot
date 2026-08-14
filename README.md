# MT5 Alternating Hedge Range Bot

An Expert Advisor (EA) for MetaTrader 5 implementing an **alternating accumulating hedge range strategy** with automated basket take profit closing and reverse sequence unwind mode.

---

## 📌 Executive Summary — How The Bot Works

Unlike traditional grid EAs that continuously delete and replace pending orders, this EA locks a single reference candle's High and Low levels and uses them for an entire trading cycle.

```
       ┌─────────────────────────────────────────────────────────┐
       │              1. WAITING FOR REFERENCE CANDLE            │
       │   Monitors ReferenceTimeframe at ReferenceHour:Minute    │
       └────────────────────────────┬────────────────────────────┘
                                    │ Candle Closes
                                    ▼
       ┌─────────────────────────────────────────────────────────┐
       │               2. REFERENCE LEVEL LOCKING                │
       │   Locks ReferenceHigh, ReferenceLow, and RangeDistance  │
       └────────────────────────────┬────────────────────────────┘
                                    │
                                    ▼
       ┌─────────────────────────────────────────────────────────┐
       │               3. INITIAL PENDING ORDERS                 │
       │   Places BUY STOP #1 @ High and SELL STOP #1 @ Low       │
       └────────────────────────────┬────────────────────────────┘
                                    │ First Order Triggers
                                    ▼
       ┌─────────────────────────────────────────────────────────┐
       │               4. ENTRY SEQUENCE (1..10)                 │
       │   - Deletes ONLY the unused initial opposite order #1   │
       │   - Places opposite pending order #2                    │
       │   - From #2 onward: NO PENDING ORDERS DELETED           │
       │   - Accumulates alternating positions up to MaxEntries   │
       └────────────────────────────┬────────────────────────────┘
                                    │
               ┌────────────────────┴────────────────────┐
               │                                         │
  Any Position Hits TP                      Entry #10 Triggers
               │                                         │
               ▼                                         ▼
 ┌──────────────────────────┐             ┌──────────────────────────┐
 │ 5A. BASKET TP CLOSE      │             │ 5B. UNWIND MODE          │
 │ Closes ALL running       │             │ If price oscillates,     │
 │ positions & deletes      │             │ close positions in       │
 │ pending orders           │             │ reverse (#10 -> #1)      │
 └─────────────┬────────────┘             └─────────────┬────────────┘
               │                                         │
               └────────────────────┬────────────────────┘
                                    │ All Positions Closed
                                    ▼
       ┌─────────────────────────────────────────────────────────┐
       │                  6. CYCLE COMPLETE                      │
       │   Resets stack and waits for next reference candle      │
       └─────────────────────────────────────────────────────────┘
```

---

## ⚙️ Core Strategy Rules & Mechanisms

### 1. Reference Candle Locking
- At `InpRefHour:InpRefMinute` on `InpRefTimeframe` (e.g. `08:00` on `M5`), the EA waits for the candle to **completely close**.
- Records:
  $$\text{ReferenceHigh} = \text{Candle High}$$
  $$\text{ReferenceLow} = \text{Candle Low}$$
  $$\text{RangeDistance} = \text{ReferenceHigh} - \text{ReferenceLow}$$
- These price boundaries and range distance are **locked for the entire trading cycle** and never change.

---

### 2. Initial Trigger & Single Deletion Rule
- Places initial `BUY STOP #1` @ `ReferenceHigh` (Lot 1) and `SELL STOP #1` @ `ReferenceLow` (Lot 1). Both `SL = 0`.
- When the **FIRST** pending order triggers (e.g., Buy #1 triggers):
  - **Deletes ONLY the unused initial Sell Stop #1.**
  - Immediately places `SELL STOP #2` @ `ReferenceLow` using Lot 2.

---

### 3. Non-Deleting Accumulation Sequence (Entries 2 to 10)
- **CRITICAL RULE**: After Entry #1, **NO PENDING ORDERS OR POSITIONS ARE EVER DELETED** during the entry phase.
- Sequence flow:
  1. `BUY #1` triggers $\rightarrow$ Place `SELL STOP #2` @ Low (Lot 2).
  2. `SELL #2` triggers $\rightarrow$ Place `BUY STOP #3` @ High (Lot 3). (`BUY #1` & `SELL #2` remain open!)
  3. `BUY #3` triggers $\rightarrow$ Place `SELL STOP #4` @ Low (Lot 4).
  4. `SELL #4` triggers $\rightarrow$ Place `BUY STOP #5` @ High (Lot 5).
  5. Continues up to `InpMaxEntries` (default 10).
- Once Entry #10 triggers, **Entry #11 is NEVER created**.

---

### 4. Basket Take Profit Close & Unwind Mode

#### 4A. Take Profit Basket Close (`InpCloseAllOnAnyTP = true`)
- **ANY ENTRY TP**: Whether only 1 trade, 3 trades (e.g., Buy #1, Sell #2, Buy #3), 5 trades, or 10 trades have been placed:
  - If price moves in either direction and reaches the Take Profit price of **ANY active position**:
  - The EA **immediately deletes all waiting pending orders** and **closes ALL running open positions for that cycle**, locking in the net profit for the cycle and completing it.

#### 4B. Reverse Sequence Unwind Mode
- If price oscillates back and forth instead of reaching TP after MaxEntries (10 entries), price crossing the reference boundaries closes positions one by one in **reverse sequence order** (#10, then #9, #8, #7 ... down to #1).
- Consumed or closed sequence entries are never recreated within the cycle.

---

## 🎛️ Input Parameter Reference

| Parameter | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| **InpRefTimeframe** | `ENUM_TIMEFRAMES` | `PERIOD_M5` | Timeframe of reference candle |
| **InpRefHour** | `int` | `8` | Reference candle hour (0-23) |
| **InpRefMinute** | `int` | `0` | Reference candle minute (0-59) |
| **InpLot1 .. InpLot10** | `double` | `0.01 .. 0.24` | Configurable lot sizes for sequence entries 1 to 10 |
| **InpMaxEntries** | `int` | `10` | Maximum number of sequence entries |
| **InpRewardRatio** | `double` | `2.0` | Reward ratio (TP = $\text{Entry} \pm \text{RangeDistance} \times \text{RewardRatio}$) |
| **InpCloseAllOnAnyTP** | `bool` | `true` | Close ALL running positions & pending orders whenever ANY trade hits TP (1..10) |
| **InpCloseAllOnMaxEntryTP** | `bool` | `true` | Close all running positions when TP is hit after MaxEntries |
| **InpInitialDirection** | `ENUM_INITIAL_DIR` | `INITIAL_BUY_FIRST` | Initial direction sequence (`BUY_FIRST` or `SELL_FIRST`) |
| **InpMagicNumber** | `ulong` | `123456` | Magic Number for position/order identification |
| **InpNewCyclePolicy** | `ENUM_NEW_CYCLE_POLICY` | `POLICY_WAIT_FOR_PREVIOUS` | Action when cycle finishes |
| **InpEnableSpreadFilter** | `bool` | `false` | Enable max spread filter |
| **InpMaxSpreadPoints** | `int` | `30` | Max allowed spread in points |
| **InpMaxDeviationPoints** | `ulong` | `10` | Max slippage/deviation points |

---

## 🔄 EA State Recovery Across Restarts

The EA encodes metadata in order/position comments formatted as `RHB|<CycleID>|<SeqNum>|<Dir>`.

Upon MT5/VPS/terminal restart or EA re-attach, `OnInit()` executes `RecoverState()`:
1. Scans open positions and pending orders matching `InpMagicNumber` and `_Symbol`.
2. Reconstructs sequence stack, locked reference High/Low levels, consumed entries, and current active mode.
3. Resumes execution seamlessly without placing duplicate orders or recreating closed entries.

---

## 💻 Project Files

- [AlternatingHedgeBot.mq5](file:///d:/Trading/Range%20Hedge%20Bot/AlternatingHedgeBot.mq5) — Main Expert Advisor source code.
- [Task.md](file:///d:/Trading/Range%20Hedge%20Bot/Task.md) — Original complete functional specification.
- [README.md](file:///d:/Trading/Range%20Hedge%20Bot/README.md) — Comprehensive bot operation & architecture summary.
- [.agents/AGENTS.md](file:///d:/Trading/Range%20Hedge%20Bot/.agents/AGENTS.md) — Agent session rules and context preservation file.
