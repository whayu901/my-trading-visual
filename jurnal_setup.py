# -*- coding: utf-8 -*-
"""
Jurnal SETUP Order Block + Volume Profile (scalping M1, eksekusi di MT5).

Tujuannya beda dari journal.py (yang mencatat SEMUA trade dari export MT5):
file ini mencatat KENAPA sebuah trade diambil, supaya setelah 30-50 trade bisa
dijawab dengan data: setup mana yang benar-benar menghasilkan, dalam satuan R.

  venv/bin/python jurnal_setup.py build     -> bikin jurnal-setup-ob-vp.xlsx
                                               (menolak kalau file sudah ada)
  venv/bin/python jurnal_setup.py analisa   -> ringkasan per kelompok + CI95 E[R]

Isi di Excel/Numbers: kolom Tanggal s/d Catatan. Kolom No, R rencana, R hasil,
sheet Harian (profit per hari vs target $) dan sheet Ringkasan terisi sendiri
(rumus). Kosongkan baris yang belum dipakai.

R hasil dihitung dari harga Entry, SL, Exit:
  BUY  : (Exit - Entry) / (Entry - SL)
  SELL : (Entry - Exit) / (SL - Entry)
Harga dari riwayat MT5 sudah termasuk spread; komisi (kalau ada) tidak.
"""
import os
import sys

import numpy as np
from openpyxl import Workbook, load_workbook
from openpyxl.formatting.rule import FormulaRule
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.worksheet.datavalidation import DataValidation

BASE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(BASE, "jurnal-setup-ob-vp.xlsx")
FIRST, LAST = 3, 2002   # kapasitas 2000 trade
HFIRST, HLAST = 3, 502  # kapasitas 500 hari trading
TARGET_HARIAN = 150     # nilai awal, bisa diubah di sheet Harian
BATAS_RUGI = 150        # nilai awal, bisa diubah di sheet Harian

P = "📋 Panduan"
T = "📒 Trades"
H = "📅 Harian"
RS = "📊 Ringkasan"
qT = f"'{T}'"

PAIRS = ["XAUUSD", "EURUSD", "GBPUSD", "USDJPY"]
SETUP = ["A - Searah bias", "B - Counter ke VA"]
BIAS = ["Searah", "Melawan", "Netral"]
LEVEL = ["VAL", "VAH", "POC", "pVAL", "pVAH", "pPOC", "Tidak ada"]
PEMICU = ["Rejection close", "Sentuh saja"]
KELUAR = ["TP", "SL", "Time exit", "BE", "Manual"]
YATDK = ["Ya", "Tidak"]

# (kolom, judul, lebar, pilihan dropdown / None)
COLS = [
    ("A", "No", 5, None),
    ("B", "Tanggal", 11, None),
    ("C", "Jam WIB", 8, None),
    ("D", "Pair", 9, PAIRS),
    ("E", "Arah", 7, ["BUY", "SELL"]),
    ("F", "Setup", 18, SETUP),
    ("G", "Bias M15", 10, BIAS),
    ("H", "Level VP dekat OB", 12, LEVEL),
    ("I", "Pemicu", 15, PEMICU),
    ("J", "Entry", 10, None),
    ("K", "SL", 10, None),
    ("L", "TP rencana", 10, None),
    ("M", "Exit", 10, None),
    ("N", "Lot", 6, None),
    ("O", "Profit $ (MT5)", 11, None),
    ("P", "R rencana", 9, None),
    ("Q", "R hasil", 9, None),
    ("R", "Keluar karena", 12, KELUAR),
    ("S", "Ikut aturan?", 10, YATDK),
    ("T", "Catatan", 40, None),
]

# Kelompok yang dibandingkan: (label, kolom kriteria, nilai)
GROUPS = (
    [("Semua trade", None, None)]
    + [(f"Setup {s}", "F", s) for s in SETUP]
    + [(f"Bias M15 {b.lower()}", "G", b) for b in BIAS]
    + [(f"Pemicu: {p.lower()}", "I", p) for p in PEMICU]
    + [(f"Ikut aturan: {y}", "S", y) for y in YATDK]
    + [(f"Level VP: {lv}", "H", lv) for lv in LEVEL]
    + [(f"Pair: {pr}", "D", pr) for pr in PAIRS]
)

