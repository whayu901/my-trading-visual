#!/usr/bin/env python3
"""
Analisa sinyal ◆ SR Fast per kelompok (versi indikator sekarang: ◆ palsu saat level baru disaring).

Ukuran utama = "akurasi arah": dari open bar setelah ◆, mana yang kena duluan,
+1 ATR14 searah sinyal atau −1 ATR14 melawan (RR 1:1, biaya $0.30). Tebakan acak ≈ 50%.
Baseline tiap sinyal = winrate entry acak di SEMUA bar dengan arah dan sesi yang sama
(menghapus efek tren periode dan efek jam).

Pakai: venv/bin/python analisa_indikator.py [csv] [--out folder]
"""
import argparse
import json
import os

import numpy as np
import pandas as pd

import backtest_playbook as bp

COST = 0.30
K = [0.5, 1.0, 2.0]          # barrier simetris dalam ATR
MAXB = 48
WARM = 660


def wilson(k, n, z=1.96):
    if n == 0:
        return [None, None]
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * np.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return [float(c - h), float(c + h)]


def session(hour_utc):
    # WIB = UTC+7
    if 0 <= hour_utc < 7:
        return "Asia (07–14 WIB)"
    if 7 <= hour_utc < 12:
        return "London (14–19 WIB)"
    if 12 <= hour_utc < 18:
        return "New York (19–01 WIB)"
    return "Larut (01–07 WIB)"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("csv", nargs="?", default="data/historical_data.csv")
    ap.add_argument("--out", default="backtest_results/analisa")
    ap.add_argument("--trades", default="backtest_results/playbook_fix/trades_2.csv", help="trades setting sekarang untuk kurva ekuitas")
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)

    df = bp.load(args.csv)
    sig, A = bp.build_signals(df)
    o, h, l, c, atr = A["o"], A["h"], A["l"], A["c"], A["atr14"]
    n = len(df)
    hours = df["time"].dt.hour.values
    sess_bar = np.array([session(x) for x in hours])

    def barrier(t, side, k):
        e = t + 1
        if e >= n - 1 or np.isnan(atr[t]):
            return None
        d = k * atr[t]
        if side == "buy":
            entry = o[e] + COST
            tp, sl = entry + d, entry - d
        else:
            entry = o[e]
            tp, sl = entry - d, entry + d
        for j in range(e, min(n, e + MAXB)):
            if side == "buy":
                if l[j] <= sl:
                    return 0
                if h[j] >= tp:
                    return 1
            else:
                if h[j] + COST >= sl:
                    return 0
                if l[j] + COST <= tp:
                    return 1
        return None

    # ---- baseline: semua bar, tiap arah, tiap sesi
    elig = np.arange(WARM, n - MAXB - 2)
    base = {}
    for k in K:
        for side in ("buy", "sell"):
            res = np.array([barrier(t, side, k) for t in elig], dtype=object)
            for s_ in np.unique(sess_bar[elig]):
                m = (sess_bar[elig] == s_) & (res != None)  # noqa: E711
                base[(k, side, s_)] = float(np.mean(res[m].astype(float)))
            m = res != None  # noqa: E711
            base[(k, side, "all")] = float(np.mean(res[m].astype(float)))

    s = sig[sig.ema_ok & (sig.t >= WARM) & (sig.age > 0)].copy().reset_index(drop=True)
    s["sess"] = [sess_bar[t] for t in s.t]
    for k in K:
        s[f"w{k}"] = [barrier(int(t), sd, k) for t, sd in zip(s.t, s.side)]
        s[f"b{k}"] = [base[(k, sd, ss)] for sd, ss in zip(s.side, s.sess)]
    # hasil aturan playbook per sinyal (SL zona + buffer, TP 2R)
    zr = []
    for _, x in s.iterrows():
        a = atr[x.t]
        buf = bp.BUF_ATR * a
        if x.side == "buy":
            sl = min(x.zlo, x.ob_lo if x.ob else x.zlo, x.sweep_ext if x.sweep else x.zlo) - buf
        else:
            sl = max(x.zhi, x.ob_hi if x.ob else x.zhi, x.sweep_ext if x.sweep else x.zhi) + buf
        r = bp.simulate(df, A, int(x.t), x.side, sl_price=sl)
        zr.append(r["r"] if r else np.nan)
    s["zone_r"] = zr

    def grp(name, m):
        d = s[m]
        out = dict(name=name, n_sig=int(len(d)))
        for k in K:
            w = d[f"w{k}"].dropna().astype(float)
            b = d.loc[w.index, f"b{k}"]
            out[f"k{k}"] = dict(n=int(len(w)), wr=float(w.mean()) if len(w) else None,
                                ci=wilson(int(w.sum()), len(w)), base=float(b.mean()) if len(b) else None)
        zr_ = d["zone_r"].dropna()
        out["zone_er"] = float(zr_.mean()) if len(zr_) else None
        out["zone_wr"] = float((zr_ > 0).mean()) if len(zr_) else None
        return out

    groups = {
        "arah": [grp("Semua ◆", s.index == s.index), grp("◆ BUY", s.side == "buy"), grp("◆ SELL", s.side == "sell")],
        "jenis": [grp("BUY · pantulan support", (s.side == "buy") & (s.kind == "touch")),
                  grp("BUY · retest RBS", (s.side == "buy") & (s.kind == "flip")),
                  grp("SELL · penolakan resistance", (s.side == "sell") & (s.kind == "touch")),
                  grp("SELL · retest SBR", (s.side == "sell") & (s.kind == "flip"))],
        "bias": [grp("Searah EMA200 M5", s.bias_tf), grp("Melawan EMA200 M5", ~s.bias_tf),
                 grp("Searah EMA200 M15", s.bias_m15), grp("Melawan EMA200 M15", ~s.bias_m15)],
        "confluence": [grp("Di dalam Order Block", s.ob), grp("Tanpa Order Block", ~s.ob),
                       grp("Dekat level SVP", s.svp), grp("Jauh dari level SVP", ~s.svp),
                       grp("Setelah sweep liquidity", s.sweep), grp("Tanpa sweep", ~s.sweep)],
        "nilai": [grp("Nilai B", s.grade == "B"), grp("Nilai A", s.grade == "A"), grp("Nilai A+", s.grade == "A+")],
        "sentuhan": [grp("Sentuhan ke-1", s.touch == 1), grp("Sentuhan ke-2", s.touch == 2), grp("Sentuhan ke-3+", s.touch >= 3)],
        "sesi": [grp(x, s.sess == x) for x in ["Asia (07–14 WIB)", "London (14–19 WIB)", "New York (19–01 WIB)", "Larut (01–07 WIB)"]],
    }
    wk = s.copy()
    wk["week"] = df["time"].iloc[wk.t].dt.to_period("W-SUN").astype(str).values
    wk["month"] = df["time"].iloc[wk.t].dt.strftime("%Y-%m").values
    groups["bulan"] = [grp("Bulan " + m, wk.month == m) for m in sorted(wk.month.unique())]
    groups["minggu"] = [grp("Minggu " + str(i + 1) + " (" + w.split("/")[0][5:] + ")", wk.week == w) for i, w in enumerate(sorted(wk.week.unique()))]

    # ---- jalur harga rata-rata setelah ◆ (dalam ATR, searah sinyal), vs acak
    H = 24
    def path(ts, sides):
        P = []
        for t, sd in zip(ts, sides):
            e = t + 1
            if e + H >= n or np.isnan(atr[t]):
                continue
            seg = (c[e:e + H + 1] - o[e]) / atr[t]
            P.append(seg if sd == "buy" else -seg)
        return np.array(P)
    paths = {}
    for side in ("buy", "sell"):
        d = s[s.side == side]
        P = path(d.t.values, d.side.values)
        R = path(elig[::3], [side] * len(elig[::3]))
        paths[side] = dict(sig=P.mean(axis=0).tolist(), sig_se=(P.std(axis=0) / np.sqrt(len(P))).tolist(),
                           rnd=R.mean(axis=0).tolist(), n=int(len(P)))

    # ---- MFE / MAE 1 jam pertama
    mfe, mae = [], []
    for t, sd in zip(s.t, s.side):
        e = t + 1
        if e + 12 >= n:
            continue
        if sd == "buy":
            mfe.append((h[e:e + 12].max() - o[e]) / atr[t]); mae.append((o[e] - l[e:e + 12].min()) / atr[t])
        else:
            mfe.append((o[e] - l[e:e + 12].min()) / atr[t]); mae.append((h[e:e + 12].max() - o[e]) / atr[t])

    # ---- kurva ekuitas (setting sekarang) dari hasil backtest
    eq = None
    p = args.trades
    if os.path.exists(p):
        tr = pd.read_csv(p)
        eq = dict(time=tr.time.str[:16].tolist(), cum=tr.r.cumsum().round(3).tolist(), side=tr.side.tolist())

    out = dict(file=os.path.basename(args.csv), start=str(df.time.iloc[WARM])[:10], end=str(df.time.iloc[-1])[:10],
               n_sig=int(len(s)), drift=float(c[-1] / c[WARM] - 1),
               base_all={f"{k}": {sd: base[(k, sd, 'all')] for sd in ('buy', 'sell')} for k in K},
               groups=groups, paths=paths,
               mfe_med=float(np.median(mfe)), mae_med=float(np.median(mae)),
               mfe_gt_mae=float(np.mean(np.array(mfe) > np.array(mae))),
               equity=eq)
    with open(os.path.join(args.out, "analysis.json"), "w") as f:
        json.dump(out, f, ensure_ascii=False, default=float)
    for g, rows in groups.items():
        print("==", g)
        for r_ in rows:
            k1 = r_["k1.0"]
            print(f"  {r_['name']:32s} n={k1['n']:3d}  WR1ATR={k1['wr'] if k1['wr'] is None else round(k1['wr']*100,1)}  "
                  f"base={round(k1['base']*100,1) if k1['base'] else None}  CI={[round(x*100) if x else None for x in k1['ci']]}  zoneE[R]={r_['zone_er'] and round(r_['zone_er'],2)}")
    print("MFE med", out["mfe_med"], "MAE med", out["mae_med"], "MFE>MAE", out["mfe_gt_mae"])
    print("base all", out["base_all"])


if __name__ == "__main__":
    main()
