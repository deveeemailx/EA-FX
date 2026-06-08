# PROv03N-AI Logic Documentation

เอกสารนี้อธิบายการทำงานของ `PROv03N-AI.mq5` ในเชิงสถาปัตยกรรม ระบบตัดสินใจ และลำดับการทำงานของฟังก์ชันหลัก พร้อม **Mermaid diagrams** ที่สามารถนำไปแสดงผลใน Markdown viewer ที่รองรับ Mermaid ได้ทันที

---

## 1. Executive Summary

`PROv03N-AI` เป็น Expert Advisor สำหรับ MetaTrader 5 ที่รวมแนวคิดหลัก 4 ส่วน:

1. **Market Mode Detection** — ใช้ EMA50 + ADX เพื่อจำแนกตลาดเป็น Sideway / Trend Up / Trend Down
2. **Adaptive Grid Execution** — ใช้ ATR + ADX คำนวณ Grid Step แบบ dynamic
3. **Recovery Engine** — เพิ่ม order ฝั่งเดิมเมื่อราคาเคลื่อนสวนทางและกำไรรวมติดลบถึง threshold
4. **Basket Profit Management** — ปิดทั้ง basket ด้วย BasketTP, Lock Profit และ Trailing Profit

---

## 2. High-Level Architecture

```mermaid
flowchart TD
    A[OnInit] --> B[Validate Inputs]
    B --> C[Create ATR / ADX / EMA Handles]
    C --> D[Set Magic Number]
    D --> E[Open CSV Log Files]
    E --> F[Set Timer 1 sec]

    F --> G[OnTick]
    F --> H[OnTimer]

    H --> I[ShowDashboard]

    G --> J[WriteLog every 5 min]
    J --> K{Equity Safe?}
    K -- No --> X1[Return]
    K -- Yes --> L{Allowed Session?}
    L -- No --> X2[Return]
    L -- Yes --> M{Spread OK?}
    M -- No --> X3[Return]
    M -- Yes --> N[Reset Recovery Flags]

    N --> O[Get Position Summary]
    O --> P[Compute Adaptive Grid]
    P --> Q{Delete stale pending?}
    Q -- Yes --> X4[Return]
    Q -- No --> R[Apply LockProfit + TrailingProfit]

    R --> S{Basket Profit >= BasketTP?}
    S -- Yes --> T[Close All Positions + Reset State]
    S -- No --> U[Delete opposite pending orders]

    U --> V{AllWaysTrade = false and No New Candle?}
    V -- Yes --> X5[Return]
    V -- No --> W{No Buy + No Sell + No Pending?}
    W -- Yes --> Y[PlaceFirstOrders]
    W -- No --> Z[Buy/Sell Logic]
```

---

## 3. Sequence Diagram — `OnInit()`

```mermaid
sequenceDiagram
    actor MT5 as MT5 / User Attach EA
    participant EA as PROv03N-AI
    participant IND as Indicator Engine
    participant TRD as Trade Engine
    participant FS as File System
    participant TMR as Timer

    MT5->>EA: OnInit()
    EA->>EA: Validate Inputs

    alt Invalid Inputs
        EA-->>MT5: INIT_PARAMETERS_INCORRECT
    else Valid Inputs
        EA->>IND: Create ATR Handle
        IND-->>EA: ATR_Handle
        EA->>IND: Create ADX Handle
        IND-->>EA: ADX_Handle
        EA->>IND: Create EMA50 Handle
        IND-->>EA: MA_Handle

        alt Any Handle Invalid
            EA-->>MT5: INIT_FAILED
        else Handles OK
            EA->>TRD: SetExpertMagicNumber(MagicNumber)
            EA->>FS: Open PROv03N_Log_SYMBOL_YYYYMMDD.csv
            FS-->>EA: logFileHandle
            EA->>FS: Open PROv03N_Event_SYMBOL_YYYYMMDD.csv
            FS-->>EA: logFileHandleEvent
            EA->>FS: Write CSV headers
            EA->>TMR: EventSetTimer(1)
            EA-->>MT5: INIT_SUCCEEDED
        end
    end
```

### สรุปหน้าที่ `OnInit()`
- ตรวจสอบความถูกต้องของ input
- เตรียม Indicator Handles
- ตั้ง Magic Number
- เปิด log files
- เปิด timer สำหรับ dashboard

---

## 4. Sequence Diagram — `OnTick()` Main Execution

