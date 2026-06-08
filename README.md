# EA-FX Expert Advisor Project

โปรเจกต์ Expert Advisor (EA) สำหรับ MetaTrader 5 ที่รวม EA หลายตัวสำหรับการเทรด Forex และ Gold

## โครงสร้างโปรเจกต์

```
EA-FX/
├── src/                    # ซอร์สโค้ด MQL5
│   ├── PRDv03N.mq5         # EA หลัก: Grid + Recovery + Trailing/Lock Profit
│   ├── Gold-Market-Strength.mq5  # EA วิเคราะห์ความแข็งแกร่งตลาด Gold
│   ├── IND-TH-PRO.mq5      # Indicator TH Pro
│   └── resistance-sign.mq5 # EA/Indicator แสดงแนวรับแนวต้าน
├── docs/                   # เอกสารประกอบ
├── backtest/               # ผลการ Backtest
├── logs/                   # ไฟล์ Log จากการทำงาน
└── README.md
```

## EA หลัก: PRDv03N

### ฟีเจอร์
- เปิดคำสั่ง Limit/Stop ตาม Market Mode (Sideway / Trend Up / Trend Down)
- บริหารตำแหน่งด้วย Recovery mode เมื่อกำไรต่ำกว่าเกณฑ์
- Trailing Profit และ Lock Profit
- Session filter, Spread filter, Equity protection
- บันทึก log ผลการทำงานลงไฟล์ CSV

### พารามิเตอร์หลัก
| พารามิเตอร์ | คำอธิบาย |
|---|---|
| `MinLot` / `MaxLot` | ขนาด Lot ต่ำสุด / สูงสุด |
| `LotStep` | ขนาดก้าว Lot |
| `MaxOrders` | จำนวน Order สูงสุด |
| `ATR_Period` | คาบ ATR |
| `ATR_Multiplier` | ตัวคูณ ATR |
| `ADX_Period` | คาบ ADX |
| `LockStartProfit` | กำไรเริ่มล็อค |
| `StartTrailing` | กำไรเริ่ม Trailing |
| `BasketTP` | Take Profit รวม (Basket) |

## การใช้งาน

1. เปิด **MetaEditor** (MT5)
2. คัดลอกไฟล์จาก `src/` ไปวางที่ `MQL5/Experts/` หรือ `MQL5/Indicators/`
3. คอมไพล์ไฟล์ที่ต้องการ
4. รันใน **Strategy Tester** หรือ attach กับ Chart ใน MT5

## การพัฒนา

- แก้ไขซอร์สโค้ดในโฟลเดอร์ `src/`
- บันทึกผล Backtest ไว้ในโฟลเดอร์ `backtest/`
- เก็บเอกสารและโน้ตไว้ในโฟลเดอร์ `docs/`

## Git Workflow

```bash
git add .
git commit -m "your message"
git push
```