INK = "1F2937"
GREY = "F3F4F6"
WIN = "D1FAE5"
LOSS = "FEE2E2"
INPUT = "FEF3C7"
_t = Side(style="thin", color="D1D5DB")
BOX = Border(left=_t, right=_t, top=_t, bottom=_t)


def fill(c):
    return PatternFill("solid", fgColor=c)


def warnai_untung_rugi(ws, col, r1, r2):
    """Hijau kalau > 0, merah kalau < 0. ISNUMBER wajib: di Excel teks "" dianggap > 0."""
    rng, c = f"{col}{r1}:{col}{r2}", f"{col}{r1}"
    ws.conditional_formatting.add(rng, FormulaRule(formula=[f"AND(ISNUMBER({c}),{c}>0)"], fill=fill(WIN)))
    ws.conditional_formatting.add(rng, FormulaRule(formula=[f"AND(ISNUMBER({c}),{c}<0)"], fill=fill(LOSS)))


def hdr(ws, cell, text):
    c = ws[cell]
    c.value = text
    c.font = Font(bold=True, color="FFFFFF", size=10)
    c.fill = fill(INK)
    c.alignment = Alignment(horizontal="center", vertical="center", wrap_text=True)
    c.border = BOX


# --------------------------------------------------------------------------- build
def bikin_panduan(wb):
    ws = wb.active
    ws.title = P
    ws.column_dimensions["A"].width = 110
    baris = [
        ("Jurnal Setup Order Block + Volume Profile", True),
        ("", False),
        ("ATURAN MAIN (isi kolom 'Ikut aturan?' = Tidak kalau ada yang dilanggar)", True),
        ("1. Sebelum sesi: catat arah M15 + level M15 terdekat. Tandai pPOC/pVAH/pVAL dan POC/VAH/VAL.", False),
        ("2. Setup: harga sampai di Order Block M1 yang DEKAT level VP "
         "(buy: OB Below dekat VAL/pVAL, sell: OB Upper dekat VAH/pVAH).", False),
        ("3. Pemicu: candle M1 CLOSE keluar lagi dari OB (rejection). Sentuhan saja belum cukup.", False),
        ("4. SL: di luar sisi jauh OB (OB paling luar kalau bertumpuk) + buffer kecil.", False),
        ("5. TP: level VP berikutnya (mis. VAL -> POC). Kalau < 1,5R, skip.", False),
        ("6. Tidak bereaksi dalam 5 candle M1 -> keluar (Time exit). SL tidak digeser menjauh.", False),
        ("7. Batas rugi per malam (mis. 3x SL) -> berhenti. Tulis angkanya di sheet Harian.", False),
        ("", False),
        ("CARA ISI", True),
        ("• Satu baris = satu trade. Pilih dari dropdown untuk Pair, Arah, Setup, Bias M15, Level VP, "
         "Pemicu, Keluar karena, Ikut aturan.", False),
        ("• Setup A = pullback ke OB SEARAH bias. Setup B = counter, dari luar Value Area balik ke dalam VA.", False),
        ("• Entry/SL/Exit pakai harga dari riwayat MT5. R rencana & R hasil terhitung otomatis.", False),
        ("• Tanggal = tanggal MALAM MULAI trading. Trade lewat tengah malam tetap pakai tanggal itu, "
         "supaya satu malam tidak terpecah jadi dua hari.", False),
        ("• Profit $ diisi angka bersih dari MT5 (profit + komisi + swap). Rugi ditulis minus.", False),
        ("• Isi juga trade yang TIDAK ikut aturan (impulsif) — justru itu yang paling penting dibandingkan.", False),
        ("", False),
        ("CARA BACA", True),
        ("• Ukur dalam R, bukan dolar: +1R = untung sebesar risiko, -1R = kena SL penuh.", False),
        (f"• Sheet Harian: profit per hari dibanding target (awal ${TARGET_HARIAN}), rekap bulanan, "
         "dan penurunan dari puncak. Ubah target & batas rugi di sel kuning.", False),
        ("• 'Rata-rata tanpa hari terbaik' jauh di bawah rata-rata biasa = hasilnya ditopang satu hari "
         "besar, belum konsisten.", False),
        ("• Target harian itu alat ukur, bukan alasan memaksa entry. Tidak ada setup = tidak trading.", False),
        ("• Sheet Ringkasan: jumlah trade, winrate, rata-rata R per kelompok.", False),
        ("• Jangan simpulkan apa pun sebelum satu kelompok punya minimal 30 trade.", False),
        ("• Untuk kepastian statistik jalankan:  venv/bin/python jurnal_setup.py analisa", False),
        ("  Kelompok dianggap terbukti hanya kalau CI95 rata-rata R seluruhnya di atas 0.", False),
    ]
    for i, (teks, tebal) in enumerate(baris, start=1):
        c = ws.cell(row=i, column=1, value=teks)
        c.font = Font(bold=tebal, size=14 if i == 1 else 11, color=INK)
        c.alignment = Alignment(wrap_text=True, vertical="top")