```mermaid
sequenceDiagram
    actor MKT as Market Tick
    participant EA as OnTick()
    participant LOG as WriteLog()
    participant FIL as Filters
    participant POS as Position Summary
    participant PM as Profit Manager
    participant TRD as Trade Engine

    MKT->>EA: OnTick()
    EA->>LOG: WriteLog()
    LOG-->>EA: return

    EA->>FIL: IsEquitySafe()?
    alt Equity Unsafe
        FIL-->>EA: false
        EA-->>MKT: return
    else Equity Safe
        FIL-->>EA: true
        EA->>FIL: AllowTradingNow()?
        alt Not in Session
            FIL-->>EA: false
            EA-->>MKT: return
        else Session OK
            FIL-->>EA: true
            EA->>FIL: SpreadOK()?
            alt Spread Too High
                FIL-->>EA: false
                EA-->>MKT: return
            else Spread OK
                FIL-->>EA: true
                EA->>EA: CheckResetRecoveryFlags()
                EA->>POS: GetPositionSummary()
                POS-->>EA: buyCount, sellCount, totalProfit
                EA->>EA: AdaptiveGridStep()
                EA->>EA: DeleteFirstPendingIfOutsideGrid(gridStep)

                alt Pending Deleted
                    EA-->>MKT: return
                else Continue
                    EA->>PM: LockProfit(totalProfit)
                    EA->>PM: TrailingProfit(totalProfit)
                    EA->>EA: Check BasketTP

                    alt BasketTP Hit
                        EA->>TRD: CloseAllPositions()
                        EA->>EA: Reset recovery/peak/lock state
                        EA-->>MKT: return
                    else Continue
                        EA->>TRD: Delete opposite pending orders
                        EA->>EA: New candle gate (if needed)
                        EA->>EA: Flat book check
                    end
                end
            end
        end
    end
```

### สรุปหน้าที่ `OnTick()`
เป็น controller หลักของ EA ทำหน้าที่เรียกทุก subsystem ตามลำดับ:
- Logging
- Risk filters
- Recovery reset
- Position summary
- Profit control
- Entry / Grid / Recovery execution

---

## 5. Sequence Diagram — First Entry Flow (`PlaceFirstOrders()`)

```mermaid
sequenceDiagram
    participant EA as OnTick()
    participant MM as GetMarketMode()
    participant TRD as Trade Engine

    EA->>EA: PlaceFirstOrders()
    EA->>MM: GetMarketMode()
    MM-->>EA: SIDEWAY / TREND_UP / TREND_DOWN

    alt MODE_SIDEWAY
        EA->>TRD: BuyLimit(MinLot, bid - FirstLimitDistance)
        TRD-->>EA: success/fail
        EA->>TRD: SellLimit(MinLot, ask + FirstLimitDistance)
        TRD-->>EA: success/fail
    else MODE_TREND_UP
        EA->>TRD: BuyStop(MinLot, ask + FirstLimitDistance)
        TRD-->>EA: success/fail
    else MODE_TREND_DOWN
        EA->>TRD: SellStop(MinLot, bid - FirstLimitDistance)
        TRD-->>EA: success/fail
    end
```

### หลักคิดของ First Entry
- **Sideway** → รอราคาเด้งกลับด้วย Limit Orders
- **Trend Up** → รอ breakout ขึ้นด้วย BuyStop
- **Trend Down** → รอ breakout ลงด้วย SellStop

---

## 6. Sequence Diagram — Buy Flow

```mermaid
sequenceDiagram
    participant EA as OnTick()
    participant POS as Position Engine
    participant LOT as Lot Engine
    participant GATE as CanOpenTrade()
    participant TRD as Trade Engine
    participant LOG as Event Log

    EA->>POS: GetLastPrice(BUY)
    POS-->>EA: lastBuyPrice
    EA->>EA: Evaluate totalProfit / RecoveryBuyTriggered

    alt Normal Grid
        EA->>EA: Check bid >= lastBuyPrice + gridStep
        EA->>LOT: NextLotNormal(BUY)
        LOT-->>EA: normalized lot
        EA->>GATE: CanOpenTrade()?
        alt Allowed
            EA->>TRD: trade.Buy(lot)
            TRD-->>EA: success/fail
            alt Success
                EA->>LOG: FileWrite("BUY Normal")
            end
        end

    else Recovery Trigger
        EA->>EA: Check totalProfit <= RecoveryLevel
        EA->>EA: Check distance >= gridStep and priceDirect < 0
        EA->>LOT: NextLotNormal(BUY)
        LOT-->>EA: normalized lot
        EA->>GATE: CanOpenTrade()?
        alt Allowed
            EA->>TRD: trade.Buy(lot)
            TRD-->>EA: success/fail
            alt Success
                EA->>EA: RecoveryBuyTriggered = true
                EA->>LOG: FileWrite("BUY Recovery Trigger")
            end
        end

    else Recovery Grid
        EA->>EA: Check RecoveryBuyTriggered == true
        EA->>EA: Check distance >= gridStep and priceDirect < 0
        EA->>LOT: NextLotRecovery(BUY)
        LOT-->>EA: normalized lot
        EA->>GATE: CanOpenTrade()?
        alt Allowed
            EA->>TRD: trade.Buy(lot)
            TRD-->>EA: success/fail
            alt Success
                EA->>LOG: FileWrite("BUY Recovery Grid")
            end
        end
    end
```

