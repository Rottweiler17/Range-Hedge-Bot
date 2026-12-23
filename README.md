# MT5 Range Hedge Bot — Multi-Session Production Hardened

An Expert Advisor (EA) for MetaTrader 5 implementing an **alternating accumulating hedge range strategy** with automated basket take profit closing, multi-session reference times, reverse sequence unwind mode, and persistent state recovery.

---

## 📌 Executive Summary — How The Bot Works

Unlike traditional grid EAs that continuously delete and replace pending orders, this EA locks a single reference candle's High and Low levels at user-configured session times (e.g., London Open `08:00`, NY Open `13:30`, Asian Open `00:00`, Custom `18:00`) and uses them for each trading cycle.

```
       ┌─────────────────────────────────────────────────────────┐
       │              1. WAITING FOR REFERENCE CANDLE            │
       │   Monitors ReferenceTimeframe at Enabled Sessions       │
       │   (Session 1: 08:00, Session 2: 13:30, etc.)            │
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
       │   Resets stack & waits for next reference session time  │
       └─────────────────────────────────────────────────────────┘
```

---

## ⚙️ Core Strategy Rules & Multi-Session Execution

### 1. Multi-Session Reference Candle Locking
- Monitors up to **4 independent Reference Session Times**:
  - **Session 1** (e.g. London Open `08:00`)
  - **Session 2** (e.g. New York Open `13:30`)
  - **Session 3** (e.g. Asian Open `00:00`)
  - **Session 4** (e.g. Custom Evening `18:00`)
- When any enabled reference candle closes, the EA locks:
  $$\text{ReferenceHigh} = \text{Candle High}$$
  $$\text{ReferenceLow} = \text{Candle Low}$$
  $$\text{RangeDistance} = \text{ReferenceHigh} - \text{ReferenceLow}$$
- Price boundaries and range distance remain **locked for the entire trading cycle**.

### 2. Dynamic Initial Trigger & Single Deletion
- Places initial `BUY STOP #1` @ `ReferenceHigh` (Lot 1) and `SELL STOP #1` @ `ReferenceLow` (Lot 1). Both `SL = 0`.
- **First Trigger**: Whichever level market price breaks out to first (High or Low) **automatically & dynamically determines Entry #1**:
  - If `BUY STOP #1` triggers first $\rightarrow$ `BUY #1` opens. EA deletes unused `SELL STOP #1` and places `SELL STOP #2` @ Low (Lot 2).
  - If `SELL STOP #1` triggers first $\rightarrow$ `SELL #1` opens. EA deletes unused `BUY STOP #1` and places `BUY STOP #2` @ High (Lot 2).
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

### 4. Basket Take Profit Close (`InpCloseAllOnAnyTP = true`)
- Whenever ANY open position hits its Take Profit level:
  - The EA **immediately deletes all waiting pending orders** and **closes ALL running positions for that cycle**, locking in net profit and completing the cycle.

---

## 🎛️ Input Parameter Reference

| Parameter | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| **InpRefTimeframe** | `ENUM_TIMEFRAMES` | `PERIOD_M5` | Timeframe of reference candle |
| **InpEnableSession1** | `bool` | `true` | Enable Session 1 reference time |
| **InpRefHour1 / Minute1**| `int` | `8 / 0` | Session 1 Time (London Open `08:00`) |
| **InpEnableSession2** | `bool` | `true` | Enable Session 2 reference time |
| **InpRefHour2 / Minute2**| `int` | `13 / 30` | Session 2 Time (New York Open `13:30`) |
| **InpEnableSession3** | `bool` | `false` | Enable Session 3 reference time |
| **InpRefHour3 / Minute3**| `int` | `0 / 0` | Session 3 Time (Asian Open `00:00`) |
| **InpEnableSession4** | `bool` | `false` | Enable Session 4 reference time |
| **InpRefHour4 / Minute4**| `int` | `18 / 0` | Session 4 Time (Custom Evening `18:00`) |
| **InpLot1 .. InpLot10** | `double` | `0.01 .. 0.24` | Configurable lot sizes for sequence entries 1 to 10 |
| **InpMaxEntries** | `int` | `10` | Maximum number of sequence entries |
| **InpRewardRatio** | `double` | `2.0` | Reward ratio (TP = $\text{Entry} \pm \text{RangeDistance} \times \text{RewardRatio}$) |
| **InpCloseAllOnAnyTP** | `bool` | `true` | Close ALL running positions & pending orders whenever ANY trade hits TP |
| **InpCloseAllOnMaxEntryTP** | `bool` | `true` | Close all running positions when TP is hit after MaxEntries |
| **InpWaitForPreviousCycle** | `bool` | `true` | Wait for Previous Cycle to Finish Before Starting New Cycle |
| **InpMagicNumber** | `ulong` | `123456` | Magic Number for position/order identification |
| **InpEnableSpreadFilter** | `bool` | `false` | Enable max spread filter |
| **InpMaxSpreadPoints** | `int` | `30` | Max allowed spread in points |
| **InpMaxDeviationPoints** | `ulong` | `10` | Max slippage/deviation points |