def bikin_trades(wb):
    ws = wb.create_sheet(T)
    ws["A1"].value = "📒 Trades — satu baris per trade (kolom abu-abu terisi otomatis)"
    ws["A1"].font = Font(bold=True, size=13, color=INK)

    for col, judul, lebar, pilihan in COLS:
        hdr(ws, f"{col}2", judul)
        ws.column_dimensions[col].width = lebar
        if pilihan:
            dv = DataValidation(type="list", formula1='"' + ",".join(pilihan) + '"', allow_blank=True)
            dv.error = "Pilih dari daftar"
            dv.errorTitle = judul
            ws.add_data_validation(dv)
            dv.add(f"{col}{FIRST}:{col}{LAST}")
    # Tanggal harus tanggal asli (bukan teks), kalau tidak sheet Harian tidak bisa menghitung.
    dt = DataValidation(type="date", operator="greaterThan", formula1="43831", allow_blank=True)
    dt.error = "Isi tanggal yang benar, mis. 2026-12-16"
    dt.errorTitle = "Tanggal"
    ws.add_data_validation(dt)
    dt.add(f"B{FIRST}:B{LAST}")
    ws.row_dimensions[2].height = 30
    ws.freeze_panes = f"C{FIRST}"

    for r in range(FIRST, LAST + 1):
        ws[f"A{r}"] = f'=IF(B{r}="","",ROW()-{FIRST - 1})'
        kosong = f'OR(E{r}="",J{r}="",K{r}="",{{}}{r}="")'
        ws[f"P{r}"] = (f'=IF({kosong.format("L")},"",IFERROR(IF(E{r}="SELL",'
                       f'(J{r}-L{r})/(K{r}-J{r}),(L{r}-J{r})/(J{r}-K{r})),""))')
        ws[f"Q{r}"] = (f'=IF({kosong.format("M")},"",IFERROR(IF(E{r}="SELL",'
                       f'(J{r}-M{r})/(K{r}-J{r}),(M{r}-J{r})/(J{r}-K{r})),""))')
        for col in "APQ":
            ws[f"{col}{r}"].fill = fill(GREY)
        ws[f"B{r}"].number_format = "yyyy-mm-dd"
        ws[f"P{r}"].number_format = "0.00"
        ws[f"Q{r}"].number_format = "0.00"
        ws[f"O{r}"].number_format = "#,##0.00"

    warnai_untung_rugi(ws, "O", FIRST, LAST)
    warnai_untung_rugi(ws, "Q", FIRST, LAST)


