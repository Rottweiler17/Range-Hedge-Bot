# MT5 Range Hedge Bot — Production Hardened

An Expert Advisor (EA) for MetaTrader 5 implementing an **alternating accumulating hedge range strategy** with automated basket take profit closing, reverse sequence unwind mode, production-grade transaction engine, and persistent state recovery.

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
       │   Resets stack and clears terminal persistent state     │
       └────────────────────────────┬────────────────────────────┘
```

---

## ⚙️ Core Strategy Rules & Hardened Execution

### 1. Reference Candle Locking
- At `InpRefHour:InpRefMinute` on `InpRefTimeframe` (e.g. `08:00` on `M5`), the EA waits for the candle to **completely close**.
- Records:
  $$\text{ReferenceHigh} = \text{Candle High}$$
  $$\text{ReferenceLow} = \text{Candle Low}$$
  $$\text{RangeDistance} = \text{ReferenceHigh} - \text{ReferenceLow}$$
- Price boundaries and range distance are **locked for the entire trading cycle** and never modified.

### 2. Initial Trigger, Dual-Trigger Protection & Single Deletion
- Places initial `BUY STOP #1` @ `ReferenceHigh` (Lot 1) and `SELL STOP #1` @ `ReferenceLow` (Lot 1). Both `SL = 0`.
- **First Trigger**: When the FIRST order triggers (e.g., Buy #1):
  - **Deletes ONLY the unused initial Sell Stop #1.**
  - Immediately places `SELL STOP #2` @ `ReferenceLow` using Lot 2.
- **Dual-Trigger Protection**: If extreme volatility causes both initial orders to execute simultaneously, the EA detects `FIRST_TRIGGER_DUAL_ERROR`, logs the abnormality, and halts safely in `STATE_ERROR`.

### 3. Non-Deleting Accumulation Sequence (Entries 2 to 10)
- **CRITICAL RULE**: After Entry #1, **NO PENDING ORDERS OR POSITIONS ARE EVER DELETED** during the entry phase.
- Sequence flow:
  1. `BUY #1` triggers $\rightarrow$ Place `SELL STOP #2` @ Low (Lot 2).
  2. `SELL #2` triggers $\rightarrow$ Place `BUY STOP #3` @ High (Lot 3). (`BUY #1` & `SELL #2` remain open!)
  3. `BUY #3` triggers $\rightarrow$ Place `SELL STOP #4` @ Low (Lot 4).
  4. `SELL #4` triggers $\rightarrow$ Place `BUY STOP #5` @ High (Lot 5).
  5. Continues up to `InpMaxEntries` (default 10).
- Entry #11 is **NEVER** created.

### 4. Reliable Trade-Event Transaction Processing (`OnTradeTransaction`)
- Inspects `TRADE_TRANSACTION_DEAL_ADD` and `HistoryDealGetInteger(deal, DEAL_REASON)`.
- **Genuine TP Execution**: Triggers global basket exit when `DEAL_REASON_TP` occurs.
- **Manual Intervention Detection**: If positions are manually closed outside the EA (`DEAL_REASON_CLIENT`, `DEAL_REASON_MOBILE`, `DEAL_REASON_WEB`) while `InpAllowManualIntervention == false`, logs `[MANUAL INTERVENTION DETECTED]` and halts safely without misinterpreting the close as TP or recreating orders.

### 5. Persistent Terminal State Recovery (`GlobalVariable`)
- Saves active cycle variables to MT5 Terminal Global Variables (`RHB_<Magic>_<Symbol>_*`): `CycleID`, `RefTime`, `RefHigh`, `RefLow`, `State`, `FirstTrigger`.
- Survives MT5, VPS, terminal restarts, and internet disconnections.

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
| **InpCloseAllOnAnyTP** | `bool` | `true` | Close ALL running positions & pending orders whenever ANY trade hits TP |
| **InpCloseAllOnMaxEntryTP** | `bool` | `true` | Close all running positions when TP is hit after MaxEntries |
| **InpInitialDirection** | `ENUM_INITIAL_DIR` | `INITIAL_BUY_FIRST` | Initial direction sequence (`BUY_FIRST` or `SELL_FIRST`) |
| **InpMagicNumber** | `ulong` | `123456` | Magic Number for position/order identification |
| **InpEnableSpreadFilter** | `bool` | `false` | Enable max spread filter |
| **InpMaxSpreadPoints** | `int` | `30` | Max allowed spread in points |
| **InpMaxDeviationPoints** | `ulong` | `10` | Max slippage/deviation points |
| **InpEnableMaxFloatingLoss** | `bool` | `false` | Enable Max Floating Loss Safety Filter |
| **InpMaxFloatingLoss** | `double` | `0.0` | Max floating loss threshold ($) |
| **InpEnableMaxDrawdown** | `bool` | `false` | Enable Max Drawdown Safety Filter |
| **InpMaxDrawdownPercent**| `double` | `0.0` | Max account drawdown threshold (%) |
| **InpEnableMaxTotalLots** | `bool` | `false` | Enable Max Total Exposure Filter |
| **InpMaxTotalLots** | `double` | `0.0` | Max total exposure limit (Open + Pending Lots) |
| **InpSafetyAction** | `ENUM_SAFETY_ACTION` | `SAFETY_CLOSE_ALL_AND_HALT` | Action taken when safety limit breached |
| **InpAllowManualIntervention** | `bool` | `false` | Allow manual position modification/close |

---

## 💻 Project Files

- [RangeHedgeBot.mq5](file:///d:/Trading/Range%20Hedge%20Bot/RangeHedgeBot.mq5) — Production-hardened Expert Advisor source code.
- [Updates.md](file:///d:/Trading/Range%20Hedge%20Bot/Updates.md) — Complete 46-section production hardening specification.
- [Task.md](file:///d:/Trading/Range%20Hedge%20Bot/Task.md) — Original functional specification document.
- [README.md](file:///d:/Trading/Range%20Hedge%20Bot/README.md) — Comprehensive bot operation & architecture summary.
- [.agents/AGENTS.md](file:///d:/Trading/Range%20Hedge%20Bot/.agents/AGENTS.md) — Agent session rules and context preservation file.