---

## EMA Hedge Bot (`EmaHedgeBot.mq5`)

A separate EA with its own rules; it does not share settings or logic with `RangeHedgeBot.mq5`.

- **Entry 1**: last closed candle above the EMA 200 = buy, below = sell. TP 5, and a backup SL that is only reached if the hedge order is missing. If it hits TP, the waiting hedge order is deleted and a new entry 1 opens from the EMA.
- **Hedge**: opposite stop order one hedge zone (5) away. Entries then alternate between the same two levels.
- **TP by entries triggered** (applied to all open positions): 1 = 5, 2-4 = 10, 5-8 = 12.5, 9-12 = 15, 13-16 = 17.5. From entry 2, each side's SL is the other side's TP.
- **Unwind, only after the last entry** (`InpMaxEntries`, default 8, up to 16): SL of the last entry = entry price of the one before it. When it is hit, the next one down gets the same treatment, and so on. No new entries open. #1 has no earlier entry, so it keeps its normal SL.
- **Cycle end**: when either outer exit is reached (or a position is closed by hand before the unwind), everything left is closed and the EA starts again.
- **Distances**: in ATR mode (default) the hedge zone is H1 ATR(24) x `InpAtrMultiplier` (3), sized once per cycle, and every TP keeps its proportion to the zone. In fixed mode the distances are used as typed.
- **Protection**: loss cap per cycle, daily loss cap, spread limit, margin check for all entries, and trading hours. The filters only hold back entry 1, never a hedge. The caps are in account currency and work only while MT5 is running; a price gap can exceed them. **Set them, and the lots, to suit the account.**
- **Original v1 behaviour**: `InpDistanceMode` = Fixed, `InpMaxEntries` = 16, both loss caps and `InpMaxSpreadPct` = 0, `InpCheckMargin` = false.
- All distances (in price units), stage boundaries and the 16 lots are inputs. The Experts log prints the basket result for every step at startup.

---

## Nasdaq Momentum Bot (`NasdaqMomentumBot.mq5`)

A separate intraday EA for USTEC / NAS100. Not a hedge or grid: one position at a time, closed every day. Based on Zarattini, Aziz & Barbon, "Beat the Market" (SSRN 4824172).

- **Noise area**: average move from the 09:30 New York open at each half hour, over the last 14 sessions, placed around today's open and the previous close.
- **Checks** every 30 minutes, 10:00 to 15:30 New York. Buy above the area and VWAP, sell below both. Leave when price is back inside the area or crosses VWAP. Everything is closed at 15:55.
- **Size**: 10% yearly volatility target, at most 4x leverage, rounded down. If the minimum lot is too big for the account, it does not trade.
- **Protection**: broker-side stop loss (2 typical daily moves), 2% daily loss limit, spread limit, late-entry limit, US holidays and early closes skipped.
- **Server clock**: `InpServerGmtWinter` and `InpServerDst` must match the broker. Live, a mismatch raises an alert and blocks entries. **The Strategy Tester cannot check this**, so confirm it before trusting a backtest.
- **Simulated on M1 data, July 2021 to December 2026** (1.8 basis points per round trip): Sharpe 1.27 for 2021-24 and 0.72 for 2025-26, max drawdown 5.3%, 40% winning trades. Costs matter: at double the cost most of the profit is gone.

---

## 💻 Project Files

- [RangeHedgeBot.mq5](file:///d:/Trading/Range%20Hedge%20Bot/RangeHedgeBot.mq5) — Multi-session production-hardened Expert Advisor.
- [Updates.md](file:///d:/Trading/Range%20Hedge%20Bot/Updates.md) — Production hardening specification.
- [Task.md](file:///d:/Trading/Range%20Hedge%20Bot/Task.md) — Complete functional specification document.
- [README.md](file:///d:/Trading/Range%20Hedge%20Bot/README.md) — System summary & user input reference.
- [.agents/AGENTS.md](file:///d:/Trading/Range%20Hedge%20Bot/.agents/AGENTS.md) — Agent session context file.
