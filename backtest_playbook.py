#!/usr/bin/env python3
"""
Backtest playbook SR Fast + Order Block (supportAndResistance.pine) di data bar MT5.

Logika sinyal di-port 1:1 dari Pine (setting AUTO M5, XAU):
  - Box S/R: pivot CLOSE lookback 8, filter volume delta (vol_len 2), lebar ATR(200) x 1.0 x 1.2 (gold)
  - ◆ support/resistance hold, ◆ retest RBS/SBR, state flip res_is_sup / sup_is_res
  - Filter bias EMA200 (TF chart atau M15 non-repaint)
  - Order Block LuxAlgo (volume pivot 5, mitigasi Wick, 3 OB terbaru per sisi)
  - Liquidity swing (pivot high/low 12, garis "crossed" saat CLOSE tembus)
Tambahan (pendekatan, bukan port): profil volume harian UTC untuk POC/VAH/VAL.

Eksekusi: entry di OPEN bar berikutnya, harga bid MT5 + spread asli per bar.
SL di luar zona + 0.25 x ATR14, TP = 2R, time stop 48 bar (4 jam). Satu posisi sekaligus per arm.
Pembanding: entry ACAK dengan jumlah trade, bauran arah, jarak SL (dalam ATR), RR, time stop
dan sesi yang sama (matched-n).

Pakai:  venv/bin/python backtest_playbook.py <file.csv> [--out folder]
"""
import argparse
import json
import math
import os

import numpy as np
import pandas as pd

LOOKBACK = 8          # SR Fast auto M5
VOL_LEN = 2
BOX_W = 1.0 * 1.2     # x1.2 karena XAU
OB_LEN = 5
OB_SHOW = 3
LIQ_LEN = 12          # Liquidity auto M5
BUF_ATR = 0.25        # buffer SL di luar zona
RR = 2.0
MAX_HOLD = 48         # bar M5 = 4 jam
SVP_NEAR_ATR = 0.25   # level SVP dianggap "di zona" kalau dalam 0.25 ATR dari tepi zona
DEFAULT_COST = 0.30   # dipakai hanya kalau CSV tidak punya kolom spread
RNG = np.random.default_rng(20261130)