def bikin_harian(wb):
    ws = wb.create_sheet(H)
    ws["A1"].value = "📅 Harian — terisi sendiri dari sheet Trades. Yang diisi manual hanya sel kuning."
    ws["A1"].font = Font(bold=True, size=13, color=INK)

    def tr(c):
        return f"{qT}!${c}${FIRST}:${c}${LAST}"

    def hr(c):
        return f"${c}${HFIRST}:${c}${HLAST}"

    num = '">-1E+30"'
    target, batas = "$M$3", "$M$4"

    # --- tabel per hari (A:J)
    judul = [("A", "Tanggal", 12), ("B", "Trade", 7), ("C", "Menang", 8), ("D", "Winrate", 9),
             ("E", "Total R", 9), ("F", "Profit $", 11), ("G", "Langgar aturan", 10),
             ("H", "Status", 14), ("I", "Kumulatif $", 12), ("J", "Turun dari puncak $", 13)]
    for col, j, w in judul:
        hdr(ws, f"{col}2", j)
        ws.column_dimensions[col].width = w
    ws.row_dimensions[2].height = 30

    for r in range(HFIRST, HLAST + 1):
        if r == HFIRST:
            ws[f"A{r}"] = f'=IF(COUNT({tr("B")})=0,"",MIN({tr("B")}))'
        else:  # tanggal berikutnya yang lebih besar dari baris di atasnya
            a = f"A{r - 1}"
            ws[f"A{r}"] = (f'=IF({a}="","",IF(COUNTIF({tr("B")},">"&{a})=0,"",'
                           f'SMALL({tr("B")},COUNTIF({tr("B")},"<="&{a})+1)))')
        hari = f'{tr("B")},$A{r}'
        isi = f'COUNTIFS({hari},{tr("O")},{num})'  # trade yang Profit $-nya sudah diisi
        rumus = {
            "B": f"COUNTIFS({hari})",
            "C": f'COUNTIFS({hari},{tr("O")},">0")',
            "D": f'IF({isi}=0,"",C{r}/{isi})',
            "E": f'SUMIFS({tr("Q")},{hari})',
            "F": f'SUMIFS({tr("O")},{hari})',
            "G": f'COUNTIFS({hari},{tr("S")},"Tidak")',
            "H": (f'IF({isi}<B{r},"Lengkapi $",IF(F{r}>={target},"Kena target",'
                  f'IF(F{r}<=-{batas},"Batas rugi",IF(F{r}>0,"Hijau",IF(F{r}<0,"Merah","Impas")))))'),
            "I": f"SUM(F${HFIRST}:F{r})",
            "J": f"I{r}-MAX(0,I${HFIRST}:I{r})",
        }
        for col, f in rumus.items():
            ws[f"{col}{r}"] = f'=IF($A{r}="","",{f})'
        ws[f"A{r}"].number_format = "yyyy-mm-dd"
        ws[f"D{r}"].number_format = "0.0%"
        ws[f"E{r}"].number_format = "0.00"
        for col in "FIJ":
            ws[f"{col}{r}"].number_format = "#,##0.00"
    warnai_untung_rugi(ws, "F", HFIRST, HLAST)

    # --- target + statistik (L:M)
    for col, w in (("K", 3), ("L", 30), ("M", 12), ("N", 12), ("O", 12), ("P", 12), ("Q", 14)):
        ws.column_dimensions[col].width = w
    hdr(ws, "L2", "Target & statistik")
    hdr(ws, "M2", "Nilai")
    for r, label, nilai in ((3, "Target $ per hari", TARGET_HARIAN), (4, "Batas rugi $ per hari", BATAS_RUGI)):
        ws[f"L{r}"] = label
        ws[f"M{r}"] = nilai
        ws[f"M{r}"].fill = fill(INPUT)
        ws[f"M{r}"].number_format = "#,##0.00"
    uang, persen = "#,##0.00", "0.0%"
    statistik = [
        ("Hari trading", f'=COUNT({hr("A")})', "0"),
        ("Total profit $", f'=SUM({hr("F")})', uang),
        ("Rata-rata $ per hari", '=IF(M6=0,"",M7/M6)', uang),
        ("Hari hijau", f'=IF(M6=0,"",COUNTIF({hr("F")},">0")/M6)', persen),
        ("Hari kena target", f'=IF(M6=0,"",COUNTIF({hr("F")},">="&{target})/M6)', persen),
        ("Hari terbaik $", f'=IF(M6=0,"",MAX({hr("F")}))', uang),
        ("Hari terburuk $", f'=IF(M6=0,"",MIN({hr("F")}))', uang),
        ("Rata-rata tanpa hari terbaik $", '=IF(M6<2,"",(M7-M11)/(M6-1))', uang),
        ("Turun terdalam dari puncak $", f'=IF(M6=0,"",MIN({hr("J")}))', uang),
    ]
    for r, (label, f, fmt) in enumerate(statistik, start=6):  # M6..M14, dipakai rumus di atas
        ws[f"L{r}"] = label
        ws[f"M{r}"] = f
        ws[f"M{r}"].number_format = fmt

    # --- rekap bulanan (L:Q), 24 bulan
    for col, j in zip("LMNOPQ", ("Bulan", "Hari trading", "Hari hijau", "Kena target", "Total $", "Rata-rata $/hari")):
        hdr(ws, f"{col}17", j)
    for r in range(18, 42):
        if r == 18:
            ws[f"L{r}"] = f'=IF(M6=0,"",DATE(YEAR(MIN({hr("A")})),MONTH(MIN({hr("A")})),1))'
        else:
            a = f"L{r - 1}"
            ws[f"L{r}"] = f'=IF({a}="","",IF(EDATE({a},1)>MAX({hr("A")}),"",EDATE({a},1)))'
        bulan = f'{hr("A")},">="&$L{r},{hr("A")},"<"&EDATE($L{r},1)'
        rumus = {
            "M": f"COUNTIFS({bulan})",
            "N": f'COUNTIFS({bulan},{hr("F")},">0")',
            "O": f'COUNTIFS({bulan},{hr("F")},">="&{target})',
            "P": f'SUMIFS({hr("F")},{bulan})',
            "Q": f'IF(M{r}=0,"",P{r}/M{r})',
        }
        for col, f in rumus.items():
            ws[f"{col}{r}"] = f'=IF($L{r}="","",{f})'
        ws[f"L{r}"].number_format = "mmm yyyy"
        ws[f"L{r}"].alignment = Alignment(horizontal="left")
        ws[f"P{r}"].number_format = uang
        ws[f"Q{r}"].number_format = uang
    warnai_untung_rugi(ws, "P", 18, 41)
    ws.freeze_panes = f"B{HFIRST}"


