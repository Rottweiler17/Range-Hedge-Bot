# Range Hedge Bot - Agent Workspace Context & Instructions

This repository contains the **MT5 Range Hedge Bot Expert Advisor** (Multi-Session Production Hardened).

## Core Knowledge & Architecture Snapshot

### 1. File Structure
- `RangeHedgeBot.mq5`: Main MT5 EA source code (single modular file).
- `Updates.md`: Production hardening & bug-fix specification (46 sections).
- `Task.md`: Complete functional specification document (50 sections).
- `README.md`: System overview, user inputs, state machine diagram, and rules.
- `.agents/AGENTS.md`: Context preservation file for AI agent sessions.

### 2. Strategy & Production Engineering Fundamentals
- **Hedging Account Required**: MT5 `ACCOUNT_MARGIN_MODE_RETAIL_HEDGING` mandatory.
- **Multi-Session Reference Range**: Supports up to 4 configurable reference session times per day (Session 1: `08:00`, Session 2: `13:30`, Session 3: `00:00`, Session 4: `18:00`). Reference candle must be closed before locking High/Low.
- **Initial Setup**: Buy Stop #1 @ High (Lot1), Sell Stop #1 @ Low (Lot1). Both SL = 0.
- **Single Initial Deletion Rule**: Only the unused opposite initial pending order #1 is deleted after the FIRST entry triggers.
- **Non-Deleting Accumulation**: From Entry #2 onward up to `InpMaxEntries` (default 10), **NO pending orders are deleted** when entries trigger. Positions accumulate.
- **Take Profit Basket Close (`InpCloseAllOnAnyTP`)**: Whenever ANY open position (whether 3 trades, 5 trades, or 10 trades) hits its Take Profit level, the EA deletes all waiting pending orders and closes ALL running positions for that cycle immediately (`CloseAllCyclePositions()`).
- **Trade Transaction Processing**: `OnTradeTransaction()` inspects `DEAL_REASON_TP` for genuine TP closures and detects manual closures (`DEAL_REASON_CLIENT`, `DEAL_REASON_MOBILE`) or stop-outs (`DEAL_REASON_SO`).
- **Dual-Trigger Protection**: Locks `g_firstTrigger`. If both initial orders execute simultaneously under high volatility, detects `FIRST_TRIGGER_DUAL_ERROR` and halts safely.
- **Persistent State Storage**: Terminal `GlobalVariableSet` / `GlobalVariableGet` saves active cycle variables (`RHB_<Magic>_<Symbol>_*`), ensuring seamless recovery across MT5, VPS, and terminal restarts.
- **Exposure Safety Controls**: `InpSafetyAction` handles floating loss, drawdown, and total exposure breaches (open + pending lots) via `SAFETY_CLOSE_ALL_AND_HALT`.

### 3. Guidelines for Future Modifications
- Never introduce delete-and-replace logic for entries 2 to 10 (violates Rule 7).
- Never assign Stop Loss values (`SL = 0.0` mandatory).
- Never silently alter `ReferenceHigh` or `ReferenceLow` for broker stop distance requirements.
- Preserve transaction safety with `OnTradeTransaction()` and `SyncStackWithBroker()`.