### สรุป Buy Flow
- **BUY Normal** → เติม buy ตามทิศทางบวก
- **BUY Recovery Trigger** → เริ่ม recovery เมื่อ floating รวมติดลบและราคาลงสวน
- **BUY Recovery Grid** → เติม buy ต่อระหว่าง recovery

---

## 7. Sequence Diagram — Sell Flow

```mermaid
sequenceDiagram
    participant EA as OnTick()
    participant POS as Position Engine
    participant LOT as Lot Engine
    participant GATE as CanOpenTrade()
    participant TRD as Trade Engine
    participant LOG as Event Log

    EA->>POS: GetLastPrice(SELL)
    POS-->>EA: lastSellPrice
    EA->>EA: Evaluate totalProfit / RecoverySellTriggered

    alt Normal Grid
        EA->>EA: Check bid <= lastSellPrice - gridStep
        EA->>LOT: NextLotNormal(SELL)
        LOT-->>EA: normalized lot
        EA->>GATE: CanOpenTrade()?
        alt Allowed
            EA->>TRD: trade.Sell(lot)
            TRD-->>EA: success/fail
            alt Success
                EA->>LOG: FileWrite("SELL Normal")
            end
        end

    else Recovery Trigger
        EA->>EA: Check totalProfit <= RecoveryLevel
        EA->>EA: Check distance >= gridStep and priceDirect > 0
        EA->>LOT: NextLotNormal(SELL)
        LOT-->>EA: normalized lot
        EA->>GATE: CanOpenTrade()?
        alt Allowed
            EA->>TRD: trade.Sell(lot)
            TRD-->>EA: success/fail
            alt Success
                EA->>EA: RecoverySellTriggered = true
                EA->>LOG: FileWrite("SELL Recovery Trigger")
            end
        end

    else Recovery Grid
        EA->>EA: Check RecoverySellTriggered == true
        EA->>EA: Check distance >= gridStep and priceDirect > 0
        EA->>LOT: NextLotRecovery(SELL)
        LOT-->>EA: normalized lot
        EA->>GATE: CanOpenTrade()?
        alt Allowed
            EA->>TRD: trade.Sell(lot)
            TRD-->>EA: success/fail
            alt Success
                EA->>LOG: FileWrite("SELL Recovery Grid")
            end
        end
    end
```

### สรุป Sell Flow
- **SELL Normal** → เติม sell ตามทิศทางลง
- **SELL Recovery Trigger** → เริ่ม recovery เมื่อ floating รวมติดลบและราคาดีดขึ้นสวน
- **SELL Recovery Grid** → เติม sell ต่อใน recovery phase

---

## 8. Sequence Diagram — Recovery Flow

```mermaid
sequenceDiagram
    participant EA as OnTick()
    participant POS as Position Summary
    participant REC as Recovery Engine
    participant LOT as Lot Engine
    participant GATE as Trade Cooldown
    participant TRD as Trade Engine
    participant LOG as Event Log

    EA->>POS: GetPositionSummary()
    POS-->>EA: totalProfit, activeSide

    EA->>REC: Check recovery threshold
    alt totalProfit > RecoveryLevel
        REC-->>EA: Recovery not active
        EA->>EA: Run Normal Grid only
    else totalProfit <= RecoveryLevel
        REC-->>EA: Recovery condition met

        alt Active Side = BUY and RecoveryBuyTriggered = false
            EA->>EA: Check price moved against BUY >= gridStep
            EA->>LOT: NextLotNormal(BUY)
            EA->>GATE: CanOpenTrade()?
            EA->>TRD: trade.Buy(lot)
            TRD-->>EA: success
            EA->>EA: RecoveryBuyTriggered = true
            EA->>LOG: FileWrite(BUY Recovery Trigger)

        else Active Side = BUY and RecoveryBuyTriggered = true
            EA->>EA: Check price moved against BUY >= gridStep
            EA->>LOT: NextLotRecovery(BUY)
            EA->>GATE: CanOpenTrade()?
            EA->>TRD: trade.Buy(lot)
            EA->>LOG: FileWrite(BUY Recovery Grid)

        else Active Side = SELL and RecoverySellTriggered = false
            EA->>EA: Check price moved against SELL >= gridStep
            EA->>LOT: NextLotNormal(SELL)
            EA->>GATE: CanOpenTrade()?
            EA->>TRD: trade.Sell(lot)
            TRD-->>EA: success
            EA->>EA: RecoverySellTriggered = true
            EA->>LOG: FileWrite(SELL Recovery Trigger)

        else Active Side = SELL and RecoverySellTriggered = true
            EA->>EA: Check price moved against SELL >= gridStep
            EA->>LOT: NextLotRecovery(SELL)
            EA->>GATE: CanOpenTrade()?
            EA->>TRD: trade.Sell(lot)
            EA->>LOG: FileWrite(SELL Recovery Grid)
        end
    end
```