def bikin_ringkasan(wb):
    ws = wb.create_sheet(RS)
    ws["A1"].value = "📊 Ringkasan per kelompok (R hasil). Minimal 30 trade sebelum menyimpulkan."
    ws["A1"].font = Font(bold=True, size=13, color=INK)
    judul = ["Kelompok", "Trade", "Winrate", "Rata-rata R", "Total R", "Total $", "Status"]
    lebar = [28, 8, 9, 11, 9, 11, 26]
    for i, (j, w) in enumerate(zip(judul, lebar)):
        col = "ABCDEFG"[i]
        hdr(ws, f"{col}2", j)
        ws.column_dimensions[col].width = w

    def rng(c):
        return f"{qT}!${c}${FIRST}:${c}${LAST}"

    num = '">-1E+30"'  # hanya sel berisi angka (sel "" dari rumus tidak terhitung)
    for k, (label, col, val) in enumerate(GROUPS):
        r = 3 + k
        crit = f',{rng(col)},"{val}"' if col else ""
        ws[f"A{r}"] = label
        ws[f"B{r}"] = f"=COUNTIFS({rng('Q')},{num}{crit})"
        ws[f"C{r}"] = f'=IF(B{r}=0,"",COUNTIFS({rng("Q")},">0"{crit})/B{r})'
        ws[f"D{r}"] = f'=IF(B{r}=0,"",AVERAGEIFS({rng("Q")},{rng("Q")},{num}{crit}))'
        ws[f"E{r}"] = f"=SUMIFS({rng('Q')},{rng('Q')},{num}{crit})"
        ws[f"F{r}"] = f"=SUMIFS({rng('O')},{rng('Q')},{num}{crit})"
        ws[f"G{r}"] = f'=IF(B{r}=0,"",IF(B{r}<30,"Belum cukup (min 30)","Cek CI: jurnal_setup.py analisa"))'
        ws[f"C{r}"].number_format = "0.0%"
        ws[f"D{r}"].number_format = "0.00"
        ws[f"E{r}"].number_format = "0.00"
        ws[f"F{r}"].number_format = "#,##0.00"
        if label == "Semua trade":
            for c in "ABCDEFG":
                ws[f"{c}{r}"].font = Font(bold=True)
    ws.freeze_panes = "B3"


