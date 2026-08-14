# Range Hedge Bot - Agent Workspace Context & Instructions

This repository contains the **MT5 Alternating Hedge Range Bot Expert Advisor**.

## Core Knowledge & Architecture Snapshot

### 1. File Structure
- `AlternatingHedgeBot.mq5`: Main MT5 EA source code (single modular file).
- `Task.md`: Complete specification document (50 sections).
- `README.md`: System overview, user inputs, state machine diagram, and rules.
- `.agents/AGENTS.md`: Context preservation file for AI agent sessions.

### 2. Strategy Fundamentals
- **Hedging Account Required**: MT5 `ACCOUNT_MARGIN_MODE_RETAIL_HEDGING` mandatory.
- **Reference Range**: Configurable timeframe, hour, minute. Must be closed before High/Low locking. Range distance locked for entire cycle.
- **Initial Setup**: Buy Stop #1 @ High (Lot1), Sell Stop #1 @ Low (Lot1). Both SL = 0.
- **Single Initial Deletion Rule**: Only the unused opposite initial pending order #1 is deleted after the FIRST entry triggers.
- **Non-Deleting Accumulation**: From Entry #2 onward up to `InpMaxEntries` (default 10), **NO pending orders are deleted** when entries trigger. Positions accumulate.
- **Take Profit Basket Close (`InpCloseAllOnAnyTP`)**: Whenever ANY open position (whether 3 trades, 5 trades, or 10 trades) hits its Take Profit level, the EA deletes all waiting pending orders and closes ALL running positions for that cycle immediately (`CloseAllCyclePositions()`).
- **Unwind Mode**: If price oscillates after entry #10 without hitting TP, price crossing reference boundaries closes positions in reverse sequence order (#10 down to #1).
- **Restart Recovery**: Position comments formatted `RHB|<CycleID>|<SeqNum>|<Dir>` enable full state reconstruction via `RecoverState()`.

### 3. Guidelines for Future Modifications
- Never introduce delete-and-replace logic for entries 2 to 10 (violates Rule 7).
- Never assign Stop Loss values (`SL = 0.0` mandatory).
- Preserve transaction safety with `OnTradeTransaction()` and `SyncStackWithBroker()`.