# ---------------------------------------------------------------- data
def ticks_to_m5(path, out_path, chunk=4_000_000):
    """Export tick MT5 (<DATE> <TIME> <BID> <ASK> ...) -> bar M5 bid + spread rata-rata (ask-bid).
    Waktu tick = waktu server Exness (UTC+0)."""
    parts = []
    last_bid = last_ask = np.nan
    reader = pd.read_csv(path, sep="\t", usecols=[0, 1, 2, 3], names=["d", "t", "bid", "ask"],
                         header=0, chunksize=chunk, dtype={"d": str, "t": str})
    for k, ch in enumerate(reader):
        # tick yang hanya mengubah salah satu sisi: isi dari tick sebelumnya
        if np.isnan(ch["bid"].iloc[0]):
            ch.iloc[0, 2] = last_bid
        if np.isnan(ch["ask"].iloc[0]):
            ch.iloc[0, 3] = last_ask
        ch[["bid", "ask"]] = ch[["bid", "ask"]].ffill()
        last_bid, last_ask = ch["bid"].iloc[-1], ch["ask"].iloc[-1]
        ch = ch.dropna(subset=["bid", "ask"])
        ts = pd.to_datetime(ch["d"] + " " + ch["t"].str.slice(0, 8), format="%Y.%m.%d %H:%M:%S", utc=True)
        g = pd.DataFrame({"b": ts.dt.floor("5min").values, "bid": ch["bid"].values,
                          "sp": (ch["ask"] - ch["bid"]).values})
        a = g.groupby("b", sort=True).agg(open=("bid", "first"), high=("bid", "max"), low=("bid", "min"),
                                         close=("bid", "last"), n=("bid", "size"), ssum=("sp", "sum"))
        parts.append(a)
        print(f"  chunk {k + 1}: s/d {a.index[-1]}", flush=True)
    a = pd.concat(parts)
    a = a.groupby(level=0, sort=True).agg(open=("open", "first"), high=("high", "max"), low=("low", "min"),
                                          close=("close", "last"), n=("n", "sum"), ssum=("ssum", "sum"))
    out = pd.DataFrame({
        "time_server": a.index.strftime("%Y.%m.%d %H:%M"),
        "unix_utc": ((pd.DatetimeIndex(a.index).tz_localize(None) - pd.Timestamp("1970-01-01")) // pd.Timedelta("1s")).astype("int64"),
        "open": a["open"].round(3), "high": a["high"].round(3), "low": a["low"].round(3), "close": a["close"].round(3),
        "tick_volume": a["n"].astype("int64"), "spread_price": (a["ssum"] / a["n"]).round(3),
    })
    out.to_csv(out_path, index=False)
    return out_path


def load(path):
    with open(path, "r", errors="ignore") as f:
        first = f.readline()
    if first.startswith("<DATE>"):
        cache = os.path.splitext(path)[0] + "_M5.csv"
        if not os.path.exists(cache) or os.path.getmtime(cache) < os.path.getmtime(path):
            print("Konversi tick -> M5:", path)
            ticks_to_m5(path, cache)
        path = cache
    df = pd.read_csv(path)
    if "unix_utc" in df.columns:
        df["time"] = pd.to_datetime(df["unix_utc"], unit="s", utc=True)
        df = df.rename(columns={"tick_volume": "volume"})
    else:
        df["time"] = pd.to_datetime(df["timestamp"], utc=True)
    if "spread_price" not in df.columns:
        df["spread_price"] = np.nan
    df = df[["time", "open", "high", "low", "close", "volume", "spread_price"]]
    df = df.sort_values("time").drop_duplicates("time").reset_index(drop=True)
    return df


def rma(x, n):
    out = np.full(len(x), np.nan)
    if len(x) < n:
        return out
    out[n - 1] = np.nanmean(x[:n])
    a = 1.0 / n
    for i in range(n, len(x)):
        out[i] = a * x[i] + (1 - a) * out[i - 1]
    return out


def ema(x, n):
    out = np.full(len(x), np.nan)
    if len(x) < n:
        return out
    out[n - 1] = np.mean(x[:n])
    a = 2.0 / (n + 1)
    for i in range(n, len(x)):
        out[i] = a * x[i] + (1 - a) * out[i - 1]
    return out


def atr(h, l, c, n):
    pc = np.r_[np.nan, c[:-1]]
    tr = np.nanmax(np.vstack([h - l, np.abs(h - pc), np.abs(l - pc)]), axis=0)
    tr[0] = h[0] - l[0]
    return rma(tr, n)


def pivots(x, left, right, high=True):
    """Nilai pivot terkonfirmasi di bar t untuk pusat t-right (gaya ta.pivothigh/low)."""
    n = len(x)
    out = np.full(n, np.nan)
    for t in range(left + right, n):
        c = t - right
        v = x[c]
        lw = x[c - left:c]
        rw = x[c + 1:t + 1]
        if high:
            ok = np.all(v >= lw) and np.all(v > rw)
        else:
            ok = np.all(v <= lw) and np.all(v < rw)
        if ok:
            out[t] = v
    return out


def m15_ema200(df):
    """EMA200 M15 non-repaint: nilai dari bar M15 yang SUDAH close (shift 1)."""
    s = df.set_index("time")["close"].resample("15min", label="left", closed="left").last().dropna()
    e = pd.Series(ema(s.values, 200), index=s.index).shift(1)
    bucket = df["time"].dt.floor("15min")
    return bucket.map(e).values.astype(float)


# ---------------------------------------------------------------- profil volume harian (SVP pendekatan)
def svp_levels(df, binsize=0.5):
    """Per bar: list level [POC,VAH,VAL] hari ini (developing s/d bar sebelumnya) + hari sebelumnya."""
    day = df["time"].dt.floor("D").values
    lo, hi, vol = df["low"].values, df["high"].values, df["volume"].values.astype(float)
    levels = [None] * len(df)
    prof = {}
    prev_final = []
    cur_day = None

    def va(p):
        if not p:
            return []
        keys = np.array(sorted(p))
        v = np.array([p[k] for k in keys])
        ip = int(np.argmax(v))
        tot, acc, a, b = v.sum(), v[ip], ip, ip
        while acc < 0.7 * tot and (a > 0 or b < len(v) - 1):
            up = v[b + 1] if b < len(v) - 1 else -1
            dn = v[a - 1] if a > 0 else -1
            if up >= dn:
                b += 1
                acc += up
            else:
                a -= 1
                acc += dn
        return [keys[ip] * binsize, keys[b] * binsize + binsize, keys[a] * binsize]

    for i in range(len(df)):
        if day[i] != cur_day:
            if cur_day is not None:
                prev_final = va(prof)
            prof, cur_day = {}, day[i]
        levels[i] = prev_final + va(prof)   # developing tanpa bar i (no lookahead)
        k0, k1 = int(math.floor(lo[i] / binsize)), int(math.floor(hi[i] / binsize))
        share = vol[i] / (k1 - k0 + 1)
        for k in range(k0, k1 + 1):
            prof[k] = prof.get(k, 0.0) + share
    return levels


# ---------------------------------------------------------------- sinyal
def build_signals(df):
    o, h, l, c = (df[k].values.astype(float) for k in ("open", "high", "low", "close"))
    v = df["volume"].values.astype(float)
    n = len(df)
    atr200 = atr(h, l, c, 200)
    atr14 = atr(h, l, c, 14)
    ema_tf = ema(c, 200)
    ema_m15 = m15_ema200(df)
    pl = pivots(c, LOOKBACK, LOOKBACK, high=False)
    ph = pivots(c, LOOKBACK, LOOKBACK, high=True)
    vph = pivots(v, OB_LEN, OB_LEN, high=True)
    liq_ph = pivots(h, LIQ_LEN, LIQ_LEN, high=True)
    liq_pl = pivots(l, LIQ_LEN, LIQ_LEN, high=False)
    svp = svp_levels(df)

    # delta volume ala upAndDownVolume()
    vol = np.zeros(n)
    is_buy = True
    for i in range(n):
        if c[i] > o[i]:
            is_buy = True
        elif c[i] < o[i]:
            is_buy = False
        vol[i] = v[i] if is_buy else -v[i]

    S = S1 = R = R1 = np.nan
    Sp = S1p = Rp = R1p = np.nan
    sup_is_res = res_is_sup = False
    sup_id = res_id = 0
    sup_t = res_t = -1
    touches = {}
    # OB
    ob_os = 0
    bull, bear = [], []       # [top, btm]
    # liquidity
    lq_lo = lq_hi = np.nan
    lq_lo_x = lq_hi_x = True
    sweep_lo = np.zeros(n, bool)
    sweep_hi = np.zeros(n, bool)

    sigs = []
    for t in range(n):
        # ---- S/R levels
        if t >= 1:
            vh = max(vol[t] / 2.5, vol[t - 1] / 2.5)
            vl = min(vol[t] / 2.5, vol[t - 1] / 2.5)
        else:
            vh = vl = vol[t] / 2.5
        w = atr200[t] * BOX_W
        if not np.isnan(pl[t]) and vol[t] > vh and not np.isnan(w):
            S, S1 = pl[t], pl[t] - w
            sup_id += 1
            sup_t = t
        if not np.isnan(ph[t]) and vol[t] < vl and not np.isnan(w):
            R, R1 = ph[t], ph[t] + w
            res_id += 1
            res_t = t

        def xover(a, a1, b, b1):
            return (not np.isnan(b)) and (not np.isnan(b1)) and a > b and a1 <= b1

        def xunder(a, a1, b, b1):
            return (not np.isnan(b)) and (not np.isnan(b1)) and a < b and a1 >= b1

        if t >= 1:
            brekout_res = xover(l[t], l[t - 1], R1, R1p)
            res_holds = xunder(h[t], h[t - 1], R, Rp)
            sup_holds = xover(l[t], l[t - 1], S, Sp)
            brekout_sup = xunder(h[t], h[t - 1], S1, S1p)
            if brekout_res:
                res_is_sup = True
            elif res_holds:
                res_is_sup = False
            if brekout_sup:
                sup_is_res = True
            elif sup_holds:
                sup_is_res = False
            rbs = res_is_sup and xover(l[t], l[t - 1], R, Rp)
            sbr = sup_is_res and xunder(h[t], h[t - 1], S, Sp)
        else:
            res_holds = sup_holds = rbs = sbr = False

        # ---- Order Block (LuxAlgo)
        if t >= OB_LEN:
            upper = h[t - OB_LEN + 1:t + 1].max()
            lower = l[t - OB_LEN + 1:t + 1].min()
            ob_os = 0 if h[t - OB_LEN] > upper else (1 if l[t - OB_LEN] < lower else ob_os)
            if not np.isnan(vph[t]):
                k = t - OB_LEN
                hl2 = (h[k] + l[k]) / 2
                if ob_os == 1:
                    bull.insert(0, [hl2, l[k]])
                else:
                    bear.insert(0, [h[k], hl2])
            bull = [z for z in bull if not lower < z[1]]
            bear = [z for z in bear if not upper > z[0]]
        in_bull = [z for z in bull[:OB_SHOW] if l[t] <= z[0] and h[t] >= z[1]]
        in_bear = [z for z in bear[:OB_SHOW] if l[t] <= z[0] and h[t] >= z[1]]

        # ---- Liquidity swing + sweep (ekor tembus, close balik)
        if not np.isnan(liq_pl[t]):
            lq_lo, lq_lo_x = liq_pl[t], False
        if not np.isnan(liq_ph[t]):
            lq_hi, lq_hi_x = liq_ph[t], False
        if not lq_lo_x and not np.isnan(lq_lo):
            if l[t] < lq_lo and c[t] >= lq_lo:
                sweep_lo[t] = True
            if c[t] < lq_lo:
                lq_lo_x = True
        if not lq_hi_x and not np.isnan(lq_hi):
            if h[t] > lq_hi and c[t] <= lq_hi:
                sweep_hi[t] = True
            if c[t] > lq_hi:
                lq_hi_x = True

        # ---- ◆ mentah (sebelum filter bias)
        raw = []
        if sup_holds:
            raw.append(("buy", "touch", "S", sup_id, sup_t, S1, S))
        if rbs:
            raw.append(("buy", "flip", "R", res_id, res_t, R, R1))
        if res_holds:
            raw.append(("sell", "touch", "R", res_id, res_t, R, R1))
        if sbr:
            raw.append(("sell", "flip", "S", sup_id, sup_t, S1, S))
        seen = set()
        for side, kind, lv, lid, lt, zlo, zhi in raw:
            key = (lv, lid)
            touches[key] = touches.get(key, 0) + 1
            if (side, t) in seen:
                continue
            seen.add((side, t))
            a = atr14[t]
            near = [x for x in svp[t] if zlo - SVP_NEAR_ATR * a <= x <= zhi + SVP_NEAR_ATR * a] if not np.isnan(a) else []
            if side == "buy":
                obz = in_bull
                sw = sweep_lo[max(0, t - 3):t + 1].any()
                opp = R if (not np.isnan(R) and not res_is_sup) else np.nan
            else:
                obz = in_bear
                sw = sweep_hi[max(0, t - 3):t + 1].any()
                opp = S if (not np.isnan(S) and not sup_is_res) else np.nan
            sweep_ext = (l[max(0, t - 3):t + 1].min() if side == "buy" else h[max(0, t - 3):t + 1].max()) if sw else np.nan
            sigs.append(dict(
                t=t, side=side, kind=kind, zlo=zlo, zhi=zhi, touch=touches[key], age=t - lt,
                bias_tf=(c[t] > ema_tf[t]) if side == "buy" else (c[t] < ema_tf[t]),
                bias_m15=(c[t] > ema_m15[t]) if side == "buy" else (c[t] < ema_m15[t]),
                ob=len(obz) > 0, ob_lo=min([z[1] for z in obz], default=np.nan), ob_hi=max([z[0] for z in obz], default=np.nan),
                svp=len(near) > 0, sweep=bool(sw), sweep_ext=sweep_ext, opp=opp,
                ema_ok=not (np.isnan(ema_tf[t]) or np.isnan(ema_m15[t]) or np.isnan(atr200[t])),
            ))
        Sp, S1p, Rp, R1p = S, S1, R, R1

    sig = pd.DataFrame(sigs)
    if len(sig):
        sig["conf"] = sig[["ob", "svp", "sweep"]].sum(axis=1)
        sig["grade"] = np.where(sig["conf"] >= 2, "A+", np.where(sig["conf"] == 1, "A", "B"))
    arrays = dict(o=o, h=h, l=l, c=c, atr14=atr14)
    return sig, arrays


# ---------------------------------------------------------------- eksekusi
def spread_at(df, i):
    s = df["spread_price"].values[i]
    return DEFAULT_COST if np.isnan(s) else float(s)


def simulate(df, A, t, side, sl_price=None, risk_atr=None, rr=RR):
    """Entry di open bar t+1. Return dict hasil atau None kalau tidak valid."""
    n = len(df)
    e = t + 1
    if e >= n - 1:
        return None
    o, h, l, c = A["o"], A["h"], A["l"], A["c"]
    sp = spread_at(df, e)
    if side == "buy":
        entry = o[e] + sp
        sl = sl_price if sl_price is not None else entry - risk_atr * A["atr14"][t]
        risk = entry - sl
    else:
        entry = o[e]
        sl = sl_price if sl_price is not None else entry + risk_atr * A["atr14"][t]
        risk = sl - entry
    if not risk > 0 or np.isnan(risk):
        return None
    tp = entry + rr * risk if side == "buy" else entry - rr * risk
    end = min(n - 1, e + MAX_HOLD - 1)
    for j in range(e, end + 1):
        spj = spread_at(df, j)
        if side == "buy":
            hit_sl, hit_tp = l[j] <= sl, h[j] >= tp
        else:
            hit_sl, hit_tp = h[j] + spj >= sl, l[j] + spj <= tp
        if hit_sl:
            return dict(exit=j, r=-1.0, risk=risk, cost_r=sp / risk, outcome="SL")
        if hit_tp:
            return dict(exit=j, r=rr, risk=risk, cost_r=sp / risk, outcome="TP")
    px = c[end] if side == "buy" else c[end] + spread_at(df, end)
    r = (px - entry) / risk if side == "buy" else (entry - px) / risk
    return dict(exit=end, r=float(r), risk=risk, cost_r=sp / risk, outcome="TIME")


def run_arm(df, A, sig, mask, playbook_rules=False):
    trades = []
    busy_until = -1
    for _, s in sig[mask].sort_values("t").iterrows():
        t = int(s.t)
        if t + 1 <= busy_until:
            continue
        a = A["atr14"][t]
        buf = BUF_ATR * a
        if s.side == "buy":
            lo = s.zlo
            if s.ob:
                lo = min(lo, s.ob_lo)
            if s.sweep:
                lo = min(lo, s.sweep_ext)
            sl = lo - buf
        else:
            hi = s.zhi
            if s.ob:
                hi = max(hi, s.ob_hi)
            if s.sweep:
                hi = max(hi, s.sweep_ext)
            sl = hi + buf
        if playbook_rules:
            if s.touch >= 3:
                continue
            # ruang ke level lawan minimal 2R (aturan playbook)
            entry_est = A["o"][t + 1] if t + 1 < len(df) else np.nan
            risk_est = (entry_est - sl) if s.side == "buy" else (sl - entry_est)
            if not np.isnan(s.opp) and risk_est > 0:
                room = (s.opp - entry_est) if s.side == "buy" else (entry_est - s.opp)
                if 0 < room < RR * risk_est:
                    continue
        res = simulate(df, A, t, s.side, sl_price=sl)
        if res is None:
            continue
        busy_until = res["exit"]
        res.update(t=t, side=s.side, kind=s.kind, grade=s.grade, risk_atr=res["risk"] / a, time=str(df["time"].iloc[t]))
        trades.append(res)
    return pd.DataFrame(trades)


def stats(tr, df, A, eligible, n_rand=1000):
    if len(tr) == 0:
        return dict(n=0)
    r = tr["r"].values
    wins, losses = r[r > 0].sum(), -r[r < 0].sum()
    boot = RNG.choice(r, (5000, len(r)), replace=True).mean(axis=1)
    half = len(r) // 2
    # baseline acak matched-n
    rand_means = []
    sides = tr["side"].values
    ratr = tr["risk_atr"].values
    for _ in range(n_rand):
        ts = RNG.choice(eligible, len(r), replace=True)
        rr_ = []
        for k, t in enumerate(ts):
            x = simulate(df, A, int(t), sides[k], risk_atr=ratr[k])
            if x is not None:
                rr_.append(x["r"])
        rand_means.append(np.mean(rr_))
    rand_means = np.array(rand_means)
    return dict(
        n=int(len(r)), wr=float((r > 0).mean()), er=float(r.mean()),
        er_ci=[float(np.percentile(boot, 2.5)), float(np.percentile(boot, 97.5))],
        er_gross=float((r + tr["cost_r"].values).mean()),
        pf=float(wins / losses) if losses > 0 else None, total_r=float(r.sum()),
        h1=float(r[:half].mean()) if half else None, h2=float(r[half:].mean()) if half else None,
        long_n=int((sides == "buy").sum()), long_er=float(r[sides == "buy"].mean()) if (sides == "buy").any() else None,
        short_n=int((sides == "sell").sum()), short_er=float(r[sides == "sell"].mean()) if (sides == "sell").any() else None,
        rand_er=float(rand_means.mean()), rand_p95=float(np.percentile(rand_means, 95)),
        p_vs_rand=float((rand_means >= r.mean()).mean()),
        tp=int((tr["outcome"] == "TP").sum()), sl=int((tr["outcome"] == "SL").sum()), time=int((tr["outcome"] == "TIME").sum()),
        avg_cost_r=float(tr["cost_r"].mean()), med_risk=float(np.median(tr["risk"])),
    )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("csv")
    ap.add_argument("--out", default="backtest_results/playbook")
    ap.add_argument("--nrand", type=int, default=1000)
    ap.add_argument("--old-diamond", action="store_true", help="perilaku lama: ◆ juga menyala di bar saat level baru dibuat")
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)

    df = load(args.csv)
    sig, A = build_signals(df)
    hour = df["time"].dt.hour.values
    warm = 220 * 3  # EMA200 M15 + ATR200 butuh pemanasan
    n = len(df)
    base_ok = sig["ema_ok"] & (sig["t"] >= warm)
    if not args.old_diamond:
        base_ok &= sig["age"] > 0   # sama dengan input "Saring ◆ saat level baru terbentuk" (default ON)
    sess = np.isin(hour[sig["t"].values], range(12, 18))  # 19:00–01:00 WIB
    elig_all = np.arange(warm, n - MAX_HOLD - 2)
    elig_sess = elig_all[np.isin(hour[elig_all], range(12, 18))]

    arms = [
        ("1 Semua ◆ tanpa filter", base_ok, False, elig_all),
        ("2 ◆ + bias EMA200 M5 (setting sekarang)", base_ok & sig["bias_tf"], False, elig_all),
        ("3 ◆ + bias EMA200 M15", base_ok & sig["bias_m15"], False, elig_all),
        ("4 Playbook (bias M15, skip retest ke-3, ruang ≥2R)", base_ok & sig["bias_m15"], True, elig_all),
        ("5 Playbook nilai B saja", base_ok & sig["bias_m15"] & (sig["grade"] == "B"), True, elig_all),
        ("6 Playbook nilai A + A+", base_ok & sig["bias_m15"] & (sig["grade"] != "B"), True, elig_all),
        ("7 Playbook A + A+, sesi 19:00–01:00 WIB", base_ok & sig["bias_m15"] & (sig["grade"] != "B") & sess, True, elig_sess),
    ]
    out = dict(
        file=os.path.basename(args.csv), bars=int(n), start=str(df["time"].iloc[0]), end=str(df["time"].iloc[-1]),
        price_start=float(df["close"].iloc[warm]), price_end=float(df["close"].iloc[-1]),
        median_spread=float(np.nanmedian(df["spread_price"])) if df["spread_price"].notna().any() else DEFAULT_COST,
        median_atr14=float(np.nanmedian(A["atr14"])), signals_raw=int(base_ok.sum()),
        grade_counts=sig[base_ok & sig["bias_m15"]]["grade"].value_counts().to_dict(),
        arms=[],
    )
    for name, mask, rules, elig in arms:
        tr = run_arm(df, A, sig, mask, playbook_rules=rules)
        st = stats(tr, df, A, elig, n_rand=args.nrand)
        st["name"] = name
        out["arms"].append(st)
        tr.to_csv(os.path.join(args.out, "trades_" + name.split()[0] + ".csv"), index=False)
        print(f"{name:55s} n={st.get('n',0):4d}  WR={st.get('wr',0):.1%}  E[R]={st.get('er',0):+.3f}  "
              f"CI95=[{st.get('er_ci',[0,0])[0]:+.3f},{st.get('er_ci',[0,0])[1]:+.3f}]  PF={st.get('pf')}  "
              f"acak={st.get('rand_er',0):+.3f}  p={st.get('p_vs_rand',1):.3f}")
    with open(os.path.join(args.out, "summary.json"), "w") as f:
        json.dump(out, f, indent=2, ensure_ascii=False, default=float)
    print(json.dumps({k: v for k, v in out.items() if k != "arms"}, indent=2, default=float))


if __name__ == "__main__":
    main()