def build():
    if os.path.exists(OUT):
        sys.exit(f"Sudah ada: {OUT}\nTidak ditimpa. Hapus/rename dulu kalau memang mau bikin ulang.")
    wb = Workbook()
    bikin_panduan(wb)
    bikin_trades(wb)
    bikin_harian(wb)
    bikin_ringkasan(wb)
    wb.save(OUT)
    print(f"OK: {OUT}")


# --------------------------------------------------------------------------- analisa
def angka(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool)


def baca():
    if not os.path.exists(OUT):
        sys.exit(f"Belum ada {OUT}. Jalankan dulu: venv/bin/python jurnal_setup.py build")
    ws = load_workbook(OUT)[T]
    trades = []
    for r in range(FIRST, LAST + 1):
        v = {c: ws[f"{c}{r}"].value for c in "DEFGHIJKMOS"}
        entry, sl, ext = v["J"], v["K"], v["M"]
        if not (angka(entry) and angka(sl) and angka(ext)):
            continue
        arah = str(v["E"] or "").strip().upper()
        if arah not in ("BUY", "SELL"):
            print(f"  ! baris {r}: Arah kosong/salah, dilewati")
            continue
        risk = (entry - sl) if arah == "BUY" else (sl - entry)
        if risk <= 0:
            print(f"  ! baris {r}: SL di sisi yang salah untuk {arah}, dilewati")
            continue
        gerak = (ext - entry) if arah == "BUY" else (entry - ext)
        trades.append({"D": v["D"], "F": v["F"], "G": v["G"], "H": v["H"],
                       "I": v["I"], "S": v["S"], "r": gerak / risk})
    return trades


def ci95(x, n_boot=10000, seed=1):
    rng = np.random.default_rng(seed)
    idx = rng.integers(0, len(x), size=(n_boot, len(x)))
    lo, hi = np.percentile(x[idx].mean(axis=1), [2.5, 97.5])
    return lo, hi


def analisa():
    trades = baca()
    if not trades:
        sys.exit("Belum ada trade lengkap (butuh Arah, Entry, SL, Exit).")
    print(f"\nJurnal setup OB + VP — {len(trades)} trade lengkap\n")
    print(f"{'Kelompok':<28}{'n':>5}{'Win%':>8}{'E[R]':>8}{'CI95 E[R]':>20}{'Total R':>9}  Status")
    print("-" * 100)
    for label, col, val in GROUPS:
        x = np.array([t["r"] for t in trades if col is None or t[col] == val], dtype=float)
        if len(x) == 0:
            continue
        wr = (x > 0).mean() * 100
        er = x.mean()
        if len(x) >= 2:
            lo, hi = ci95(x)
            ci = f"[{lo:+.2f}, {hi:+.2f}]"
        else:
            lo = hi = float("nan")
            ci = "-"
        if len(x) < 30:
            status = "data kurang (<30)"
        elif lo > 0:
            status = "POSITIF (CI di atas 0)"
        elif hi < 0:
            status = "NEGATIF (CI di bawah 0)"
        else:
            status = "belum terbukti (CI memuat 0)"
        print(f"{label:<28}{len(x):>5}{wr:>7.1f}%{er:>+8.2f}{ci:>20}{x.sum():>+9.2f}  {status}")
    print("\nCatatan:")
    print("- E[R] = rata-rata R per trade. > 0 setelah biaya = setup menghasilkan.")
    print(f"- Ada {len(GROUPS)} kelompok: kalau hanya 1 yang 'POSITIF' tipis, bisa kebetulan.")
    print("  Percaya kalau positif konsisten di dua paruh waktu (mis. bulan 1 vs bulan 2).")
    print("- Komisi broker (kalau ada) belum masuk R; spread sudah (harga dari MT5).\n")


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "build":
        build()
    elif cmd == "analisa":
        analisa()
    else:
        print(__doc__)
