# XG-Guard v1.0: Setup & Validasi

> **Belum pernah di-compile atau di-backtest.** Jangan dipasang ke akun real/cent sebelum lolos checklist di bawah.

## 1. Install & compile
1. MT5 → **File → Open Data Folder** → `MQL5/Experts/` → taruh `XG_Guard.mq5` di situ.
2. Buka MetaEditor (F4) → buka file-nya → **Compile** (F7).
   - Kalau ada error, copy **semua** baris error (nomor baris + pesannya) terus kirim balik.
3. Akun harus tipe **HEDGING**. Kalau netting, EA langsung berhenti sendiri.
4. Pasang ke chart **XAUUSD (simbol cent-nya)**. Timeframe chart bebas, EA pakai TF dari input. Nyalakan **Algo Trading**.

## 2. Cek dulu sebelum apa-apa
| Apa | Di mana | Harusnya |
|---|---|---|
| **VPPL** | tab *Experts*, baris `0.01 lot per $1.00 move = X` | **X ≈ 1** (USC). Kalau X ≈ 100, kontraknya 100× lebih besar. Worst-case check bakal nolak trade, dan itu disengaja. |
| **Init line** | `Init: ... eff max levels a/b ... worst case c%` | eff levels = 5/5, worst case kecil (< 2%) |
| **InpMaxSpreadPrice** | default 0.40 | Lihat spread normal gold di broker lu jam London/NY. Set ±1.5× spread normal. Kalau kekecilan, EA nggak bakal pernah entry. |
| **InpRolloverStart/End** | default 23:50–00:15 *server time* | Cocokin sama jam spread melebar di broker lu |
| **Broker GMT offset** | Market Watch → jam server | Buat `InpNFPServerTime`: NFP = 08:30 New York. Contoh server GMT+2 (winter) → `15:30`. |
| **InpFridayCloseTime** | default 21:30 server | Harus sebelum market tutup Jumat di broker lu |

## 3. News di Strategy Tester
Kalender ekonomi **nggak jalan di tester**. Pilih salah satu:
- `InpTesterNewsMode = TN_MANUAL_LIST` lalu isi `InpManualNewsTimes` dengan jam event dalam **server time**, dipisah `;`.
  Contoh: `2025.04.04 15:30;2025.04.10 15:30;2025.05.07 21:00`
- `TN_NFP_RULE`: otomatis tiap Jumat pertama jam `InpNFPServerTime`
- `TN_DISABLED`: tanpa filter berita (hasilnya bakal terlalu optimis)

## 4. Checklist validasi tester (wajib lulus semua)
**Setting:** Model = *Every tick based on real ticks*. Delay = random. Deposit **50,000 USC** di simbol cent broker yang sama.
Kalau history cent pendek: pakai akun standar broker yang sama dengan deposit **50,000 USD** dan `InpBaseCapital = 50000`. **Jangan** test $500 di akun standar.

**Periode (semua harus di-run):**
- Baseline 2023-01-01 → sekarang
- 2020-03 → 2020-04 (COVID crash)
- 2020-08 → 2020-09 (ATH lalu crash)
- 2022-02-15 → 2022-03-31 (perang)
- 2024-03 → 2024-05-15 (rally satu arah)
- 2025-04 → 2025-05-15 (tarif)
- 2025-10 → 2025-11-15 (ATH run lalu reversal)
- 2023-06 → 2023-09 (ranging)

**Yang dibaca:** **Equity Drawdown Relative/Maximal**. Balance DD diabaikan karena grid nyembunyiin floating loss di situ. Baca juga margin level minimum, recovery factor, largest loss, dan baris `COUNTERS` di log (emergency, basket stop-out, cat SL, hedge, prune, max levels, max floating loss).

**Lulus kalau:**
- [ ] Baseline: equity DD relatif < **15%**, tidak ada EMERGENCY di luar periode stres
- [ ] Semua periode stres: equity DD < **25%**, tidak ada stop-out
- [ ] Recovery factor > **3**, profit di ≥ 60% bulan
- [ ] Stress spread 2× normal masih lolos (generated ticks + fixed spread 2× median)
- [ ] Optimasi max 6 parameter (step mult, step growth, lot growth, basket TP, hedge ratio, daily target %). In-sample 2023–2024, forward 2025+. Hanya ambil hasil yang **plateau**, yaitu nilai tetangganya juga lolos.
- [ ] Forward **≥ 4 minggu di demo**. Bandingin slippage & spread live vs tester.

Baru setelah semua dicentang → akun cent.

## 5. Kalau EA ngunci sendiri
- `EMERG LOCK = 1` di dashboard artinya kena emergency overall DD / margin. EA berhenti sampai lu set `InpManualUnlock = true`, restart, lalu balikin ke false.
- `DAY LOCK` reset sendiri di hari berikutnya.