### แนวคิดของ Recovery Flow
Recovery จะเริ่มเมื่อ:

```text
totalProfit <= RecoveryLevel
```

และหลังจาก trigger แล้ว EA จะเติมไม้ฝั่งเดิมต่อทุกครั้งที่ราคาเคลื่อนสวนทางเกิน `gridStep`

---

## 9. Sequence Diagram — Profit Exit Flow

```mermaid
sequenceDiagram
    participant EA as OnTick()
    participant PM as Profit Manager
    participant TRD as Trade Engine

    EA->>PM: LockProfit(totalProfit)
    PM->>PM: Update LockedProfit if needed
    alt totalProfit <= LockedProfit
        PM->>TRD: CloseAllPositions()
        PM->>EA: Reset recovery / peak / locked state
    end

    EA->>PM: TrailingProfit(totalProfit)
    PM->>PM: Update PeakProfit if needed
    alt PeakProfit - totalProfit >= TrailingStep
        PM->>TRD: CloseAllPositions()
        PM->>EA: Reset recovery / peak state
    end

    EA->>EA: Check BasketTP
    alt totalProfit >= BasketTP
        EA->>TRD: CloseAllPositions()
        EA->>EA: Reset all state
    end
```

### Exit Conditions
ระบบจะปิดทั้ง basket เมื่อเกิดอย่างใดอย่างหนึ่ง:

1. `totalProfit >= BasketTP`
2. `profit <= LockedProfit`
3. `PeakProfit - profit >= TrailingStep`

---

## 10. Functional Map

| Function | Responsibility |
|---|---|
| `OnInit()` | เตรียมระบบทั้งหมด |
| `OnTimer()` | อัปเดต dashboard |
| `OnTick()` | ควบคุม flow หลัก |
| `GetMarketMode()` | จำแนก market regime |
| `AdaptiveGridStep()` | คำนวณ dynamic grid spacing |
| `PlaceFirstOrders()` | วาง pending order ไม้แรก |
| `GetPositionSummary()` | สรุปสถานะ position ปัจจุบัน |
| `GetLastPrice()` / `GetLastLot()` | หาตำแหน่งอ้างอิงของ order ล่าสุด |
| `NextLotNormal()` / `NextLotRecovery()` | คำนวณ lot ไม้ถัดไป |
| `CanOpenTrade()` | ป้องกัน duplicate order |
| `LockProfit()` | ล็อกกำไรรวมขั้นต่ำ |
| `TrailingProfit()` | ปิด basket เมื่อกำไรย่อจาก peak |
| `CloseAllPositions()` | ปิดทุก order ของ basket |
| `CheckResetRecoveryFlags()` | reset recovery flags อัตโนมัติ |
| `WriteLog()` | บันทึกสถานะระบบทุก 5 นาที |

---

## 11. Practical Reading Guide

ถ้าอ่านระบบนี้แบบมืออาชีพ ให้มองเป็น 5 เลเยอร์:

1. **Boot Layer** → `OnInit()`
2. **Observability Layer** → `ShowDashboard()`, `WriteLog()`
3. **Risk Layer** → `IsEquitySafe()`, `AllowTradingNow()`, `SpreadOK()`
4. **Execution Layer** → `PlaceFirstOrders()`, Buy Flow, Sell Flow
5. **Basket Exit Layer** → `LockProfit()`, `TrailingProfit()`, `BasketTP`

---

## 12. Conclusion

`PROv03N-AI` เป็น EA ที่ออกแบบเป็นระบบค่อนข้างครบองค์ประกอบสำหรับ Grid Trading เชิงใช้งานจริง โดยมี:
- การแยก market regime
- adaptive position spacing
- recovery logic
- basket-level exit controls
- observability ผ่าน dashboard และ logs

เหมาะสำหรับใช้ทั้งในงาน:
- review logic
- documentation ภายในทีม
- handoff ให้ developer / quant / tester
- ใช้เป็นเอกสารอ้างอิงเวลาปรับ strategy ต่อในอนาคต
