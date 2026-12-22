#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
RoyMMusic (RoyM音乐) demo asset generator
==================================

Generates every demo asset for the app from scratch:

* 8 instrumental demo tracks (pure Python stdlib synthesis -> WAV -> ffmpeg/MP3)
* 8 timed, original Chinese LRC lyric files
* 8 original abstract cover artworks (procedural PPM -> ImageMagick JPEG)
* 1 original 1024x1024 app icon: an artistic, hand-built "RoyM" wordmark
* 1 original 1024x1024 BrandMark imageset (the same wordmark for Settings)
  (both: PPM -> ImageMagick PNG24, no alpha)
* RoyMMusic/Resources/Demo/ATTRIBUTION.md

Nothing is downloaded: no samples, fonts, photos or third-party artwork are
used.  Only Python 3 stdlib plus the local `ffmpeg` and ImageMagick (`convert`)
binaries are required at runtime.

Usage:
    python3 Scripts/generate_demo_assets.py
    python3 Scripts/generate_demo_assets.py --only audio
    python3 Scripts/generate_demo_assets.py --only covers,icon --force
    python3 Scripts/generate_demo_assets.py --only audio --track neon_rain

Exit status is non-zero when a requested step fails.
"""

import argparse
import json
import math
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time
import wave
from array import array

# --------------------------------------------------------------------------
# Paths / constants
# --------------------------------------------------------------------------

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
RESOURCES = os.path.join(ROOT, "RoyMMusic", "Resources")
DEMO_DIR = os.path.join(RESOURCES, "Demo")
AUDIO_DIR = os.path.join(DEMO_DIR, "audio")
LYRIC_DIR = os.path.join(DEMO_DIR, "lyrics")
ASSETS_DIR = os.path.join(RESOURCES, "Assets.xcassets")
WORK_DIR = os.path.join(tempfile.gettempdir(), "roym_demo_build")

SR = 44100
TWO_PI = 2.0 * math.pi
SQRT2 = math.sqrt(2.0)

# Demo mix targets (see README of this script / ATTRIBUTION.md).
TARGET_LUFS = -16.0
TARGET_TP = -1.5
TARGET_LRA = 11.0
MP3_BITRATE = "192k"

# ==========================================================================
# SECTION 1 - AUDIO ENGINE
# ==========================================================================

# --- wavetables -----------------------------------------------------------
# Each entry: list of (harmonic, amplitude, phase offset).
TABLE_SPECS = {
    "warm": [(1, 1.00, 0.0), (2, 0.48, 0.3), (3, 0.30, 0.7), (4, 0.16, 0.2),
             (5, 0.11, 1.0), (6, 0.07, 0.4), (7, 0.04, 0.9), (8, 0.025, 0.5)],
    "string": [(1, 1.00, 0.0), (2, 0.46, 0.2), (3, 0.38, 0.5), (4, 0.28, 0.9),
               (5, 0.22, 0.1), (6, 0.16, 0.6), (7, 0.12, 0.3), (8, 0.09, 0.8),
               (9, 0.065, 0.4), (10, 0.05, 0.2), (11, 0.035, 0.7), (12, 0.028, 0.3)],
    "glass": [(1, 1.00, 0.0), (2, 0.30, 0.4), (3, 0.22, 0.9), (4, 0.10, 0.2),
              (5, 0.12, 0.7), (6, 0.06, 0.3), (7, 0.05, 1.0), (8, 0.04, 0.5),
              (9, 0.03, 0.6), (10, 0.02, 0.1), (11, 0.015, 0.6), (12, 0.012, 0.3)],
    "choir": [(1, 1.00, 0.0), (2, 0.55, 0.2), (3, 0.20, 0.6), (4, 0.10, 0.1),
              (5, 0.10, 0.8), (6, 0.045, 0.3), (7, 0.03, 0.5)],
    "airy": [(1, 1.00, 0.0), (2, 0.22, 0.3), (3, 0.10, 0.7), (4, 0.05, 0.2),
             (5, 0.03, 0.9)],
    "pluck": [(1, 1.00, 0.0), (2, 0.42, 0.2), (3, 0.26, 0.6), (4, 0.15, 0.1),
              (5, 0.10, 0.5), (6, 0.06, 0.8), (7, 0.04, 0.3)],
    "kalimba": [(1, 1.00, 0.0), (2, 0.20, 0.1), (3, 0.10, 0.4), (4, 0.16, 0.8),
                (5, 0.06, 0.2), (6, 0.04, 0.6), (8, 0.03, 0.3)],
    "bell": [(1, 1.00, 0.0), (2, 0.45, 0.3), (3, 0.20, 0.7), (4, 0.12, 0.2),
             (5, 0.07, 0.5), (6, 0.04, 0.9), (7, 0.02, 0.3), (8, 0.03, 0.6)],
    "vibes": [(1, 1.00, 0.0), (2, 0.10, 0.2), (3, 0.05, 0.6), (4, 0.30, 0.3),
              (5, 0.04, 0.9), (10, 0.05, 0.4)],
    "epiano": [(1, 1.00, 0.0), (2, 0.28, 0.2), (3, 0.10, 0.5), (4, 0.07, 0.9),
               (5, 0.03, 0.3), (6, 0.02, 0.6)],
    "bass": [(1, 1.00, 0.0), (2, 0.36, 0.1), (3, 0.14, 0.4), (4, 0.07, 0.7),
             (5, 0.04, 0.2)],
    "sub": [(1, 1.00, 0.0), (2, 0.12, 0.2)],
    "reed": [(1, 1.00, 0.0), (2, 0.55, 0.4), (3, 0.30, 0.8), (4, 0.16, 0.2),
             (5, 0.08, 0.6), (6, 0.04, 0.1), (7, 0.02, 0.5)],
}

TABLES = {}
LFO_TABLE = [math.sin(TWO_PI * i / 1024.0) for i in range(1024)]
NOISE_BEDS = {}
DRUM_BANK = {}
_ASSETS_READY = False


def build_tables():
    if TABLES:
        return
    size = 4096
    for name, partials in TABLE_SPECS.items():
        tab = [0.0] * size
        for h, amp, ph in partials:
            w = TWO_PI * h / size
            for i in range(size):
                tab[i] += amp * math.sin(w * i + ph)
        mean = sum(tab) / size
        tab = [v - mean for v in tab]
        peak = max(abs(v) for v in tab) or 1.0
        TABLES[name] = [v / peak for v in tab]


def _freq(midi):
    return 440.0 * (2.0 ** ((midi - 69.0) / 12.0))


def band_noise(n, seed, f_lo, f_hi, ch=0):
    """One-pole band-limited noise (white -> LP(f_hi) -> LP(f_lo) subtracted)."""
    rng = random.Random(seed + 7919 * ch)
    rnd = rng.random
    f_hi = min(f_hi, SR * 0.45)
    a_hi = 1.0 - math.exp(-TWO_PI * f_hi / SR)
    a_lo = 1.0 - math.exp(-TWO_PI * f_lo / SR)
    out = [0.0] * n
    lp_hi = 0.0
    lp_lo = 0.0
    for i in range(n):
        x = rnd() * 2.0 - 1.0
        lp_hi += a_hi * (x - lp_hi)
        lp_lo += a_lo * (x - lp_lo)
        out[i] = lp_hi - lp_lo
    return out


def tiled_band_noise(n, seed, f_lo, f_hi, ch=0, tile_s=12.0, xfade_s=0.8):
    """Band noise assembled from re-ordered 12 s tiles with equal-power crossfades.

    The result is a full-length decorrelated channel without paying for fresh
    random filtering on every sample of a 45-55 s track.
    """
    tile_n = int(tile_s * SR)
    xf_n = int(xfade_s * SR)
    bank = _norm_rms(band_noise(tile_n + xf_n, seed, f_lo, f_hi, ch), 0.25)
    rng = random.Random(seed * 13 + ch * 101 + 5)
    fade_in = [math.sin(0.5 * math.pi * i / xf_n) for i in range(xf_n)]
    fade_out = [math.cos(0.5 * math.pi * i / xf_n) for i in range(xf_n)]
    out = [0.0] * n
    hop = tile_n - xf_n
    pos = 0
    idx = 0
    while pos < n:
        off = rng.randrange(0, xf_n + 1)
        m = min(tile_n, n - pos)
        seg = bank[off:off + m]
        if idx > 0:
            k = min(xf_n, m)
            seg = [seg[i] * fade_in[i] for i in range(k)] + seg[k:]
        if pos + m < n:
            k = min(xf_n, m)
            seg = seg[:m - k] + [seg[m - k + i] * fade_out[i] for i in range(k)]
        out[pos:pos + m] = [a + b for a, b in zip(out[pos:pos + m], seg)]
        pos += hop
        idx += 1
    return out


def _norm_peak(buf, peak=0.95):
    m = max(abs(v) for v in buf) or 1.0
    g = peak / m
    return [v * g for v in buf]


def _norm_rms(buf, rms=0.28):
    m = math.sqrt(sum(v * v for v in buf) / len(buf)) or 1.0
    g = rms / m
    return [v * g for v in buf]


def build_noise_beds(seed=123):
    if NOISE_BEDS:
        return
    n = SR * 3
    specs = {
        "white": (15, 20000),
        "low": (30, 420),
        "mid": (700, 5200),
        "band": (2400, 9000),
        "high": (6000, 17000),
        "air": (3500, 14000),
        "rumble": (25, 180),
    }
    for name, (lo, hi) in specs.items():
        NOISE_BEDS[name] = _norm_rms(band_noise(n, seed + len(name) * 131 + int(lo), lo, hi, 0), 0.28)


# --- percussion voices ----------------------------------------------------

def _mk_kick(rng, white, fs=124.0, fe=44.0, decay=0.16, dur=0.46, click=0.45, sweep=0.035, tone2=0.18):
    n = int(dur * SR)
    out = [0.0] * n
    ph = 0.0
    for i in range(n):
        t = i / SR
        f = fe + (fs - fe) * math.exp(-t / sweep)
        ph += TWO_PI * f / SR
        env = math.exp(-t / decay) * (1.0 - math.exp(-t / 0.0012))
        out[i] = (math.sin(ph) + tone2 * math.sin(2.0 * ph)) * env
    m = min(n, int(0.006 * SR))
    off = rng.randrange(0, len(white) - m)
    for i in range(m):
        out[i] += white[off + i] * click * (1.0 - i / m)
    # soft clip pluck
    out = [math.tanh(v * 1.15) for v in out]
    return _norm_peak(out, 0.95)


def _mk_snare(rng, mid, high, decay=0.085, tone_f=185.0, tone_amp=0.55, noise_amp=0.8, dur=0.32, high_amp=0.3):
    n = int(dur * SR)
    out = [0.0] * n
    off = rng.randrange(0, len(mid) - n)
    offh = rng.randrange(0, len(high) - n)
    for i in range(n):
        t = i / SR
        env = math.exp(-t / decay) * (1.0 - math.exp(-t / 0.001))
        nz = mid[off + i] * noise_amp + high[offh + i] * high_amp
        tone = (tone_amp * math.sin(TWO_PI * tone_f * t) * math.exp(-t / (decay * 0.62))
                + 0.18 * math.sin(TWO_PI * tone_f * 1.8 * t) * math.exp(-t / (decay * 0.35)))
        out[i] = nz * env + tone * (1.0 - math.exp(-t / 0.001))
    return _norm_peak(out, 0.95)


def _mk_clap(rng, band, dur=0.34):
    n = int(dur * SR)
    out = [0.0] * n
    off = rng.randrange(0, len(band) - n)
    bursts = [(0.0, 0.012, 0.8), (0.011, 0.012, 0.95), (0.023, 0.016, 1.0), (0.036, 0.095, 0.8)]
    for k, (start, tau, amp) in enumerate(bursts):
        s = int(start * SR)
        src = off + k * 137
        for i in range(n - s):
            t = i / SR
            out[s + i] += band[src + i] * math.exp(-t / tau) * amp * (1.0 - math.exp(-t / 0.0008))
    return _norm_peak(out, 0.95)


def _mk_hat(rng, high, decay=0.035, dur=0.15, attack=0.0006, tone=0.0):
    n = int(dur * SR)
    off = rng.randrange(0, len(high) - n)
    out = [0.0] * n
    for i in range(n):
        t = i / SR
        v = high[off + i] * math.exp(-t / decay) * (1.0 - math.exp(-t / attack))
        if tone:
            v += tone * math.sin(TWO_PI * 6800.0 * t) * math.exp(-t / (decay * 0.6))
        out[i] = v
    return _norm_peak(out, 0.95)


def _mk_shaker(rng, band, decay=0.05, dur=0.18, attack=0.008):
    n = int(dur * SR)
    off = rng.randrange(0, len(band) - n)
    out = [0.0] * n
    for i in range(n):
        t = i / SR
        out[i] = band[off + i] * math.exp(-t / decay) * (1.0 - math.exp(-t / attack))
    return _norm_peak(out, 0.95)


def _mk_rim(rng, band, dur=0.11, f=880.0, tone_decay=0.018, nz_amp=0.9):
    n = int(dur * SR)
    off = rng.randrange(0, len(band) - n)
    out = [0.0] * n
    for i in range(n):
        t = i / SR
        s = math.sin(TWO_PI * f * t) * math.exp(-t / tone_decay)
        s += 0.4 * math.sin(TWO_PI * f * 1.51 * t) * math.exp(-t / (tone_decay * 0.7))
        out[i] = s + nz_amp * band[off + i] * math.exp(-t / 0.006)
    return _norm_peak(out, 0.95)


def _mk_tick(rng, high, dur=0.06, f=2300.0, decay=0.007):
    n = int(dur * SR)
    off = rng.randrange(0, len(high) - n)
    out = [0.0] * n
    for i in range(n):
        t = i / SR
        out[i] = math.sin(TWO_PI * f * t) * math.exp(-t / decay) + 0.7 * high[off + i] * math.exp(-t / 0.003)
    return _norm_peak(out, 0.95)


def _mk_tom(rng, white, fs=170.0, fe=82.0, decay=0.13, dur=0.4):
    return _mk_kick(rng, white, fs=fs, fe=fe, decay=decay, dur=dur, click=0.12, sweep=0.09, tone2=0.08)


def _mk_brush(rng, mid, band, dur=0.4, decay=0.12):
    n = int(dur * SR)
    off = rng.randrange(0, len(mid) - n)
    offb = rng.randrange(0, len(band) - n)
    out = [0.0] * n
    for i in range(n):
        t = i / SR
        env = math.exp(-t / decay) * (1.0 - math.exp(-t / 0.018))
        out[i] = (mid[off + i] * 0.8 + band[offb + i] * 0.45) * env
    return _norm_peak(out, 0.95)


def _mk_crash(rng, high, air, dur=2.4, decay=0.65):
    n = int(dur * SR)
    off = rng.randrange(0, len(high) - n)
    offa = rng.randrange(0, len(air) - n)
    out = [0.0] * n
    for i in range(n):
        t = i / SR
        env = math.exp(-t / decay) * (1.0 - math.exp(-t / 0.004))
        out[i] = (high[off + i] * 0.7 + air[offa + i] * 0.9) * env
    return _norm_peak(out, 0.95)


def build_drum_bank(seed=77):
    if DRUM_BANK:
        return
    build_noise_beds()
    rng = random.Random(seed)
    white = NOISE_BEDS["white"]
    mid = NOISE_BEDS["mid"]
    band = NOISE_BEDS["band"]
    high = NOISE_BEDS["high"]
    air = NOISE_BEDS["air"]
    bank = {k: [] for k in ("kick", "kick_soft", "snare", "snare_soft", "clap", "clap_soft",
                            "hat", "ohat", "shaker", "rim", "tick", "tom", "brush", "crash")}
    for _ in range(2):
        bank["kick"].append(_mk_kick(rng, white))
        bank["kick_soft"].append(_mk_kick(rng, white, fs=110.0, fe=46.0, decay=0.19, dur=0.5, click=0.22, sweep=0.045))
    for _ in range(3):
        bank["snare"].append(_mk_snare(rng, mid, high))
        bank["snare_soft"].append(_mk_snare(rng, mid, high, decay=0.11, tone_amp=0.35, noise_amp=0.85, dur=0.35, high_amp=0.2))
        bank["clap"].append(_mk_clap(rng, band))
        bank["clap_soft"].append(_mk_clap(rng, band, dur=0.3))
        bank["hat"].append(_mk_hat(rng, high, decay=0.032 + rng.random() * 0.01, tone=0.10 * rng.random()))
        bank["shaker"].append(_mk_shaker(rng, band, decay=0.045 + rng.random() * 0.018))
        bank["rim"].append(_mk_rim(rng, band))
        bank["tick"].append(_mk_tick(rng, high))
        bank["brush"].append(_mk_brush(rng, mid, band))
    for _ in range(2):
        bank["ohat"].append(_mk_hat(rng, high, decay=0.17, dur=0.42, attack=0.002, tone=0.06))
        bank["tom"].append(_mk_tom(rng, white))
        bank["crash"].append(_mk_crash(rng, high, air))
    DRUM_BANK.update(bank)


def _assets_ready():
    global _ASSETS_READY
    if _ASSETS_READY:
        return
    build_tables()
    build_noise_beds()
    build_drum_bank()
    _ASSETS_READY = True


# --- oscillators ----------------------------------------------------------

def wt_osc(table, freq, n, phase0=0.0):
    """Band-limited wavetable oscillator with linear interpolation."""
    size = len(table)
    mask = size - 1
    step = freq * size / SR
    ph = (phase0 % 1.0) * size
    out = [0.0] * n
    tab = table
    for i in range(n):
        ip = int(ph)
        a = tab[ip & mask]
        b = tab[(ip + 1) & mask]
        out[i] = a + (b - a) * (ph - ip)
        ph += step
    return out


def wt_osc_fast(table, freq, n, phase0=0.0):
    """Faster nearest-index wavetable oscillator (used for soft pad/key layers).

    Tables are 4096 samples wide, so the phase quantisation error is far below
    the resolution of the pad/key register that uses this path.
    """
    size = len(table)
    mask = size - 1
    step = freq * size / SR
    ph = (phase0 % 1.0) * size
    out = [0.0] * n
    tab = table
    for i in range(n):
        out[i] = tab[int(ph) & mask]
        ph += step
    return out


def block_env_exp(n, attack_s, decay_s, release_s=0.08, block=64):
    """Exponential pluck envelope sampled once per short block (C-level fill)."""
    a = max(1, int(attack_s * SR))
    r = min(n // 2, max(1, int(release_s * SR)))
    d_end = n - r
    inv_d = 1.0 / (max(0.02, decay_s) * SR)
    env = []
    for start in range(0, n, block):
        end = min(n, start + block)
        idx = end - 1
        if idx < a:
            v = idx / a
        else:
            v = math.exp(-(idx - a) * inv_d)
        if idx >= d_end:
            v *= (n - 1 - idx) / r
        env.extend([v] * (end - start))
    env[0] = 0.0
    env[-1] = 0.0
    return env


def block_env_pad(n, attack_s, release_s, swell, swell_hz, block=128):
    """Block-sampled pad envelope: sine attack, slow swell, cosine release."""
    a = min(n, max(1, int(attack_s * SR)))
    r = min(n - a, max(1, int(release_s * SR)))
    r_start = n - r
    env = []
    inv_a = 0.5 * math.pi / max(1, a)
    inv_r = 0.5 * math.pi / max(1, r)
    w = TWO_PI * swell_hz / SR
    for start in range(0, n, block):
        end = min(n, start + block)
        idx = end - 1
        if idx < a:
            v = math.sin(inv_a * idx)
        elif idx >= r_start:
            v = math.cos(inv_r * (idx - r_start))
        else:
            v = 1.0 + swell * math.sin(w * idx + 0.3)
        env.extend([v] * (end - start))
    env[0] = 0.0
    env[-1] = 0.0
    return env


def wt_osc_vib(table, freq, n, vib_cents=6.0, vib_rate=5.0, delay=0.2, phase0=0.0):
    """Wavetable oscillator with delayed sine vibrato."""
    size = len(table)
    mask = size - 1
    step = freq * size / SR
    lfo = LFO_TABLE
    lmask = len(lfo) - 1
    ph = (phase0 % 1.0) * size
    lph = 0.0
    lstep = vib_rate * len(lfo) / SR
    vib = (2.0 ** (vib_cents / 1200.0)) - 1.0
    dly = max(1, int(delay * SR))
    inv_dly = vib / dly
    out = [0.0] * n
    tab = table
    for i in range(n):
        depth = vib if i >= dly else inv_dly * i
        ip = int(ph)
        a = tab[ip & mask]
        b = tab[(ip + 1) & mask]
        out[i] = a + (b - a) * (ph - ip)
        ph += step * (1.0 + depth * lfo[int(lph) & lmask])
        lph += lstep
    return out


def fm_voice(freq, dur, ratio=1.0, index=1.2, idx_decay=0.22, decay=1.6,
             attack=0.004, release=0.12, phase0=0.0):
    n = int(dur * SR)
    if n <= 1:
        return [0.0] * max(1, n)
    out = [0.0] * n
    wc = TWO_PI * freq / SR
    wm = wc * ratio
    pc = phase0 * TWO_PI
    pm = 0.0
    I = index
    env = 1.0
    k_i = math.exp(-1.0 / (max(0.01, idx_decay) * SR))
    k_a = math.exp(-1.0 / (max(0.02, decay) * SR))
    a = max(1, int(attack * SR))
    sin = math.sin
    for i in range(n):
        out[i] = sin(pc + I * sin(pm)) * env
        pc += wc
        pm += wm
        I *= k_i
        env *= k_a
    for i in range(min(a, n)):
        out[i] *= i / a
    r = min(n // 2, int(release * SR))
    if r > 0:
        inv = 1.0 / r
        for i in range(r):
            out[n - 1 - i] *= i * inv
    return out


def adsr_env(n, a_s, d_s, s_level, r_s, curve=1.0):
    """Smooth attack, exponential decay to sustain, cosine release."""
    a = min(n, max(1, int(a_s * SR)))
    r = min(n - a, max(1, int(r_s * SR)))
    d = min(n - a - r, max(0, int(d_s * SR)))
    s = max(0, n - a - d - r)
    env = [0.0] * n
    for i in range(a):
        env[i] = math.sin(0.5 * math.pi * i / a)
    for i in range(d):
        env[a + i] = s_level + (1.0 - s_level) * math.exp(-4.0 * i / max(1, d))
    for i in range(s):
        env[a + d + i] = s_level
    for i in range(r):
        env[n - r + i] = s_level * math.cos(0.5 * math.pi * i / r)
    return env


def exp_env(n, attack_s, decay_s, release_s=0.08):
    a = max(1, int(attack_s * SR))
    e = math.exp(-1.0 / (max(0.02, decay_s) * SR))
    env = [0.0] * n
    amp = 1.0
    for i in range(n):
        env[i] = amp * (i / a if i < a else 1.0)
        amp *= e
    r = min(n // 2, max(1, int(release_s * SR)))
    inv = 1.0 / r
    for i in range(r):
        env[n - 1 - i] *= i * inv
    return env


# --- buffer mixing --------------------------------------------------------

def pan_gains(pan):
    if pan == 0.0:
        return 1.0, 1.0
    th = (pan + 1.0) * (math.pi * 0.25)
    return math.cos(th) * SQRT2, math.sin(th) * SQRT2


def mix_mono(L, R, buf, start, gain, pan=0.0):
    if start >= len(L) or not buf:
        return
    if start < 0:
        buf = buf[-start:]
        start = 0
    n = min(len(buf), len(L) - start)
    if n <= 0:
        return
    gl, gr = pan_gains(pan)
    gl *= gain
    gr *= gain
    L[start:start + n] = [a + b * gl for a, b in zip(L[start:start + n], buf[:n])]
    R[start:start + n] = [a + b * gr for a, b in zip(R[start:start + n], buf[:n])]


def mix_layer(L, R, LL, RR, gain=1.0):
    n = min(len(L), len(LL))
    if gain == 1.0:
        L[:n] = [a + b for a, b in zip(L[:n], LL[:n])]
        R[:n] = [a + b for a, b in zip(R[:n], RR[:n])]
    else:
        L[:n] = [a + b * gain for a, b in zip(L[:n], LL[:n])]
        R[:n] = [a + b * gain for a, b in zip(R[:n], RR[:n])]


def add_echo(L, R, delay_s, fb, reps, wet=0.35, cross=True):
    """Ping-pong style geometric echo added in place to a stereo layer."""
    n = len(L)
    d = int(round(delay_s * SR))
    if d <= 0 or reps <= 0:
        return
    srcL = L[:]
    srcR = R[:]
    g = wet
    for k in range(1, reps + 1):
        sh = d * k
        if sh >= n:
            break
        m = n - sh
        if cross and (k % 2 == 1):
            L[sh:] = [a + b * g for a, b in zip(L[sh:], srcR)]
            R[sh:] = [a + b * g for a, b in zip(R[sh:], srcL)]
        else:
            L[sh:] = [a + b * g for a, b in zip(L[sh:], srcL)]
            R[sh:] = [a + b * g for a, b in zip(R[sh:], srcR)]
        g *= fb


# --- instruments ----------------------------------------------------------

def render_pad_note(freq, dur_s, attack, release, table, swell, swell_hz, rng, detune_cents=0.0):
    f = freq * (2.0 ** (detune_cents / 1200.0))
    n = int((dur_s + release) * SR)
    x = wt_osc_fast(table, f, n, phase0=rng.random())
    env = block_env_pad(n, attack, release, swell, swell_hz)
    return [v * e for v, e in zip(x, env)]


def render_pluck(table, freq, dur_s, attack, decay, release=0.08, vib_cents=0.0, vib_rate=5.0, rng=None, fast=False):
    n = int(dur_s * SR)
    ph = rng.random() if rng is not None else 0.0
    if vib_cents:
        x = wt_osc_vib(table, freq, n, vib_cents=vib_cents, vib_rate=vib_rate, delay=0.25, phase0=ph)
    elif fast:
        x = wt_osc_fast(table, freq, n, phase0=ph)
    else:
        x = wt_osc(table, freq, n, phase0=ph)
    env = block_env_exp(n, attack, decay, release, block=64)
    return [v * e for v, e in zip(x, env)]


def render_sustain_note(table, freq, dur_s, attack, decay, sustain, release, vib_cents, vib_rate, rng):
    n = int(dur_s * SR)
    ph = rng.random() if rng is not None else 0.0
    if vib_cents:
        x = wt_osc_vib(table, freq, n, vib_cents=vib_cents, vib_rate=vib_rate, delay=0.18, phase0=ph)
    else:
        x = wt_osc(table, freq, n, phase0=ph)
    env = adsr_env(n, attack, decay, sustain, release)
    return [v * e for v, e in zip(x, env)]


def render_lead_note(midi, gate_s, vel, cfg, rng):
    """gate_s = musical note length in seconds (without artificial tail)."""
    freq = _freq(midi)
    typ = cfg["type"]
    if typ == "fm_epiano":
        dur = gate_s * 1.1 + cfg.get("tail", 0.9)
        return fm_voice(freq, dur, ratio=1.0, index=cfg.get("index", 1.15),
                        idx_decay=cfg.get("idx_decay", 0.24), decay=cfg.get("decay", 1.7),
                        attack=cfg.get("attack", 0.004), release=0.10, phase0=rng.random())
    if typ == "fm_glass":
        dur = gate_s * 1.1 + cfg.get("tail", 1.1)
        return fm_voice(freq, dur, ratio=cfg.get("ratio", 2.0), index=cfg.get("index", 2.0),
                        idx_decay=cfg.get("idx_decay", 0.55), decay=cfg.get("decay", 2.0),
                        attack=cfg.get("attack", 0.003), release=0.10, phase0=rng.random())
    table = TABLES[cfg.get("table", typ)]
    if cfg.get("sustained"):
        dur = gate_s + cfg.get("release", 0.32)
        buf = render_sustain_note(table, freq, dur, cfg.get("attack", 0.07), cfg.get("decay", 0.35),
                                  cfg.get("sustain", 0.72), cfg.get("release", 0.32),
                                  cfg.get("vib_cents", 5.5), cfg.get("vib_rate", 5.0), rng)
    else:
        dur = gate_s * 1.15 + cfg.get("decay", 1.2) * 1.6 + 0.12
        buf = render_pluck(table, freq, dur, cfg.get("attack", 0.005), cfg.get("decay", 1.2),
                           cfg.get("release", 0.09), cfg.get("vib_cents", 0.0), cfg.get("vib_rate", 5.0), rng,
                           fast=cfg.get("fast", True))
    return [v * vel for v in buf]


def render_bass_note(midi, dur_s, cfg, rng):
    table = TABLES[cfg.get("table", "bass")]
    freq = _freq(midi)
    n = int(dur_s * SR)
    x = wt_osc(table, freq, n, phase0=0.0)
    env = adsr_env(n, cfg.get("attack", 0.007), cfg.get("decay", 0.22), cfg.get("sustain", 0.72),
                   cfg.get("release", 0.09))
    drive = cfg.get("drive", 0.0)
    if drive > 0.0:
        out = [math.tanh(v * e * (1.0 + drive)) * (1.0 / (1.0 + drive * 0.5)) for v, e in zip(x, env)]
    else:
        out = [v * e for v, e in zip(x, env)]
    return out


def render_keys_note(table, midi, dur_s, vel, cfg, rng, decay=None, attack=None):
    freq = _freq(midi)
    tau = decay if decay is not None else cfg.get("decay", 1.2)
    att = attack if attack is not None else cfg.get("attack", 0.004)
    n = int((dur_s + tau * 1.45 + 0.08) * SR)
    x = wt_osc_fast(table, freq, n, phase0=rng.random())
    env = block_env_exp(n, att, tau, 0.10, block=128)
    return [v * e * vel for v, e in zip(x, env)]


# --- textures -------------------------------------------------------------

def lfo_env(n, waves=(), base=1.0, block=64, floor=0.0):
    """Cheap block-rate LFO envelope. waves: (rate_hz, depth, phase, mode)."""
    nb = (n + block - 1) // block
    env = [0.0] * n
    for b in range(nb):
        t = (b * block + block * 0.5) / SR
        v = base
        for rate, depth, phase, mode in waves:
            s = math.sin(TWO_PI * rate * t + phase)
            if mode == "swell":
                m = (0.5 + 0.5 * s) ** 2
            elif mode == "spike":
                m = (0.5 + 0.5 * s) ** 4
            elif mode == "tremolo":
                m = 0.5 + 0.5 * s
            else:
                m = s
            v += depth * m
        if v < floor:
            v = floor
        if v > 1.8:
            v = 1.8
        env[b * block:(b + 1) * block] = [v] * min(block, n - b * block)
    return env


def _mix_noise(target, nz, env, gain):
    target[:] = [a + b * e * gain for a, b, e in zip(target, nz, env)]


def _add_pops(L, R, rng, gain, dur):
    high = NOISE_BEDS["high"]
    band = NOISE_BEDS["band"]
    t = rng.uniform(0.2, 1.1)
    while t < dur - 0.4:
        ln = int(rng.uniform(0.002, 0.009) * SR)
        src = high if rng.random() < 0.6 else band
        off = rng.randrange(0, len(src) - ln * 4)
        amp = gain * rng.uniform(0.35, 1.0)
        dec = ln * 0.38
        buf = [src[off + i] * math.exp(-i / dec) * amp for i in range(ln * 4)]
        mix_mono(L, R, buf, int(t * SR), 1.0, rng.uniform(-0.75, 0.75))
        t += max(0.03, rng.expovariate(1.0 / 0.19))


def add_texture(master_l, master_r, kind, dur, gain, seed):
    n = len(master_l)
    if kind == "rain":
        for ch, target in ((0, master_l), (1, master_r)):
            hi = tiled_band_noise(n, seed + 11, 1100, 6500, ch)
            lo = tiled_band_noise(n, seed + 12, 70, 400, ch)
            env = lfo_env(n, ((0.13, 0.12, 0.4 + ch * 1.1, "tremolo"), (0.37, 0.06, 1.3 + ch, "tremolo")), base=0.9)
            env_lo = lfo_env(n, ((0.09, 0.25, 1.7 + ch, "tremolo"),), base=0.85)
            _mix_noise(target, hi, env, gain * 0.85)
            _mix_noise(target, lo, env_lo, gain * 0.33)
        _add_pops(master_l, master_r, random.Random(seed + 91), gain * 1.5, dur)
    elif kind == "waves":
        for ch, target in ((0, master_l), (1, master_r)):
            lo = tiled_band_noise(n, seed + 21, 45, 480, ch)
            mid = tiled_band_noise(n, seed + 22, 500, 2300, ch)
            hi = tiled_band_noise(n, seed + 23, 2700, 7000, ch)
            p0 = ch * 0.9
            e_lo = lfo_env(n, ((0.155, 0.62, p0, "swell"), (0.31, 0.16, p0 + 1.1, "swell")), base=0.26)
            e_mid = lfo_env(n, ((0.155, 0.50, p0 + 0.35, "swell"),), base=0.18)
            e_hi = lfo_env(n, ((0.155, 0.40, p0 + 0.55, "swell"), (0.47, 0.18, p0, "swell")), base=0.10)
            _mix_noise(target, lo, e_lo, gain * 0.95)
            _mix_noise(target, mid, e_mid, gain * 0.38)
            _mix_noise(target, hi, e_hi, gain * 0.18)
    elif kind == "air":
        for ch, target in ((0, master_l), (1, master_r)):
            mid = tiled_band_noise(n, seed + 31, 900, 5200, ch)
            hi = tiled_band_noise(n, seed + 32, 4200, 11000, ch)
            env = lfo_env(n, ((0.061, 0.30, 0.2 + ch, "tremolo"), (0.17, 0.14, 1.4 + ch, "swell")), base=0.78)
            env2 = lfo_env(n, ((0.11, 0.35, 2.1 + ch, "tremolo"),), base=0.75)
            _mix_noise(target, mid, env, gain)
            _mix_noise(target, hi, env2, gain * 0.22)
    elif kind == "crackle":
        for ch, target in ((0, master_l), (1, master_r)):
            hiss = tiled_band_noise(n, seed + 41, 600, 4500, ch)
            env = lfo_env(n, ((0.07, 0.15, 0.9 * ch, "tremolo"),), base=1.0)
            _mix_noise(target, hiss, env, gain)
        _add_pops(master_l, master_r, random.Random(seed + 92), gain * 2.2, dur)
    elif kind == "city":
        for ch, target in ((0, master_l), (1, master_r)):
            low = tiled_band_noise(n, seed + 51, 35, 230, ch)
            mid = tiled_band_noise(n, seed + 52, 300, 1900, ch)
            hi = tiled_band_noise(n, seed + 53, 2300, 6000, ch)
            e1 = lfo_env(n, ((0.073, 0.38, 0.3 + ch, "tremolo"), (0.19, 0.12, 1.1, "swell")), base=0.62)
            e2 = lfo_env(n, ((0.098, 0.52, 2.0 + ch * 0.7, "swell"),), base=0.28)
            e3 = lfo_env(n, ((0.14, 0.45, 1.3 + ch, "swell"), (0.31, 0.2, 0.5, "tremolo")), base=0.22)
            _mix_noise(target, low, e1, gain * 0.95)
            _mix_noise(target, mid, e2, gain * 0.42)
            _mix_noise(target, hi, e3, gain * 0.15)
    elif kind == "wind":
        for ch, target in ((0, master_l), (1, master_r)):
            mid = tiled_band_noise(n, seed + 61, 260, 2500, ch)
            hi = tiled_band_noise(n, seed + 62, 2500, 7200, ch)
            env = lfo_env(n, ((0.057, 0.52, 0.2 + ch * 0.8, "swell"), (0.131, 0.28, 1.7 + ch, "swell")), base=0.24)
            env2 = lfo_env(n, ((0.083, 0.50, 1.0 + ch, "swell"),), base=0.15)
            _mix_noise(target, mid, env, gain)
            _mix_noise(target, hi, env2, gain * 0.20)
    elif kind == "night":
        for ch, target in ((0, master_l), (1, master_r)):
            hi = tiled_band_noise(n, seed + 71, 1400, 6000, ch)
            lo = tiled_band_noise(n, seed + 72, 70, 320, ch)
            env = lfo_env(n, ((0.047, 0.35, 0.6 + ch, "tremolo"), (0.13, 0.2, 2.2, "swell")), base=0.72)
            env_lo = lfo_env(n, ((0.061, 0.4, 1.2 + ch, "tremolo"),), base=0.65)
            _mix_noise(target, hi, env, gain * 0.65)
            _mix_noise(target, lo, env_lo, gain * 0.55)
    else:
        raise ValueError("unknown texture kind: %r" % (kind,))


# --- harmony helpers ------------------------------------------------------

# All qualities include at least five stacked chord tones so that the lush
# [0, 1, 3, 4] (root / third / seventh / ninth) pad voicing always works.
QUAL = {
    "m9": [0, 3, 7, 10, 14],
    "maj9": [0, 4, 7, 11, 14],
    "69": [0, 4, 7, 9, 14],
    "9sus": [0, 5, 7, 10, 14],
    "add9": [0, 4, 7, 12, 14],
    "add9m": [0, 3, 7, 12, 14],
    "sus2": [0, 2, 7, 12, 14],
    "m11": [0, 3, 7, 10, 14, 17],
    "M7#11": [0, 4, 7, 11, 14, 18],
}

SCALES = {
    "major": [0, 2, 4, 5, 7, 9, 11],
    "minor": [0, 2, 3, 5, 7, 8, 10],
    "dorian": [0, 2, 3, 5, 7, 9, 10],
}

TOTAL_BARS = 16


def chord_info(track, bar):
    cb = track.get("chord_bars", 1)
    off, qual = track["progression"][(bar // cb) % len(track["progression"])]
    return off, qual, QUAL[qual]


def chord_base_pc(track, bar):
    off, _, _ = chord_info(track, bar)
    return (track["root_pc"] + off) % 12


def pick_voicing(ivs, voicing):
    if not voicing:
        return list(ivs)
    picks = [ivs[i] for i in voicing if i < len(ivs)]
    if len(picks) < 2:
        return list(ivs)
    return picks


def add_pad_layer(L, R, track, cfg, seed_off=0):
    _assets_ready()
    spb = 60.0 / track["bpm"]
    cb = track.get("chord_bars", 1)
    table = TABLES[cfg["table"]]
    rng = random.Random(track["seed"] + 100 + seed_off)
    bars = cfg.get("bars", (0, TOTAL_BARS - 1))
    spread = cfg.get("spread", 0.4)
    haas_ms = cfg.get("haas_ms", 0)
    haas_gain = cfg.get("haas_gain", 0.5)
    detune = cfg.get("detune", 4.0)
    octave = cfg.get("octave", 0)
    haas_notes = cfg.get("haas_notes", 2)
    for seg_bar in range(0, TOTAL_BARS, cb):
        if seg_bar < bars[0] or seg_bar > bars[1]:
            continue
        off, qual, ivs = chord_info(track, seg_bar)
        base_pc = (track["root_pc"] + off) % 12
        notes = pick_voicing(ivs, cfg.get("voicing"))
        dur_beats = 4.0 * cb
        start = int(seg_bar * 4.0 * spb * SR)
        n_notes = len(notes)
        for j, iv in enumerate(notes):
            midi = 48 + base_pc + iv + 12 * (octave + cfg.get("shift", 0))
            amp = cfg["gain"] * (cfg.get("top_boost", 1.0) if j == n_notes - 1 else 1.0)
            cents = detune * (1 if j % 2 else -1)
            buf = render_pad_note(_freq(midi), dur_beats * spb, cfg["attack"], cfg["release"], table,
                                  cfg.get("swell", 0.08), cfg.get("swell_hz", 0.11), rng, cents)
            pan = spread * ((2.0 * j / max(1, n_notes - 1)) - 1.0)
            mix_mono(L, R, buf, start, amp, pan)
            if haas_ms and j >= n_notes - haas_notes:
                mix_mono(L, R, buf, start + int(haas_ms * SR / 1000.0), amp * haas_gain, -pan)


def add_keys_layer(L, R, track, cfg, seed_off=0):
    _assets_ready()
    spb = 60.0 / track["bpm"]
    table = TABLES[cfg["table"]]
    rng = random.Random(track["seed"] + 200 + seed_off)
    bars = cfg.get("bars", (2, TOTAL_BARS - 3))
    spread = cfg.get("spread", 0.3)
    octave = cfg.get("octave", 0)
    decay = cfg.get("decay", 1.2)
    attack = cfg.get("attack", 0.004)
    gain = cfg["gain"]
    for bar in range(bars[0], bars[1] + 1):
        off, qual, ivs = chord_info(track, bar)
        base_pc = (track["root_pc"] + off) % 12
        notes = pick_voicing(ivs, cfg.get("voicing"))
        base = 60 + base_pc + 12 * octave
        for hit in cfg["hits"]:
            beat, dur_beats, vel = hit[0], hit[1], hit[2]
            every = hit[3] if len(hit) > 3 else 1
            if every > 1 and ((bar - bars[0]) % every) != 0:
                continue
            start = int((bar * 4.0 + beat) * spb * SR)
            for j, iv in enumerate(notes):
                midi = base + iv
                tone_vel = vel * (1.0 - 0.10 * (j / max(1, len(notes) - 1)))
                buf = render_keys_note(table, midi, dur_beats * spb, tone_vel, cfg, rng, decay, attack)
                pan = spread * ((2.0 * j / max(1, len(notes) - 1)) - 1.0)
                mix_mono(L, R, buf, start, gain, pan)
    # Optional soft tail chord after the active bars.
    tail = cfg.get("tail", False)
    if tail and bars[1] + 1 < TOTAL_BARS:
        bar = bars[1] + 1
        off, qual, ivs = chord_info(track, bar)
        base = 60 + (track["root_pc"] + off) % 12 + 12 * octave
        start = int(bar * 4.0 * spb * SR)
        for j, iv in enumerate(pick_voicing(ivs, cfg.get("voicing"))):
            buf = render_keys_note(table, base + iv, 2.0 * spb, 0.75, cfg, rng, decay, attack)
            mix_mono(L, R, buf, start, gain * 0.85, spread * ((2.0 * j / max(1, len(ivs) - 1)) - 1.0))


BASS_STYLES = {
    "long": [(0.0, 3.55, 0, 0.92)],
    "pulse": [(k * 0.5, 0.42, 0, 0.95 if k % 2 == 0 else 0.73) for k in range(8)],
    "drive": [(k * 0.5, 0.40, 0 if k < 7 else 12, 0.95 if k % 2 == 0 else 0.74) for k in range(8)],
    "sync": [(0.0, 1.05, 0, 0.95), (1.5, 0.65, 0, 0.78), (2.5, 1.15, 0, 0.9)],
    "boom": [(0.0, 0.9, 0, 0.95), (1.75, 0.45, 0, 0.70), (2.5, 1.0, 0, 0.88)],
    "bounce": [(0.0, 1.2, 0, 0.95), (1.5, 0.55, 0, 0.74), (2.5, 1.05, 7, 0.86)],
    "half": [(0.0, 1.65, 0, 0.92), (2.75, 0.9, 0, 0.76)],
    "chord": [(0.0, 0.0, 0, 0.9)],
}


def add_bass_layer(L, R, track, cfg):
    _assets_ready()
    spb = 60.0 / track["bpm"]
    cb = track.get("chord_bars", 1)
    bars = cfg.get("bars", (2, TOTAL_BARS - 3))
    style = cfg["style"]
    gain = cfg["gain"]
    rng = random.Random(track["seed"] + 300)
    base_oct = 36 + 12 * cfg.get("octave", 0)

    def play(midi, beat_abs, dur_beats, vel):
        start = int(beat_abs * spb * SR)
        dur_s = max(0.08, dur_beats * spb * cfg.get("gate", 1.0))
        buf = render_bass_note(midi, dur_s, cfg, rng)
        mix_mono(L, R, buf, start, gain * vel, 0.0)

    if style == "chord":
        for seg_bar in range(bars[0], bars[1] + 1, cb):
            off, qual, ivs = chord_info(track, seg_bar)
            base_pc = (track["root_pc"] + off) % 12
            midi = base_oct + base_pc
            play(midi, seg_bar * 4.0, 4.0 * cb * 0.96, cfg.get("vel", 0.9))
    else:
        for bar in range(bars[0], bars[1] + 1):
            base_pc = chord_base_pc(track, bar)
            for beat, dur_beats, semi, vel in BASS_STYLES[style]:
                midi = base_oct + base_pc + semi
                play(midi, bar * 4.0 + beat, dur_beats, vel * cfg.get("vel", 0.92))
    if cfg.get("tail", True):
        bar = bars[1] + 1
        if bar < TOTAL_BARS:
            base_pc = chord_base_pc(track, bar)
            play(base_oct + base_pc, bar * 4.0, cfg.get("tail_beats", 3.3), 0.78)


def _scale_note(track, deg, octave_off, base_octave):
    scale = SCALES[track["scale"]]
    return (60 + track["root_pc"] + 12 * (base_octave + octave_off)
            + scale[deg % 7] + 12 * (deg // 7))


def add_arp_layer(L, R, track, cfg, seed_off=0):
    _assets_ready()
    spb = 60.0 / track["bpm"]
    bars = cfg.get("bars", (6, TOTAL_BARS - 3))
    pattern = cfg["pattern"]
    rate = cfg.get("rate", len(pattern))
    step_s = (4.0 / rate) * spb
    rng = random.Random(track["seed"] + 400 + seed_off)
    layer_l = [0.0] * len(L)
    layer_r = [0.0] * len(R)
    # Short arp plucks are layered and delayed; the nearest-index 4096-point
    # table path (~58 dB below signal) is transparent enough there and much
    # faster than interpolating every sample.
    acfg = dict(cfg)
    acfg.setdefault("fast", True)
    gain = cfg["gain"]
    octave = cfg.get("octave", 0)
    swing = cfg.get("swing", 0.0)
    gate = cfg.get("gate", 0.92)
    accents = cfg.get("accent")
    for bar in range(bars[0], bars[1] + 1):
        off, qual, ivs = chord_info(track, bar)
        base = 60 + ((track["root_pc"] + off) % 12) + 12 * octave
        tones = []
        for o in range(2):
            tones.extend(base + iv + 12 * o for iv in ivs)
        tones.sort()
        for step, idx in enumerate(pattern):
            if idx is None or idx < 0:
                continue
            midi = tones[idx % len(tones)]
            beat = step * (4.0 / rate)
            if swing:
                if rate <= 8 and (step % 2 == 1):
                    beat += swing * 0.5
                elif rate > 8 and (step % 4 == 2):
                    beat += swing * 0.5
                elif rate > 8 and (step % 2 == 1):
                    beat += swing * 0.25 * 0.5
            vel = accents[step % len(accents)] if accents else 1.0
            vel *= 1.0 + rng.uniform(-0.05, 0.05)
            start = int((bar * 4.0 + beat) * spb * SR)
            buf = render_lead_note(midi, step_s * gate, vel, acfg, rng)
            pan = cfg.get("pan", 0.0) * (1 if step % 2 else -1)
            mix_mono(layer_l, layer_r, buf, start, gain, pan)
    if cfg.get("echo", 0.0) > 0.0:
        add_echo(layer_l, layer_r, cfg.get("delay_beats", 0.5) * spb,
                 cfg.get("fb", 0.35), cfg.get("reps", 2), cfg["echo"], cross=cfg.get("cross", True))
    mix_layer(L, R, layer_l, layer_r, 1.0)


def add_lead_layer(L, R, track, cfg, melody, seed_off=0):
    _assets_ready()
    spb = 60.0 / track["bpm"]
    rng = random.Random(track["seed"] + 500 + seed_off)
    layer_l = [0.0] * len(L)
    layer_r = [0.0] * len(R)
    gain = cfg["gain"]
    base_oct = cfg.get("octave", -1)
    for item in melody:
        deg, oct_off, start_beat, dur_beats, vel = item
        midi = _scale_note(track, deg, oct_off, base_oct)
        start = int(start_beat * spb * SR)
        buf = render_lead_note(midi, dur_beats * spb, vel, cfg, rng)
        mix_mono(layer_l, layer_r, buf, start, gain, cfg.get("pan", 0.0))
    if cfg.get("octave_double"):
        # Soft upper octave shadow for lift in the final section (only items with oct_off >= 1).
        for item in melody:
            deg, oct_off, start_beat, dur_beats, vel = item
            if oct_off < 1:
                continue
            midi = _scale_note(track, deg, oct_off + 1, base_oct) + 12
            buf = render_lead_note(midi, dur_beats * spb, vel, cfg, rng)
            mix_mono(layer_l, layer_r, buf, int(start_beat * spb * SR), gain * 0.25, -cfg.get("pan", 0.0))
    if cfg.get("echo", 0.0) > 0.0:
        add_echo(layer_l, layer_r, cfg.get("delay_beats", 0.75) * spb,
                 cfg.get("fb", 0.32), cfg.get("reps", 2), cfg["echo"], cross=True)
    mix_layer(L, R, layer_l, layer_r, 1.0)


# --- drum sequencing ------------------------------------------------------

DRUM_PATTERNS = {
    "electric": {
        "swing": 0.0,
        "hits": {
            "kick": [(0, 0.95), (8, 0.86)],
            "clap": [(4, 0.50), (12, 0.55)],
            "hat": [(2, 0.32), (6, 0.42), (10, 0.32), (14, 0.46)],
            "shaker": [(i, 0.36 if i % 4 == 0 else 0.20) for i in range(16)],
        },
        "light": ["hat", "shaker"],
        "fill": {"snare": [(13, 0.22), (14, 0.30), (15, 0.40)]},
    },
    "lofi": {
        "swing": 0.16,
        "hits": {
            "kick": [(0, 0.95), (7, 0.55), (10, 0.72)],
            "snare": [(4, 0.62), (12, 0.66)],
            "hat": [(0, 0.45), (2, 0.30), (4, 0.42), (6, 0.28), (8, 0.45), (10, 0.30), (12, 0.42), (14, 0.30)],
            "shaker": [(3, 0.46), (7, 0.36), (11, 0.46), (15, 0.52)],
            "rim": [(6, 0.42)],
        },
        "light": ["hat", "shaker", "rim"],
        "fill": {"snare_soft": [(13, 0.25), (14, 0.32), (15, 0.42)]},
    },
    "half": {
        "swing": 0.14,
        "hits": {
            "kick": [(0, 0.95), (6, 0.55), (10, 0.78)],
            "snare": [(8, 0.72)],
            "hat": [(0, 0.42), (2, 0.28), (4, 0.40), (6, 0.26), (8, 0.42), (10, 0.28), (12, 0.40), (14, 0.28)],
            "shaker": [(1, 0.34), (5, 0.42), (7, 0.40), (11, 0.34), (13, 0.42), (15, 0.48)],
            "rim": [(4, 0.36)],
        },
        "light": ["hat", "shaker", "rim"],
        "fill": {"snare_soft": [(13, 0.24), (14, 0.32), (15, 0.40)]},
    },
    "brush": {
        "swing": 0.18,
        "hits": {
            "kick": [(0, 0.80), (10, 0.62)],
            "rim": [(4, 0.50), (12, 0.56)],
            "hat": [(0, 0.36), (2, 0.26), (4, 0.34), (6, 0.24), (8, 0.36), (10, 0.26), (12, 0.34), (14, 0.26)],
            "shaker": [(i, 0.36 if i % 4 == 2 else 0.20) for i in range(16)],
            "brush": [(12, 0.5)],
        },
        "light": ["hat", "shaker", "rim"],
        "fill": {"snare_soft": [(14, 0.26), (15, 0.34)]},
    },
    "glass": {
        "swing": 0.05,
        "hits": {
            "kick": [(0, 0.85), (11, 0.55)],
            "clap": [(8, 0.38)],
            "tick": [(3, 0.42), (6, 0.34), (13, 0.40), (15, 0.32)],
            "hat": [(2, 0.26), (6, 0.22), (10, 0.26), (14, 0.26)],
            "shaker": [(1, 0.30), (5, 0.26), (9, 0.30), (13, 0.26)],
            "rim": [(4, 0.30)],
        },
        "light": ["hat", "shaker", "tick", "rim"],
        "fill": {"tick": [(12.5, 0.34), (14.5, 0.38), (15.5, 0.42)]},
    },
    "heart": {
        "swing": 0.10,
        "hits": {
            "kick": [(0, 0.72), (10, 0.52)],
            "rim": [(8, 0.30)],
            "hat": [(4, 0.24), (12, 0.22)],
            "shaker": [(2, 0.34), (6, 0.28), (10, 0.30), (14, 0.36)],
        },
        "light": ["hat", "shaker"],
        "fill": {},
    },
    "wave": {
        "swing": 0.12,
        "hits": {
            "kick": [(0, 0.55), (8, 0.40)],
            "shaker": [(2, 0.42), (6, 0.34), (10, 0.42), (14, 0.48)],
            "rim": [(12, 0.24)],
        },
        "light": ["shaker"],
        "fill": {},
    },
    "four": {
        "swing": 0.0,
        "hits": {
            "kick": [(0, 0.90), (4, 0.82), (8, 0.90), (12, 0.82)],
            "clap": [(4, 0.42), (12, 0.46)],
            "hat": [(2, 0.30), (6, 0.38), (10, 0.30), (14, 0.40)],
            "ohat": [(14, 0.36)],
            "shaker": [(i, 0.34 if i % 4 == 0 else 0.20) for i in range(16)],
        },
        "light": ["hat", "shaker"],
        "fill": {"snare_soft": [(13, 0.22), (14, 0.28), (15, 0.36)]},
    },
}

DRUM_PAN = {
    "kick": 0.0, "kick_soft": 0.0, "snare": 0.05, "snare_soft": 0.05, "clap": 0.0,
    "clap_soft": 0.0, "hat": 0.28, "ohat": 0.34, "shaker": -0.30, "rim": 0.38,
    "tick": -0.36, "tom": -0.18, "brush": -0.10, "crash": 0.22,
}


def render_drums(L, R, track, cfg):
    _assets_ready()
    style_name = cfg["style"]
    if style_name == "none":
        return
    spec = DRUM_PATTERNS[style_name]
    spb = 60.0 / track["bpm"]
    rng = random.Random(track["seed"] + 600)
    bars = cfg.get("bars", (2, TOTAL_BARS - 3))
    swing = cfg.get("swing", spec.get("swing", 0.0))
    mix = cfg.get("mix", {})
    soft_kick = cfg.get("soft_kick", False)
    soft_clap = cfg.get("soft_clap", False)
    fills = cfg.get("fills", True)
    crash_on = cfg.get("crash", True)
    inst_map = {
        "kick": "kick_soft" if soft_kick else "kick",
        "snare": "snare_soft" if cfg.get("soft_snare", False) else "snare",
        "snare_soft": "snare_soft",
        "clap": "clap_soft" if soft_clap else "clap",
        "hat": "hat", "ohat": "ohat", "shaker": "shaker", "rim": "rim",
        "tick": "tick", "tom": "tom", "brush": "brush", "crash": "crash",
    }

    def swing_offset(step, grid_swing):
        if not grid_swing:
            return 0.0
        if step % 4 == 2:
            return grid_swing * 0.5
        if step % 2 == 1:
            return grid_swing * 0.125
        return 0.0

    def struck(inst, step, vel, bar, silent=False):
        bank_name = inst_map.get(inst, inst)
        g = mix.get(inst, 0.0)
        if g <= 0.0:
            return
        bank = DRUM_BANK.get(bank_name)
        if not bank:
            return
        beat = bar * 4.0 + step * 0.25 + swing_offset(step, swing if inst in ("hat", "shaker", "rim", "tick", "clap", "snare", "snare_soft", "ohat", "brush") else swing * 0.6)
        t = beat * spb + rng.uniform(-0.004, 0.004)
        v = vel * (1.0 + rng.uniform(-0.06, 0.06))
        pan = DRUM_PAN.get(inst, 0.0) + rng.uniform(-0.03, 0.03)
        buf = bank[rng.randrange(len(bank))]
        # velocity shaping (simple linear scale; hits stay peak-normalised in the bank)
        if abs(v - 1.0) > 1e-6:
            buf = [x * v for x in buf]
        mix_mono(L, R, buf, int(t * SR), g, pan)

    # crash at each 4-bar section start
    if crash_on and mix.get("crash", 0.0) > 0:
        for bar in range(bars[0], bars[1] + 1):
            if (bar - bars[0]) % 4 == 0:
                struck("crash", 0, 0.75, bar)

    for bar in range(TOTAL_BARS):
        if bars[0] <= bar <= bars[1]:
            is_fill = fills and (bar - bars[0]) % 4 == 3
            for inst, pat in spec["hits"].items():
                for step, vel in pat:
                    if is_fill and inst in ("shaker",) and step >= 12:
                        continue
                    if inst == "ohat" and (bar - bars[0]) % 2 == 0:
                        continue
                    struck(inst, step, vel, bar)
            if is_fill:
                for inst, pat in spec.get("fill", {}).items():
                    for step, vel in pat:
                        struck(inst, step, vel, bar)
            # a quiet open-hat lift at the end of every second bar
            if style_name in ("electric", "four") and bar % 2 == 1 and not is_fill:
                struck("ohat", 14, 0.28, bar)
        elif bar == bars[0] - 1 and cfg.get("light_intro", True):
            for inst, pat in spec["hits"].items():
                if inst in spec["light"]:
                    for step, vel in pat:
                        struck(inst, step, vel * 0.62, bar)
        elif bar == bars[1] + 1 and cfg.get("light_outro", True):
            for inst, pat in spec["hits"].items():
                if inst in spec["light"]:
                    for step, vel in pat:
                        struck(inst, step, vel * 0.5, bar)


# ==========================================================================
# SECTION 2 - COMPOSITIONS (all original, hand-written for this app)
# ==========================================================================

TRACKS = [
    {
        "stem": "neon_rain", "title": "霓虹雨夜", "artist": "RoyM实验室", "album": "午夜频率",
        "duration": 46.0, "bpm": 84.0, "root_pc": 6, "scale": "minor", "chord_bars": 1,
        "progression": [(0, "m9"), (8, "maj9"), (3, "69"), (10, "9sus"),
                        (0, "m9"), (8, "maj9"), (3, "add9"), (10, "9sus")],
        "seed": 1101, "subtitle": "F# minor · 84 BPM · chillwave",
        "pad": {"table": "warm", "gain": 0.055, "attack": 0.9, "release": 1.8,
                "voicing": [0, 1, 3, 4], "spread": 0.42, "haas_ms": 11, "haas_gain": 0.45,
                "detune": 4.0, "swell": 0.10, "swell_hz": 0.13},
        "keys": {"table": "epiano", "gain": 0.042, "bars": (2, 13), "decay": 1.4,
                 "hits": [(0.0, 1.4, 0.85), (2.5, 1.1, 0.65)], "voicing": [0, 1, 2, 4],
                 "spread": 0.32, "octave": 0, "tail": False},
        "bass": {"style": "pulse", "gain": 0.27, "bars": (2, 13), "attack": 0.005, "decay": 0.18,
                 "sustain": 0.68, "release": 0.07, "drive": 0.25, "tail": True, "tail_beats": 3.0},
        "arp": {"type": "pluck", "gain": 0.062, "pattern": [0, 2, 4, 2, 1, 3, 5, 3], "rate": 8,
                "octave": 0, "decay": 0.75, "attack": 0.004, "gate": 0.95,
                "accents": [1.0, 0.72, 0.82, 0.72, 0.92, 0.72, 0.82, 0.72], "bars": (6, 13),
                "delay_beats": 0.75, "fb": 0.34, "reps": 2, "echo": 0.32, "pan": 0.25},
        "lead": {"type": "bell", "table": "bell", "gain": 0.12, "decay": 1.6, "attack": 0.004,
                 "octave": -1, "echo": 0.28, "delay_beats": 0.75, "fb": 0.32, "reps": 2},
        "melody": [
            (4, 0, 8, 1.5, 0.95), (2, 0, 10, 1, 0.80), (0, 0, 11, 1, 0.75), (7, 0, 12, 2, 0.90),
            (4, 0, 14.5, 1.5, 0.85), (3, 0, 16, 1, 0.80), (2, 0, 17, 1.75, 0.82), (4, 0, 20, 1, 0.80),
            (7, 0, 21, 1.5, 0.88), (9, 0, 22.5, 1.5, 0.90),
            (9, 0, 24, 1.5, 0.95), (7, 0, 26, 1, 0.82), (6, 0, 27, 1, 0.80), (4, 0, 28, 2, 0.90),
            (6, 0, 30.5, 1.5, 0.82), (4, 0, 32, 1, 0.80), (2, 0, 33, 2, 0.85), (0, 0, 36, 1, 0.78),
            (2, 0, 37, 1, 0.80), (4, 0, 38, 2, 0.90),
            (4, 0, 40, 1.5, 0.92), (2, 0, 42, 1, 0.80), (4, 0, 43, 1, 0.80), (7, 0, 44, 2, 0.90),
            (9, 0, 46.5, 1.5, 0.90), (11, 0, 48, 1, 0.92), (9, 0, 49, 2, 0.86), (7, 0, 52, 1, 0.80),
            (4, 0, 53, 1, 0.80), (2, 0, 54, 2, 0.85),
        ],
        "drums": {"style": "electric", "bars": (2, 13), "soft_clap": True, "fills": True,
                  "light_intro": True, "light_outro": True, "crash": True,
                  "mix": {"kick": 0.46, "clap": 0.15, "snare": 0.10, "hat": 0.050, "shaker": 0.030,
                          "ohat": 0.040, "crash": 0.028}},
        "texture": {"kind": "rain", "gain": 0.10},
        "aecho": "0.86:0.9:61|107|173|241:0.24|0.18|0.13|0.09",
    },
    {
        "stem": "ocean_4am", "title": "凌晨四点的海", "artist": "林间电波", "album": "潮汐来信",
        "duration": 54.0, "bpm": 72.0, "root_pc": 11, "scale": "minor", "chord_bars": 2,
        "progression": [(0, "m9"), (8, "maj9"), (3, "maj9"), (10, "add9"),
                        (0, "m9"), (8, "maj9"), (3, "69"), (10, "sus2")],
        "seed": 1202, "subtitle": "B minor · 72 BPM · ambient",
        "pad": {"table": "string", "gain": 0.050, "attack": 1.6, "release": 2.8,
                "voicing": [0, 1, 2, 3, 4], "spread": 0.40, "haas_ms": 13, "haas_gain": 0.50,
                "detune": 4.0, "swell": 0.12, "swell_hz": 0.09},
        "pad2": {"table": "glass", "gain": 0.018, "attack": 2.0, "release": 2.6,
                 "voicing": [3, 4], "octave": 1, "bars": (6, 15), "spread": 0.5, "haas_ms": 9,
                 "haas_gain": 0.5, "detune": 5.0, "swell": 0.14, "swell_hz": 0.12},
        "bass": {"style": "chord", "gain": 0.25, "bars": (2, 13), "attack": 0.06, "decay": 0.8,
                 "sustain": 0.82, "release": 0.25, "drive": 0.10, "tail": True, "tail_beats": 5.0},
        "arp": {"type": "pluck", "gain": 0.050, "pattern": [0, 2, 4, 2, 1, 3, 5, 2], "rate": 8,
                "octave": -1, "decay": 0.95, "attack": 0.006, "gate": 0.9,
                "accents": [1.0, 0.70, 0.80, 0.70, 0.90, 0.70, 0.80, 0.72], "bars": (4, 13),
                "delay_beats": 0.75, "fb": 0.36, "reps": 2, "echo": 0.34, "pan": 0.28},
        "lead": {"type": "fm_epiano", "gain": 0.145, "index": 1.0, "idx_decay": 0.28, "decay": 1.9,
                 "tail": 1.0, "octave": -1, "echo": 0.30, "delay_beats": 1.0, "fb": 0.34, "reps": 2},
        "melody": [
            (4, 0, 8, 2.5, 0.88), (2, 0, 12, 2, 0.80), (0, 0, 14.5, 1.5, 0.75), (3, 0, 16, 2, 0.82),
            (4, 0, 18.5, 2.25, 0.86), (7, 0, 21.5, 2, 0.82),
            (7, 0, 24, 2.5, 0.90), (6, 0, 27, 1.5, 0.78), (4, 0, 28.5, 2, 0.82), (2, 0, 31, 2.5, 0.80),
            (4, 0, 34, 1.5, 0.84), (6, 0, 36, 1.5, 0.80), (7, 0, 38, 2, 0.86),
            (4, 0, 40, 2.25, 0.86), (7, 0, 43, 2, 0.85), (9, 0, 45.5, 2, 0.90), (7, 0, 48, 2.5, 0.83),
            (4, 0, 51, 2, 0.80), (2, 0, 53.5, 2, 0.78),
        ],
        "drums": {"style": "wave", "bars": (6, 13), "soft_kick": True, "fills": False,
                  "light_intro": True, "light_outro": True, "crash": True,
                  "mix": {"kick": 0.22, "shaker": 0.032, "rim": 0.030, "crash": 0.020}},
        "texture": {"kind": "waves", "gain": 0.14},
        "aecho": "0.90:0.92:83|137|211|307:0.26|0.20|0.15|0.10",
    },
    {
        "stem": "cloud_walk", "title": "云端散步", "artist": "NOVA", "album": "漂浮日记",
        "duration": 42.0, "bpm": 92.0, "root_pc": 3, "scale": "major", "chord_bars": 1,
        "progression": [(0, "maj9"), (9, "m9"), (5, "maj9"), (7, "add9"),
                        (0, "maj9"), (9, "m9"), (5, "69"), (7, "9sus")],
        "seed": 1303, "subtitle": "E♭ major · 92 BPM · soft chillhop",
        "pad": {"table": "warm", "gain": 0.050, "attack": 0.55, "release": 1.3,
                "voicing": [0, 1, 3, 4], "spread": 0.42, "haas_ms": 10, "haas_gain": 0.45,
                "detune": 3.0, "swell": 0.07, "swell_hz": 0.18},
        "keys": {"table": "epiano", "gain": 0.040, "bars": (2, 13), "decay": 0.9,
                 "hits": [(0.0, 1.1, 0.80), (2.5, 1.0, 0.70)],
                 "voicing": [0, 1, 2, 4], "spread": 0.32, "octave": 0, "tail": True},
        "bass": {"style": "bounce", "gain": 0.25, "bars": (2, 13), "attack": 0.006, "decay": 0.16,
                 "sustain": 0.65, "release": 0.08, "drive": 0.15, "tail": True, "tail_beats": 2.8},
        "arp": {"type": "kalimba", "gain": 0.052, "pattern": [0, 2, 4, 3, 1, 2, 4, 5], "rate": 8,
                "octave": -1, "decay": 0.55, "attack": 0.004, "gate": 0.9,
                "accents": [1.0, 0.70, 0.85, 0.70, 0.95, 0.70, 0.85, 0.72], "bars": (6, 13),
                "swing": 0.16, "delay_beats": 0.5, "fb": 0.30, "reps": 2, "echo": 0.26, "pan": 0.30},
        "lead": {"type": "kalimba", "gain": 0.12, "decay": 0.65, "attack": 0.004, "octave": 0,
                 "echo": 0.24, "delay_beats": 0.75, "fb": 0.28, "reps": 2},
        "melody": [
            (4, 0, 8, 0.9, 0.90), (2, 0, 9, 0.5, 0.75), (4, 0, 9.5, 0.9, 0.82), (7, 0, 11, 1, 0.88),
            (6, 0, 12, 1.4, 0.84), (4, 0, 14, 0.8, 0.80), (2, 0, 15, 0.9, 0.78), (0, 0, 16, 1.4, 0.85),
            (2, 0, 18, 0.5, 0.72), (4, 0, 18.5, 0.9, 0.80), (7, 0, 20, 0.9, 0.86), (9, 0, 21, 1, 0.88),
            (7, 0, 22, 1.5, 0.85),
            (9, 0, 24, 0.9, 0.90), (7, 0, 25.5, 0.9, 0.82), (6, 0, 26.5, 1.4, 0.84), (4, 0, 28, 0.8, 0.80),
            (7, 0, 29, 0.8, 0.82), (9, 0, 30, 1.4, 0.88), (11, 0, 32, 1, 0.90), (9, 0, 33.5, 1.4, 0.85),
            (7, 0, 35, 0.8, 0.80), (6, 0, 36, 0.9, 0.80), (4, 0, 37, 1.4, 0.84), (2, 0, 38.5, 1.4, 0.80),
            (4, 0, 40, 0.9, 0.90), (2, 0, 41, 0.5, 0.75), (4, 0, 41.5, 0.9, 0.82), (7, 0, 43, 1, 0.88),
            (9, 0, 44, 1.4, 0.90), (11, 0, 46, 0.9, 0.90), (9, 0, 47, 0.8, 0.82), (7, 0, 48, 1.4, 0.86),
            (6, 0, 50, 0.8, 0.80), (4, 0, 51, 0.8, 0.80), (7, 0, 52, 0.9, 0.85), (9, 0, 53, 1, 0.86),
            (7, 0, 54, 1.5, 0.85),
        ],
        "drums": {"style": "brush", "bars": (2, 13), "swing": 0.18, "fills": True,
                  "light_intro": True, "light_outro": True, "crash": True,
                  "mix": {"kick": 0.38, "rim": 0.085, "hat": 0.042, "shaker": 0.030, "brush": 0.090,
                          "snare_soft": 0.080, "crash": 0.025}},
        "texture": {"kind": "air", "gain": 0.06},
        "aecho": "0.85:0.9:47|79|131:0.20|0.14|0.09",
    },
    {
        "stem": "glass_planet", "title": "玻璃星球", "artist": "RoyM实验室", "album": "午夜频率",
        "duration": 48.5, "bpm": 80.0, "root_pc": 8, "scale": "minor", "chord_bars": 1,
        "progression": [(0, "m9"), (8, "maj9"), (3, "maj9"), (10, "add9"),
                        (0, "m9"), (8, "69"), (3, "M7#11"), (10, "sus2")],
        "seed": 1404, "subtitle": "G# minor · 80 BPM · crystalline",
        "pad": {"table": "glass", "gain": 0.052, "attack": 1.0, "release": 2.2,
                "voicing": [0, 1, 3, 4], "spread": 0.44, "haas_ms": 12, "haas_gain": 0.50,
                "detune": 5.0, "swell": 0.10, "swell_hz": 0.14},
        "pad2": {"table": "glass", "gain": 0.020, "attack": 1.5, "release": 2.2,
                 "voicing": [3, 4], "octave": 1, "bars": (6, 15), "spread": 0.5, "haas_ms": 9,
                 "haas_gain": 0.5, "detune": 7.0, "swell": 0.16, "swell_hz": 0.19},
        "keys": {"table": "vibes", "gain": 0.040, "bars": (2, 13), "decay": 1.3,
                 "hits": [(0.0, 1.6, 0.80), (2.75, 1.2, 0.55)], "voicing": [0, 1, 2, 3, 4],
                 "spread": 0.36, "octave": 0, "tail": False},
        "bass": {"style": "sync", "gain": 0.25, "bars": (2, 13), "attack": 0.006, "decay": 0.2,
                 "sustain": 0.70, "release": 0.08, "drive": 0.2, "tail": True, "tail_beats": 3.0},
        "arp": {"type": "pluck", "table": "glass", "gain": 0.050,
                "pattern": [0, 2, 4, 6, 2, 4, 3, 5, 1, 3, 5, 7, 3, 5, 4, 6], "rate": 16, "octave": -1,
                "decay": 0.45, "attack": 0.003, "gate": 0.9,
                "accents": [1.0, 0.62, 0.78, 0.62, 0.88, 0.62, 0.78, 0.62,
                            0.95, 0.62, 0.78, 0.62, 0.88, 0.62, 0.78, 0.65],
                "bars": (6, 13), "swing": 0.06, "delay_beats": 0.5, "fb": 0.38, "reps": 2,
                "echo": 0.30, "pan": 0.32},
        "lead": {"type": "fm_glass", "gain": 0.115, "ratio": 2.0, "index": 1.9, "idx_decay": 0.55,
                 "decay": 2.0, "tail": 1.0, "octave": -1, "echo": 0.32, "delay_beats": 0.75,
                 "fb": 0.34, "reps": 2},
        "melody": [
            (4, 0, 8, 1, 0.88), (7, 0, 9, 1, 0.86), (9, 0, 10, 1.5, 0.90), (7, 0, 12, 0.5, 0.78),
            (4, 0, 12.5, 0.5, 0.78), (6, 0, 13, 1, 0.82), (4, 0, 14, 2, 0.85), (2, 0, 16, 1, 0.80),
            (3, 0, 17, 1, 0.80), (4, 0, 18, 1.5, 0.86), (7, 0, 20, 1, 0.86), (9, 0, 21, 1, 0.88),
            (11, 0, 22, 2, 0.90),
            (11, 0, 24, 1.5, 0.92), (9, 0, 26, 1, 0.85), (7, 0, 27, 1.5, 0.86), (6, 0, 29, 0.5, 0.78),
            (7, 0, 29.5, 0.5, 0.80), (9, 0, 30, 2, 0.88), (7, 0, 32, 1, 0.82), (6, 0, 33, 1, 0.80),
            (4, 0, 34, 1.5, 0.84), (2, 0, 36, 1, 0.80), (4, 0, 37, 1, 0.82), (7, 0, 38, 2, 0.88),
            (4, 0, 40, 1, 0.88), (7, 0, 41, 1, 0.86), (9, 0, 42, 1.5, 0.90), (7, 0, 44, 0.5, 0.80),
            (4, 0, 44.5, 0.5, 0.80), (6, 0, 45, 1, 0.84), (4, 0, 46, 2, 0.86), (7, 0, 48, 1, 0.84),
            (9, 0, 49, 1, 0.86), (11, 0, 50, 1.5, 0.90), (9, 0, 52, 1, 0.86), (7, 0, 53, 1, 0.84),
            (4, 0, 54, 2, 0.86),
        ],
        "drums": {"style": "glass", "bars": (2, 13), "swing": 0.05, "soft_clap": True, "fills": True,
                  "light_intro": True, "light_outro": True, "crash": True,
                  "mix": {"kick": 0.40, "clap": 0.074, "tick": 0.040, "hat": 0.032, "shaker": 0.028,
                          "rim": 0.048, "crash": 0.024}},
        "texture": [{"kind": "air", "gain": 0.05}, {"kind": "night", "gain": 0.035}],
        "aecho": "0.86:0.9:67|113|181|269:0.24|0.18|0.13|0.09",
    },
    {
        "stem": "summer_radio", "title": "夏末电台", "artist": "林间电波", "album": "潮汐来信",
        "duration": 45.5, "bpm": 86.0, "root_pc": 2, "scale": "major", "chord_bars": 1,
        "progression": [(0, "maj9"), (9, "m9"), (5, "maj9"), (7, "9sus"),
                        (0, "maj9"), (9, "m9"), (5, "69"), (7, "add9")],
        "seed": 1505, "subtitle": "D major · 86 BPM · lo-fi",
        "pad": {"table": "choir", "gain": 0.050, "attack": 0.75, "release": 1.5,
                "voicing": [0, 1, 3, 4], "spread": 0.40, "haas_ms": 11, "haas_gain": 0.45,
                "detune": 4.0, "swell": 0.08, "swell_hz": 0.15},
        "keys": {"table": "epiano", "gain": 0.046, "bars": (2, 13), "decay": 1.1,
                 "hits": [(0.0, 1.3, 0.85), (2.5, 1.1, 0.70)],
                 "voicing": [0, 1, 2, 4], "spread": 0.34, "octave": 0, "tail": True},
        "bass": {"style": "boom", "gain": 0.27, "bars": (2, 13), "attack": 0.006, "decay": 0.2,
                 "sustain": 0.68, "release": 0.09, "drive": 0.2, "tail": True, "tail_beats": 3.0},
        "lead": {"type": "vibes", "gain": 0.125, "decay": 1.8, "attack": 0.006, "octave": -1,
                 "echo": 0.25, "delay_beats": 0.75, "fb": 0.30, "reps": 2},
        "melody": [
            (4, 0, 8, 1, 0.88), (2, 0, 9, 1, 0.80), (0, 0, 10, 1.5, 0.82), (2, 0, 12, 1, 0.80),
            (4, 0, 13, 1, 0.82), (7, 0, 14, 2, 0.90), (6, 0, 16, 1, 0.80), (4, 0, 17, 1, 0.82),
            (2, 0, 18, 1.5, 0.82), (0, 0, 20, 1, 0.78), (2, 0, 21, 1, 0.80), (4, 0, 22, 2, 0.86),
            (9, 0, 24, 1.5, 0.90), (7, 0, 26, 1, 0.82), (6, 0, 27, 1, 0.80), (4, 0, 28, 1.5, 0.84),
            (6, 0, 30, 0.5, 0.74), (7, 0, 30.5, 1.5, 0.84), (4, 0, 32, 1, 0.80), (2, 0, 33, 1, 0.80),
            (4, 0, 34, 2, 0.86), (7, 0, 36, 1, 0.84), (9, 0, 37, 1, 0.86), (11, 0, 38, 2, 0.90),
            (4, 0, 40, 1, 0.86), (2, 0, 41, 1, 0.80), (0, 0, 42, 1.5, 0.82), (2, 0, 44, 1, 0.80),
            (4, 0, 45, 1, 0.82), (7, 0, 46, 1.5, 0.88), (6, 0, 48, 1, 0.80), (4, 0, 49, 1, 0.82),
            (2, 0, 50, 1.5, 0.82), (7, 0, 52, 1, 0.84), (9, 0, 53, 1, 0.86), (4, 0, 54, 2, 0.86),
        ],
        "drums": {"style": "lofi", "bars": (2, 13), "swing": 0.16, "fills": True,
                  "light_intro": True, "light_outro": True, "crash": True,
                  "mix": {"kick": 0.44, "snare": 0.14, "snare_soft": 0.12, "clap": 0.06, "hat": 0.046,
                          "shaker": 0.030, "rim": 0.040, "crash": 0.022}},
        "texture": {"kind": "crackle", "gain": 0.055},
        "aecho": "0.86:0.9:53|91|137:0.20|0.14|0.10",
    },
    {
        "stem": "moonlight", "title": "月光失眠", "artist": "NOVA", "album": "漂浮日记",
        "duration": 52.5, "bpm": 74.0, "root_pc": 0, "scale": "minor", "chord_bars": 2,
        "progression": [(0, "m9"), (8, "maj9"), (3, "maj9"), (10, "add9"),
                        (0, "m9"), (8, "maj9"), (3, "69"), (10, "sus2")],
        "seed": 1606, "subtitle": "C minor · 74 BPM · nocturnal ambient",
        "pad": {"table": "choir", "gain": 0.052, "attack": 1.7, "release": 2.8,
                "voicing": [0, 1, 2, 3, 4], "spread": 0.42, "haas_ms": 13, "haas_gain": 0.50,
                "detune": 4.0, "swell": 0.12, "swell_hz": 0.09},
        "pad2": {"table": "glass", "gain": 0.018, "attack": 2.0, "release": 2.6,
                 "voicing": [3, 4], "octave": 1, "bars": (6, 15), "spread": 0.5, "haas_ms": 9,
                 "haas_gain": 0.5, "detune": 6.0, "swell": 0.14, "swell_hz": 0.11},
        "keys": {"table": "epiano", "gain": 0.045, "bars": (2, 13), "decay": 1.7,
                 "hits": [(0.0, 2.6, 0.80), (2.5, 1.2, 0.50)], "voicing": [0, 1, 2, 4],
                 "spread": 0.32, "octave": 0, "tail": False},
        "bass": {"style": "chord", "gain": 0.24, "bars": (2, 13), "attack": 0.05, "decay": 0.7,
                 "sustain": 0.80, "release": 0.25, "drive": 0.10, "tail": True, "tail_beats": 5.0},
        "arp": {"type": "vibes", "gain": 0.042, "pattern": [0, None, 2, 4, None, 3, 5, None], "rate": 8,
                "octave": 0, "decay": 1.6, "attack": 0.006, "gate": 0.9,
                "accents": [1.0, 0.70, 0.85, 0.70, 0.90, 0.70, 0.85, 0.70], "bars": (6, 13),
                "delay_beats": 1.0, "fb": 0.38, "reps": 2, "echo": 0.34, "pan": 0.30},
        "lead": {"type": "fm_epiano", "gain": 0.135, "index": 1.0, "idx_decay": 0.30, "decay": 2.1,
                 "tail": 1.2, "octave": -1, "echo": 0.32, "delay_beats": 1.0, "fb": 0.36, "reps": 2},
        "melody": [
            (4, 0, 8, 2, 0.86), (7, 0, 10, 2, 0.88), (4, 0, 12, 1, 0.78), (3, 0, 13, 1, 0.76),
            (2, 0, 14, 2, 0.82), (0, 0, 16, 2, 0.80), (2, 0, 18, 1, 0.76), (4, 0, 19, 1, 0.80),
            (3, 0, 20, 2, 0.82), (7, 0, 22, 2, 0.86),
            (7, 0, 24, 1.5, 0.86), (9, 0, 25.5, 1.5, 0.88), (4, 0, 27, 2, 0.84), (6, 0, 29, 1, 0.80),
            (4, 0, 30, 2, 0.84), (2, 0, 32, 2, 0.80), (0, 0, 34, 1, 0.76), (2, 0, 35, 1, 0.78),
            (3, 0, 36, 2, 0.82), (4, 0, 38, 2, 0.84),
            (4, 0, 40, 2, 0.86), (7, 0, 42, 2, 0.88), (9, 0, 44, 1, 0.84), (7, 0, 45, 1, 0.82),
            (4, 0, 46, 2, 0.82), (2, 0, 48, 2, 0.80), (0, 0, 50, 1, 0.76), (2, 0, 51, 1, 0.78),
            (4, 0, 52, 2, 0.84), (3, 0, 54, 2, 0.82),
        ],
        "drums": {"style": "heart", "bars": (6, 13), "soft_kick": True, "fills": False,
                  "light_intro": True, "light_outro": True, "crash": True,
                  "mix": {"kick": 0.26, "rim": 0.038, "hat": 0.026, "shaker": 0.026, "crash": 0.018}},
        "texture": {"kind": "night", "gain": 0.06},
        "aecho": "0.90:0.92:79|131|197|293:0.25|0.19|0.14|0.10",
    },
    {
        "stem": "city_slowmo", "title": "城市慢镜头", "artist": "RoyM实验室", "album": "午夜频率",
        "duration": 44.5, "bpm": 87.0, "root_pc": 4, "scale": "minor", "chord_bars": 1,
        "progression": [(0, "m9"), (8, "maj9"), (5, "m9"), (7, "m9"),
                        (0, "m9"), (8, "maj9"), (5, "m9"), (7, "sus2")],
        "seed": 1707, "subtitle": "E minor · 87 BPM · half-time lo-fi",
        "pad": {"table": "warm", "gain": 0.053, "attack": 0.8, "release": 1.6,
                "voicing": [0, 1, 3, 4], "spread": 0.42, "haas_ms": 11, "haas_gain": 0.45,
                "detune": 4.0, "swell": 0.09, "swell_hz": 0.14},
        "keys": {"table": "epiano", "gain": 0.048, "bars": (2, 13), "decay": 1.2,
                 "hits": [(0.0, 1.3, 0.85), (2.75, 1.1, 0.70)],
                 "voicing": [0, 1, 2, 4], "spread": 0.34, "octave": 0, "tail": True},
        "bass": {"style": "half", "gain": 0.29, "bars": (2, 13), "attack": 0.006, "decay": 0.22,
                 "sustain": 0.68, "release": 0.09, "drive": 0.3, "tail": True, "tail_beats": 3.2},
        "lead": {"type": "reed", "sustained": True, "gain": 0.10, "attack": 0.07, "decay": 0.35,
                 "sustain": 0.72, "release": 0.32, "vib_cents": 5.0, "vib_rate": 4.8, "octave": -1,
                 "echo": 0.20, "delay_beats": 1.5, "fb": 0.30, "reps": 2},
        "melody": [
            (2, 0, 8, 1.5, 0.86), (4, 0, 9.5, 0.5, 0.76), (3, 0, 10, 1, 0.80), (0, 0, 11, 1, 0.78),
            (2, 0, 12, 2, 0.84), (4, 0, 14, 1, 0.80), (7, 0, 15, 1, 0.82), (6, 0, 16, 1.5, 0.82),
            (4, 0, 17.5, 0.5, 0.76), (2, 0, 18, 1, 0.80), (0, 0, 19, 1, 0.78), (2, 0, 20, 2, 0.84),
            (0, 0, 22, 2, 0.78),
            (7, 0, 24, 1.5, 0.86), (9, 0, 25.5, 0.5, 0.78), (7, 0, 26, 1, 0.82), (6, 0, 27, 1, 0.80),
            (4, 0, 28, 2, 0.84), (2, 0, 30, 1, 0.80), (4, 0, 31, 1, 0.80), (6, 0, 32, 1.5, 0.82),
            (4, 0, 33.5, 0.5, 0.76), (2, 0, 34, 2, 0.80), (0, 0, 36, 1, 0.78), (2, 0, 37, 1, 0.78),
            (3, 0, 38, 2, 0.82),
            (2, 0, 40, 1.5, 0.84), (4, 0, 41.5, 0.5, 0.76), (3, 0, 42, 1, 0.80), (0, 0, 43, 1, 0.78),
            (2, 0, 44, 2, 0.84), (4, 0, 46, 1, 0.80), (7, 0, 47, 1, 0.82), (9, 0, 48, 1.5, 0.86),
            (7, 0, 49.5, 0.5, 0.78), (6, 0, 50, 1, 0.80), (4, 0, 51, 1, 0.80), (2, 0, 52, 2, 0.82),
            (0, 0, 54, 2, 0.78),
        ],
        "drums": {"style": "half", "bars": (2, 13), "swing": 0.14, "fills": True,
                  "light_intro": True, "light_outro": True, "crash": True,
                  "mix": {"kick": 0.46, "snare": 0.17, "snare_soft": 0.12, "hat": 0.043, "shaker": 0.031,
                          "rim": 0.044, "crash": 0.024}},
        "texture": [{"kind": "city", "gain": 0.085}, {"kind": "crackle", "gain": 0.035}],
        "aecho": "0.86:0.9:59|103|163|239:0.22|0.16|0.11|0.08",
    },
    {
        "stem": "backlight", "title": "逆光飞行", "artist": "林间电波", "album": "潮汐来信",
        "duration": 50.5, "bpm": 77.0, "root_pc": 5, "scale": "minor", "chord_bars": 1,
        "progression": [(0, "m9"), (8, "maj9"), (3, "maj9"), (10, "add9"),
                        (0, "m9"), (8, "69"), (3, "M7#11"), (10, "9sus")],
        "seed": 1808, "subtitle": "F minor · 77 BPM · dreamy electronic",
        "pad": {"table": "string", "gain": 0.050, "attack": 1.0, "release": 2.2,
                "voicing": [0, 1, 3, 4], "spread": 0.44, "haas_ms": 12, "haas_gain": 0.50,
                "detune": 5.0, "swell": 0.11, "swell_hz": 0.12},
        "pad2": {"table": "glass", "gain": 0.018, "attack": 1.4, "release": 2.2,
                 "voicing": [3, 4], "octave": 1, "bars": (6, 15), "spread": 0.5, "haas_ms": 9,
                 "haas_gain": 0.5, "detune": 6.0, "swell": 0.15, "swell_hz": 0.17},
        "bass": {"style": "drive", "gain": 0.27, "bars": (2, 13), "attack": 0.005, "decay": 0.18,
                 "sustain": 0.68, "release": 0.07, "drive": 0.25, "tail": True, "tail_beats": 3.0},
        "arp": {"type": "pluck", "gain": 0.050,
                "pattern": [0, 2, 4, 2, 1, 3, 5, 3, 2, 4, 6, 4, 1, 3, 5, 3], "rate": 16, "octave": 0,
                "decay": 0.40, "attack": 0.003, "gate": 0.9,
                "accents": [1.0, 0.60, 0.78, 0.60, 0.88, 0.60, 0.78, 0.60,
                            1.0, 0.60, 0.78, 0.60, 0.88, 0.60, 0.78, 0.65],
                "bars": (6, 13), "delay_beats": 0.5, "fb": 0.36, "reps": 2, "echo": 0.30, "pan": 0.30},
        "lead": {"type": "reed", "sustained": True, "gain": 0.105, "attack": 0.06, "decay": 0.4,
                 "sustain": 0.75, "release": 0.32, "vib_cents": 6.0, "vib_rate": 5.2, "octave": -1,
                 "echo": 0.26, "delay_beats": 1.5, "fb": 0.32, "reps": 2},
        "melody": [
            (4, 0, 8, 2, 0.88), (7, 0, 10, 1, 0.82), (9, 0, 11, 1, 0.85), (7, 0, 12, 2, 0.84),
            (6, 0, 14, 1, 0.80), (4, 0, 15, 1, 0.82), (2, 0, 16, 2, 0.80), (4, 0, 18, 1, 0.82),
            (6, 0, 19, 1, 0.82), (7, 0, 20, 2, 0.86), (4, 0, 22, 2, 0.82),
            (7, 0, 24, 1.5, 0.88), (9, 0, 25.5, 0.5, 0.80), (11, 0, 26, 2, 0.92), (9, 0, 28, 1, 0.84),
            (7, 0, 29, 1, 0.82), (6, 0, 30, 2, 0.84), (4, 0, 32, 2, 0.84), (6, 0, 34, 1, 0.82),
            (7, 0, 35, 1, 0.84), (9, 0, 36, 2, 0.90), (7, 0, 38, 2, 0.84),
            (4, 0, 40, 2, 0.88), (7, 0, 42, 1, 0.84), (9, 0, 43, 1, 0.86), (11, 0, 44, 2, 0.92),
            (9, 0, 46, 1, 0.86), (7, 0, 47, 1, 0.84), (9, 0, 48, 2, 0.90), (7, 0, 50, 1, 0.84),
            (6, 0, 51, 1, 0.82), (4, 0, 52, 2, 0.86), (7, 0, 54, 2, 0.86),
        ],
        "drums": {"style": "four", "bars": (2, 13), "soft_clap": True, "fills": True,
                  "light_intro": True, "light_outro": True, "crash": True,
                  "mix": {"kick": 0.42, "clap": 0.12, "snare_soft": 0.10, "hat": 0.040, "ohat": 0.038,
                          "shaker": 0.028, "crash": 0.030}},
        "texture": {"kind": "wind", "gain": 0.075},
        "aecho": "0.88:0.92:71|113|181|263:0.24|0.18|0.13|0.09",
    },
]

# --- original lyrics ------------------------------------------------------
# Timestamps are derived from the beat grid: first line at `first_beat`,
# subsequent lines every `step_beats` beats (converted using each track's BPM).

LYRICS = {
    "neon_rain": {
        "first_beat": 4.0, "step_beats": 3.5,
        "lines": [
            "霓虹在雨里慢慢晕开", "街灯把影子拉得很长", "我踩着水光走过午夜", "听见霓虹落地的声音",
            "雨丝把城市调成静音", "只剩心跳在耳边回响", "你的名字在玻璃上起雾", "又被霓虹一笔笔点亮",
            "我们不说话只并肩走", "让雨替我们说完所有", "霓虹碎了又聚成星河", "倒映在你安静的眼眸",
            "末班车驶过空荡的街", "带走一半湿漉漉的夜", "如果明天雨就会停歇", "请把这霓虹留在梦里",
        ],
    },
    "ocean_4am": {
        "first_beat": 4.0, "step_beats": 4.0,
        "lines": [
            "凌晨四点海还没睡", "潮声把夜空轻轻翻页", "月光落在无人的岸边", "像一封没有地址的信",
            "我把心事说给海风听", "浪花把它带向更远处", "远处的船灯忽明忽暗", "像谁在海面写下省略号",
            "天边泛起很淡的蓝", "夜正在慢慢交还给清晨", "我在沙上画下你的名字", "潮水替我温柔地擦去",
            "有些告别不需要声音", "就像海从不问归期",
        ],
    },
    "cloud_walk": {
        "first_beat": 4.0, "step_beats": 4.0,
        "lines": [
            "我踩着云朵慢慢走", "风把心事吹成棉花糖", "天空低得像一场梦", "伸手就能碰到温柔",
            "晚霞在脚边轻轻铺开", "像一封寄给黄昏的信", "飞鸟掠过淡紫的远方", "把黄昏写得很慢很慢",
            "不问终点也不问来路", "这一刻只想慢慢走", "云朵把烦恼折得很小", "放进风里让它飘走",
            "等星星点亮整个天空", "再沿着月光慢慢回家",
        ],
    },
    "glass_planet": {
        "first_beat": 4.0, "step_beats": 3.5,
        "lines": [
            "在玻璃星球种一场雨", "让光在指缝间折射成诗", "透明的风绕过山谷", "吹响一地细碎的星星",
            "我把心情打磨成棱镜", "散开成七种安静的颜色", "你从很远的地方走来", "影子落在我的掌心里",
            "星球转得很慢很慢", "慢到能听见光的呼吸", "所有碎裂都成了彩虹", "所有沉默都开出了花",
            "如果世界是一颗玻璃", "我愿把你放在最亮处", "隔着折射我看见你笑", "像整个宇宙忽然靠近",
        ],
    },
    "summer_radio": {
        "first_beat": 4.0, "step_beats": 3.5,
        "lines": [
            "调频到夏末的最后一格", "蝉鸣正在慢慢退场", "电台播着旧的旋律", "像汽水里的气泡往上跑",
            "傍晚的风吹过球场", "把白衬衫吹成少年模样", "我们坐在天台分享耳机", "让同一首歌住进两个夏天",
            "主持人说夏天很快结束", "可风里还留着橘子汽水味", "有人把名字写进点歌单", "有人把再见说得很轻",
            "信号偶尔会变得模糊", "像那些没来得及说的话", "如果夏末能重播一次", "我还会调到同一个频率",
        ],
    },
    "moonlight": {
        "first_beat": 4.0, "step_beats": 3.5,
        "lines": [
            "月光在窗台轻轻失眠", "翻来覆去都是你的脸", "时钟走过凌晨两点", "心事还醒着不肯睡",
            "我数着星星数到失神", "每一颗都像你的眼睛", "夜色把房间染成深紫", "寂寞却亮得像盏小灯",
            "也许你现在已经入睡", "梦里会不会也有月光", "我把晚安折成纸飞机", "让它飞过整片星空",
            "风替我关掉最后一盏灯", "留下月亮陪我到天亮", "如果失眠是一种想念", "那我愿意再想你一遍",
        ],
    },
    "city_slowmo": {
        "first_beat": 4.0, "step_beats": 3.5,
        "lines": [
            "把城市调成慢镜头", "让霓虹一格一格流过", "车灯拉成长长的河", "行人像被按下了暂停",
            "我在人海里慢慢走", "听见心跳和晚风合拍", "便利店亮着温柔的光", "收留着每个晚归的人",
            "天桥上的晚风很大", "吹散了我没说出口的话", "你回头的那一瞬间", "整条街忽然安静下来",
            "如果时间真的会变慢", "我想停在这一格里", "再多看这座城市一眼",
        ],
    },
    "backlight": {
        "first_beat": 4.0, "step_beats": 3.5,
        "lines": [
            "迎着光我张开翅膀", "逆着风飞向那片蔚蓝", "云层在身后慢慢退场", "阳光把轮廓镀成金黄",
            "曾经害怕的那些目光", "如今都变成我的方向", "每一次跌倒都是助跑", "每一次告别都是启程",
            "天空很高梦也很远", "但我有不肯低头的倔强", "逆着光才看得清远方", "逆着风才长得出翅膀",
            "如果前方有雨落下", "我就把雨滴串成星光", "飞过所有漫长的黑夜", "迎着黎明再一次出发",
        ],
    },
}

TRACK_BY_STEM = {t["stem"]: t for t in TRACKS}


# ==========================================================================
# SECTION 3 - RENDERING, LOUDNESS, ENCODING
# ==========================================================================

def render_track_wav(track, wav_path, keep_float=False):
    _assets_ready()
    t0 = time.time()
    spb = 60.0 / track["bpm"]
    n_total = int(round(track["duration"] * SR))
    L = [0.0] * n_total
    R = [0.0] * n_total

    # harmony beds
    if track.get("pad"):
        add_pad_layer(L, R, track, track["pad"], seed_off=0)
    if track.get("pad2"):
        add_pad_layer(L, R, track, track["pad2"], seed_off=50)
    if track.get("keys"):
        add_keys_layer(L, R, track, track["keys"], seed_off=0)
    if track.get("bass"):
        add_bass_layer(L, R, track, track["bass"])
    if track.get("arp"):
        add_arp_layer(L, R, track, track["arp"], seed_off=0)
    if track.get("lead") and track.get("melody"):
        add_lead_layer(L, R, track, track["lead"], track["melody"], seed_off=0)
    if track.get("drums"):
        render_drums(L, R, track, track["drums"])
    tex = track.get("texture")
    if tex:
        tex_list = tex if isinstance(tex, list) else [tex]
        for k, item in enumerate(tex_list):
            add_texture(L, R, item["kind"], track["duration"], item["gain"], track["seed"] + 700 + k * 37)

    # master fades: very short fade-in, long smooth fade-out over the outro tail
    fade_in = int(0.03 * SR)
    fade_out = int(2.4 * SR)
    if fade_in > 0:
        for i in range(fade_in):
            g = i / fade_in
            L[i] *= g
            R[i] *= g
    if fade_out > 0:
        inv = 1.0 / fade_out
        for i in range(fade_out):
            g = math.cos(0.5 * math.pi * i * inv) ** 1.2
            idx = n_total - 1 - i
            L[idx] *= g
            R[idx] *= g

    peak = 0.0
    for buf in (L, R):
        m = max(abs(v) for v in buf)
        if m > peak:
            peak = m
    if peak <= 1e-9:
        raise RuntimeError("silent render for " + track["stem"])
    gain = 0.92 / peak if peak > 0.92 else 1.0
    # Always leave a little headroom; loudnorm takes it from here.
    if gain != 1.0:
        L = [v * gain for v in L]
        R = [v * gain for v in R]

    write_wav_stereo(wav_path, L, R)
    info = {"render_s": round(time.time() - t0, 1), "raw_peak": round(peak, 3)}
    return info


def write_wav_stereo(path, L, R):
    n = min(len(L), len(R))
    frames = array("h", [0]) * (2 * n)
    for i in range(n):
        v = L[i]
        if v > 1.0:
            v = 1.0
        elif v < -1.0:
            v = -1.0
        frames[2 * i] = int(v * 32767.0)
        v = R[i]
        if v > 1.0:
            v = 1.0
        elif v < -1.0:
            v = -1.0
        frames[2 * i + 1] = int(v * 32767.0)
    with wave.open(path, "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(frames.tobytes())


_JSON_RE = re.compile(r"\{[^{}]*\"input_i\"[^{}]*\}", re.S)


def measure_loudnorm(path, prefilter=""):
    af = ""
    if prefilter:
        af = prefilter + ","
    af += "loudnorm=I=%.1f:TP=%.1f:LRA=%.1f:print_format=json" % (TARGET_LUFS, TARGET_TP, TARGET_LRA)
    cmd = ["ffmpeg", "-hide_banner", "-nostats", "-i", path, "-af", af, "-f", "null", "-"]
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if p.returncode != 0:
        raise RuntimeError("ffmpeg loudnorm analysis failed:\n" + p.stderr[-2000:])
    m = _JSON_RE.findall(p.stderr)
    if not m:
        raise RuntimeError("could not parse loudnorm json:\n" + p.stderr[-2000:])
    return json.loads(m[-1])


def encode_track(track, wav_path, mp3_path):
    prefilter = "highpass=f=25"
    if track.get("aecho"):
        prefilter += ",aecho=" + track["aecho"]
    a = measure_loudnorm(wav_path, prefilter)
    measured_i = float(a["input_i"])
    measured_tp = float(a["input_tp"])
    measured_lra = float(a["input_lra"])
    measured_th = float(a["input_thresh"])
    offset = float(a["target_offset"])
    ln = ("loudnorm=I=%.1f:TP=%.1f:LRA=%.1f:measured_I=%.2f:measured_TP=%.2f:"
          "measured_LRA=%.2f:measured_thresh=%.2f:offset=%.2f:linear=true:print_format=json"
          % (TARGET_LUFS, TARGET_TP, TARGET_LRA, measured_i, measured_tp, measured_lra, measured_th, offset))
    af = prefilter + "," + ln
    cmd = ["ffmpeg", "-y", "-hide_banner", "-nostats", "-loglevel", "error", "-i", wav_path,
           "-af", af, "-ar", "44100", "-ac", "2", "-c:a", "libmp3lame", "-b:a", MP3_BITRATE,
           "-id3v2_version", "3", "-metadata", "title=" + track["title"],
           "-metadata", "artist=" + track["artist"], "-metadata", "album=" + track["album"],
           "-metadata", "comment=Original instrumental demo synthesized for RoyMMusic (RoyM音乐).",
           mp3_path]
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if p.returncode != 0:
        raise RuntimeError("ffmpeg encode failed:\n" + p.stderr[-2000:])
    return {"raw_lufs": measured_i, "raw_tp": measured_tp, "raw_lra": measured_lra,
            "raw_thresh": measured_th, "offset": offset}


def find_ffprobe():
    env = os.environ.get("FFPROBE")
    if env and os.path.exists(env):
        return env
    found = shutil.which("ffprobe")
    if found:
        return found
    for cand in ("/volume1/@appstore/MediaServer/bin/ffprobe", "/usr/bin/ffprobe",
                 "/bin/ffprobe", "/usr/local/bin/ffprobe"):
        if os.path.exists(cand):
            return cand
    return None


def probe_mp3(path):
    ffprobe = find_ffprobe()
    if ffprobe:
        cmd = [ffprobe, "-v", "error", "-show_entries",
               "format=duration,bit_rate,size,format_name:stream=codec_name,sample_rate,channels",
               "-of", "json", path]
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if p.returncode == 0:
            return json.loads(p.stdout)
    # Fallback: parse `ffmpeg -i` diagnostics when ffprobe is unavailable.
    p = subprocess.run(["ffmpeg", "-hide_banner", "-i", path], stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE, text=True)
    err = p.stderr
    m = re.search(r"Duration: (\d+):(\d+):(\d+(?:\.\d+)?), start: [^,]+, bitrate: (\d+) kb/s", err)
    if not m:
        raise RuntimeError("could not determine MP3 duration from ffmpeg diagnostics:\n" + err[-1000:])
    dur = int(m.group(1)) * 3600 + int(m.group(2)) * 60 + float(m.group(3))
    bitrate = float(m.group(4)) * 1000.0
    codec, rate, channels = "mp3", "44100", 2
    ms = re.search(r"Audio: (\w+).*?, (\d+) Hz, ([^,]+),", err)
    if ms:
        codec = ms.group(1)
        rate = ms.group(2)
        channels = 1 if "mono" in ms.group(3) else 2
    return {"streams": [{"codec_name": codec, "sample_rate": rate, "channels": channels}],
            "format": {"duration": "%.4f" % dur, "bit_rate": "%.0f" % bitrate,
                       "size": str(os.path.getsize(path))}}


def verify_mp3_loudness(path):
    a = measure_loudnorm(path, "")
    return float(a["input_i"]), float(a["input_tp"]), float(a["input_lra"])


def audio_worker(args):
    """Render + encode one track (runs in a worker process)."""
    track, out_dir, force, keep_wav = args
    stem = track["stem"]
    mp3_path = os.path.join(out_dir, "demo_%s.mp3" % stem)
    wav_dir = os.path.join(WORK_DIR, "wav")
    os.makedirs(wav_dir, exist_ok=True)
    wav_path = os.path.join(wav_dir, stem + ".wav")
    t0 = time.time()
    if os.path.exists(mp3_path) and not force:
        return {"stem": stem, "status": "skipped", "mp3": mp3_path}
    info = {}
    try:
        info.update(render_track_wav(track, wav_path))
        info.update(encode_track(track, wav_path, mp3_path))
        # Verify the encoded file itself (decoded loudness + true peak).
        lufs, tp, lra = verify_mp3_loudness(mp3_path)
        probe = probe_mp3(mp3_path)
        dur = float(probe["format"]["duration"])
        stream = probe["streams"][0]
        # One corrective re-encode if the MP3 landed more than 0.6 LU away.
        if abs(lufs - TARGET_LUFS) > 0.6:
            shift = TARGET_LUFS - lufs
            new_i = TARGET_LUFS + shift
            ln = ("loudnorm=I=%.2f:TP=%.1f:LRA=%.1f:measured_I=%.2f:measured_TP=%.2f:"
                  "measured_LRA=%.2f:measured_thresh=%.2f:offset=%.2f:linear=true"
                  % (new_i, TARGET_TP, TARGET_LRA, info["raw_lufs"], info["raw_tp"], info["raw_lra"],
                     info["raw_thresh"], info["offset"]))
            af = "highpass=f=25" + ("," + "aecho=" + track["aecho"] if track.get("aecho") else "") + "," + ln
            cmd = ["ffmpeg", "-y", "-hide_banner", "-nostats", "-loglevel", "error", "-i", wav_path,
                   "-af", af, "-ar", "44100", "-ac", "2", "-c:a", "libmp3lame", "-b:a", MP3_BITRATE,
                   "-id3v2_version", "3", "-metadata", "title=" + track["title"],
                   "-metadata", "artist=" + track["artist"], "-metadata", "album=" + track["album"],
                   "-metadata", "comment=Original instrumental demo synthesized for RoyMMusic (RoyM音乐).",
                   mp3_path]
            subprocess.run(cmd, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            lufs, tp, lra = verify_mp3_loudness(mp3_path)
            probe = probe_mp3(mp3_path)
            dur = float(probe["format"]["duration"])
            stream = probe["streams"][0]
        result = {
            "stem": stem, "status": "ok", "mp3": mp3_path,
            "duration": round(dur, 3), "size_mb": round(os.path.getsize(mp3_path) / 1e6, 3),
            "bitrate_kbps": round(float(probe["format"]["bit_rate"]) / 1000.0, 1),
            "codec": stream.get("codec_name"), "sample_rate": stream.get("sample_rate"),
            "channels": stream.get("channels"), "lufs": round(lufs, 2), "true_peak": round(tp, 2),
            "lra": round(lra, 2), "render_s": info.get("render_s"),
            "total_s": round(time.time() - t0, 1),
        }
        if not keep_wav:
            try:
                os.remove(wav_path)
            except OSError:
                pass
        return result
    except Exception as e:  # noqa: BLE001 - report to parent
        return {"stem": stem, "status": "error", "error": "%s: %s" % (type(e).__name__, e)}


# Placeholder hooks for Sections 4-6 (art / icon), filled in below.
def generate_lyrics(force=False):
    out_dir = LYRIC_DIR
    os.makedirs(out_dir, exist_ok=True)
    results = []
    for track in TRACKS:
        stem = track["stem"]
        path = os.path.join(out_dir, "lyric_%s.lrc" % stem)
        if os.path.exists(path) and not force:
            results.append((stem, "skipped", path))
            continue
        lyr = LYRICS[stem]
        spb = 60.0 / track["bpm"]
        lines = lyr["lines"]
        beats = [lyr["first_beat"] + i * lyr["step_beats"] for i in range(len(lines))]
        max_ts = track["duration"] - 2.0
        out = ["[ti:%s]" % track["title"], "[ar:%s]" % track["artist"], "[al:%s]" % track["album"],
               "[by:RoyM实验室]"]
        for beat, text in zip(beats, lines):
            t = beat * spb
            if t > max_ts:
                raise RuntimeError("lyric timestamp beyond audio for %s: %.2f > %.2f" % (stem, t, max_ts))
            mm = int(t // 60)
            ss = t - mm * 60
            out.append("[%02d:%05.2f]%s" % (mm, ss, text))
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join(out) + "\n")
        results.append((stem, "ok", path))
    return results


# ==========================================================================
# SECTION 4 - PROCEDURAL ART ENGINE (pure Python, PPM -> ImageMagick)
# ==========================================================================

def hex2rgb(s):
    s = s.lstrip("#")
    return (int(s[0:2], 16) / 255.0, int(s[2:4], 16) / 255.0, int(s[4:6], 16) / 255.0)


def mix3(a, b, t):
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t)


def lighten(c, t):
    return mix3(c, (1.0, 1.0, 1.0), t)


def clamp01(v):
    return 0.0 if v < 0.0 else (1.0 if v > 1.0 else v)


def smoothstep01(t):
    t = 0.0 if t < 0.0 else (1.0 if t > 1.0 else t)
    return t * t * (3.0 - 2.0 * t)


def build_lut(stops, n=2048):
    """stops: [(pos 0..1, hex or rgb)]. Returns n-entry list of rgb."""
    st = [(p, c if isinstance(c, tuple) else hex2rgb(c)) for p, c in stops]
    st.sort(key=lambda z: z[0])
    lut = [None] * n
    j = 0
    for i in range(n):
        t = i / (n - 1.0)
        while j < len(st) - 2 and t > st[j + 1][0]:
            j += 1
        p0, c0 = st[j]
        p1, c1 = st[j + 1] if j + 1 < len(st) else (1.0, c0)
        if p1 <= p0:
            lut[i] = c0
        else:
            u = clamp01((t - p0) / (p1 - p0))
            lut[i] = mix3(c0, c1, u)
    return lut


def cyclic_lut(stops, n=720):
    """Cyclic colour ramp. stops: [(angle_deg, hex)], angle 0 = +x, 90 = down."""
    st = sorted([(a % 360.0, hex2rgb(c)) for a, c in stops], key=lambda z: z[0])
    lut = [None] * n
    for i in range(n):
        ang = 360.0 * i / n
        # locate prev/next with wrap
        prev = st[-1]
        nxt = st[0]
        for k in range(len(st)):
            if st[k][0] <= ang:
                prev = st[k]
                nxt = st[(k + 1) % len(st)]
            else:
                if k == 0:
                    prev = st[-1]
                    nxt = st[0]
                else:
                    prev = st[k - 1]
                    nxt = st[k]
                break
        a0 = prev[0]
        a1 = nxt[0] + (360.0 if nxt[0] <= a0 else 0.0)
        aa = ang + (360.0 if ang < a0 else 0.0)
        u = clamp01((aa - a0) / (a1 - a0)) if a1 > a0 else 0.0
        lut[i] = mix3(prev[1], nxt[1], u)
    return lut


class Canvas(object):
    def __init__(self, w=1024, h=1024, color=(0.0, 0.0, 0.0)):
        self.w = w
        self.h = h
        self.N = w * h
        self.R = [color[0]] * self.N
        self.G = [color[1]] * self.N
        self.B = [color[2]] * self.N

    # ---- base fills ------------------------------------------------------
    def fill_vertical(self, stops, y0=None, y1=None):
        W, H = self.w, self.h
        lut = build_lut(stops)
        y0 = 0.0 if y0 is None else y0
        y1 = float(H) if y1 is None else y1
        n = len(lut) - 1
        R = []
        G = []
        B = []
        for y in range(H):
            t = clamp01((y - y0) / max(1e-9, (y1 - y0)))
            c = lut[int(t * n + 0.5)]
            R.extend([c[0]] * W)
            G.extend([c[1]] * W)
            B.extend([c[2]] * W)
        self.R, self.G, self.B = R, G, B

    def fill_radial(self, stops, cx, cy, rx, ry, power=1.0):
        W, H = self.w, self.h
        lut = build_lut(stops, 1024)
        n = len(lut) - 1
        R = [0.0] * self.N
        G = [0.0] * self.N
        B = [0.0] * self.N
        for y in range(H):
            ny = (y - cy) / ry
            base = y * W
            for x in range(W):
                nx = (x - cx) / rx
                d = (nx * nx + ny * ny) ** (0.5 * power)
                if d > 1.0:
                    d = 1.0
                c = lut[int(d * n + 0.5)]
                i = base + x
                R[i] = c[0]
                G[i] = c[1]
                B[i] = c[2]
        self.R, self.G, self.B = R, G, B

    def blend_vertical(self, y_from, y_to, stops, alpha=1.0):
        W, H = self.w, self.h
        lut = build_lut(stops)
        n = len(lut) - 1
        y0 = int(max(0, y_from))
        y1 = int(min(H, y_to))
        for y in range(y0, y1):
            t = clamp01((y - y_from) / max(1e-9, (y_to - y_from)))
            c = lut[int(t * n + 0.5)]
            a = alpha
            row = y * W
            R = self.R
            G = self.G
            B = self.B
            R[row:row + W] = [v * (1.0 - a) + c[0] * a for v in R[row:row + W]]
            G[row:row + W] = [v * (1.0 - a) + c[1] * a for v in G[row:row + W]]
            B[row:row + W] = [v * (1.0 - a) + c[2] * a for v in B[row:row + W]]

    # ---- glows and ellipses ---------------------------------------------
    def add_glow(self, cx, cy, rx, ry, color, strength, power=2.0, mode="add"):
        W, H = self.w, self.h
        x0 = max(0, int(cx - rx))
        x1 = min(W - 1, int(cx + rx))
        y0 = max(0, int(cy - ry))
        y1 = min(H - 1, int(cy + ry))
        if x1 < x0 or y1 < y0:
            return
        inv_rx = 1.0 / rx
        inv_ry = 1.0 / ry
        cr, cg, cb = color
        R, G, B = self.R, self.G, self.B
        if mode == "add":
            for y in range(y0, y1 + 1):
                ny = (y - cy) * inv_ry
                ny2 = ny * ny
                base = y * W
                for x in range(x0, x1 + 1):
                    nx = (x - cx) * inv_rx
                    q = nx * nx + ny2
                    if q < 1.0:
                        f = strength * ((1.0 - q) ** power)
                        i = base + x
                        R[i] += cr * f
                        G[i] += cg * f
                        B[i] += cb * f
        elif mode == "sub":
            for y in range(y0, y1 + 1):
                ny = (y - cy) * inv_ry
                ny2 = ny * ny
                base = y * W
                for x in range(x0, x1 + 1):
                    nx = (x - cx) * inv_rx
                    q = nx * nx + ny2
                    if q < 1.0:
                        f = strength * ((1.0 - q) ** power)
                        i = base + x
                        R[i] -= cr * f
                        G[i] -= cg * f
                        B[i] -= cb * f
        else:
            for y in range(y0, y1 + 1):
                ny = (y - cy) * inv_ry
                ny2 = ny * ny
                base = y * W
                for x in range(x0, x1 + 1):
                    nx = (x - cx) * inv_rx
                    q = nx * nx + ny2
                    if q < 1.0:
                        a = strength * ((1.0 - q) ** power)
                        if a > 1.0:
                            a = 1.0
                        ia = 1.0 - a
                        i = base + x
                        R[i] = R[i] * ia + cr * a
                        G[i] = G[i] * ia + cg * a
                        B[i] = B[i] * ia + cb * a

    def add_ellipse(self, cx, cy, rx, ry, rot, color, alpha, soft=0.35, mode="over"):
        W, H = self.w, self.h
        cs = math.cos(rot)
        sn = math.sin(rot)
        ex = math.sqrt((rx * cs) ** 2 + (ry * sn) ** 2)
        ey = math.sqrt((rx * sn) ** 2 + (ry * cs) ** 2)
        x0 = max(0, int(cx - ex))
        x1 = min(W - 1, int(cx + ex) + 1)
        y0 = max(0, int(cy - ey))
        y1 = min(H - 1, int(cy + ey) + 1)
        cr, cg, cb = color
        R, G, B = self.R, self.G, self.B
        inv_rx = 1.0 / rx
        inv_ry = 1.0 / ry
        soft = max(1e-4, soft)
        if mode == "over":
            for y in range(y0, y1 + 1):
                dy = y - cy
                base = y * W
                for x in range(x0, x1 + 1):
                    dx = x - cx
                    xr = dx * cs + dy * sn
                    yr = -dx * sn + dy * cs
                    q = (xr * inv_rx) ** 2 + (yr * inv_ry) ** 2
                    if q < 1.0:
                        t = math.sqrt(q)
                        u = (1.0 - t) / soft
                        if u >= 1.0:
                            a = alpha
                        elif u <= 0.0:
                            continue
                        else:
                            a = alpha * u * u * (3.0 - 2.0 * u)
                        ia = 1.0 - a
                        i = base + x
                        R[i] = R[i] * ia + cr * a
                        G[i] = G[i] * ia + cg * a
                        B[i] = B[i] * ia + cb * a
        else:  # additive
            for y in range(y0, y1 + 1):
                dy = y - cy
                base = y * W
                for x in range(x0, x1 + 1):
                    dx = x - cx
                    xr = dx * cs + dy * sn
                    yr = -dx * sn + dy * cs
                    q = (xr * inv_rx) ** 2 + (yr * inv_ry) ** 2
                    if q < 1.0:
                        t = math.sqrt(q)
                        u = (1.0 - t) / soft
                        if u >= 1.0:
                            a = alpha
                        elif u <= 0.0:
                            continue
                        else:
                            a = alpha * u * u * (3.0 - 2.0 * u)
                        i = base + x
                        R[i] += cr * a
                        G[i] += cg * a
                        B[i] += cb * a

    def add_disc(self, cx, cy, r, color, alpha=1.0, mode="over", aa=0.8):
        W, H = self.w, self.h
        x0 = max(0, int(cx - r - 1))
        x1 = min(W - 1, int(cx + r + 1))
        y0 = max(0, int(cy - r - 1))
        y1 = min(H - 1, int(cy + r + 1))
        cr, cg, cb = color
        R, G, B = self.R, self.G, self.B
        for y in range(y0, y1 + 1):
            dy = y - cy
            base = y * W
            for x in range(x0, x1 + 1):
                dx = x - cx
                d = math.sqrt(dx * dx + dy * dy)
                cov = (r + aa * 0.5 - d) / aa
                if cov <= 0.0:
                    continue
                if cov > 1.0:
                    cov = 1.0
                a = alpha * cov
                i = base + x
                if mode == "over":
                    ia = 1.0 - a
                    R[i] = R[i] * ia + cr * a
                    G[i] = G[i] * ia + cg * a
                    B[i] = B[i] * ia + cb * a
                else:
                    R[i] += cr * a
                    G[i] += cg * a
                    B[i] += cb * a

    def add_bokeh(self, cx, cy, r, color, intensity, edge=0.12, rim=0.25, mode="add"):
        W, H = self.w, self.h
        x0 = max(0, int(cx - r))
        x1 = min(W - 1, int(cx + r))
        y0 = max(0, int(cy - r))
        y1 = min(H - 1, int(cy + r))
        inv_r = 1.0 / r
        cr, cg, cb = color
        R, G, B = self.R, self.G, self.B
        e = max(0.02, edge)
        for y in range(y0, y1 + 1):
            dy = (y - cy) * inv_r
            base = y * W
            for x in range(x0, x1 + 1):
                dx = (x - cx) * inv_r
                q = math.sqrt(dx * dx + dy * dy)
                if q >= 1.0:
                    continue
                u = (1.0 - q) / e
                if u >= 1.0:
                    cov = 1.0
                else:
                    cov = u * u * (3.0 - 2.0 * u)
                if rim:
                    rr = (q - (1.0 - e * 0.8)) / (e * 0.55)
                    cov *= 1.0 + rim * math.exp(-rr * rr) if rr > -3.0 else 1.0
                f = intensity * cov
                i = base + x
                if mode == "add":
                    R[i] += cr * f
                    G[i] += cg * f
                    B[i] += cb * f
                else:
                    ia = 1.0 - (f if f < 1.0 else 1.0)
                    R[i] = R[i] * ia + cr * f
                    G[i] = G[i] * ia + cg * f
                    B[i] = B[i] * ia + cb * f

    # ---- streaks / lines -------------------------------------------------
    def add_streak(self, x1, y1, x2, y2, sigma, color, intensity, mode="add",
                   end_fade=0.0, sigma_y=None, power=1.0):
        W, H = self.w, self.h
        sy = sigma if sigma_y is None else sigma_y
        m = 3.3 * max(sigma, sy)
        x0 = max(0, int(min(x1, x2) - m))
        x1i = min(W - 1, int(max(x1, x2) + m) + 1)
        y0 = max(0, int(min(y1, y2) - m))
        y1i = min(H - 1, int(max(y1, y2) + m) + 1)
        dx = x2 - x1
        dy = y2 - y1
        L2 = dx * dx + dy * dy
        if L2 <= 1e-9:
            return
        invL2 = 1.0 / L2
        L = math.sqrt(L2)
        inv_s2 = 1.0 / (2.0 * sigma * sigma)
        inv_sy2 = 1.0 / (2.0 * sy * sy)
        cr, cg, cb = color
        R, G, B = self.R, self.G, self.B
        ef = end_fade * L
        for y in range(y0, y1i + 1):
            py = y - y1
            base = y * W
            for x in range(x0, x1i + 1):
                px = x - x1
                t = (px * dx + py * dy) * invL2
                tc = 0.0 if t < 0.0 else (1.0 if t > 1.0 else t)
                ex = px - tc * dx
                ey = py - tc * dy
                d2 = ex * ex * inv_s2 + ey * ey * inv_sy2
                if d2 > 12.0:
                    continue
                f = math.exp(-d2)
                if ef > 0.0:
                    dist_end = min(t, 1.0 - t) * L
                    if dist_end < ef:
                        f *= smoothstep01(dist_end / ef)
                if power != 1.0:
                    f = f ** power
                f *= intensity
                i = base + x
                if mode == "add":
                    R[i] += cr * f
                    G[i] += cg * f
                    B[i] += cb * f
                else:
                    if f > 1.0:
                        f = 1.0
                    ia = 1.0 - f
                    R[i] = R[i] * ia + cr * f
                    G[i] = G[i] * ia + cg * f
                    B[i] = B[i] * ia + cb * f

    def add_line(self, x1, y1, x2, y2, width, color, alpha=1.0, mode="over", aa=1.0):
        W, H = self.w, self.h
        m = width * 0.5 + aa + 1.0
        x0 = max(0, int(min(x1, x2) - m))
        x1i = min(W - 1, int(max(x1, x2) + m) + 1)
        y0 = max(0, int(min(y1, y2) - m))
        y1i = min(H - 1, int(max(y1, y2) + m) + 1)
        dx = x2 - x1
        dy = y2 - y1
        L2 = dx * dx + dy * dy
        if L2 <= 1e-9:
            return
        invL2 = 1.0 / L2
        half = width * 0.5
        cr, cg, cb = color
        R, G, B = self.R, self.G, self.B
        for y in range(y0, y1i + 1):
            py = y - y1
            base = y * W
            for x in range(x0, x1i + 1):
                px = x - x1
                t = (px * dx + py * dy) * invL2
                if t < 0.0:
                    t = 0.0
                elif t > 1.0:
                    t = 1.0
                ex = px - t * dx
                ey = py - t * dy
                d = math.sqrt(ex * ex + ey * ey)
                cov = (half + aa * 0.5 - d) / aa
                if cov <= 0.0:
                    continue
                if cov > 1.0:
                    cov = 1.0
                a = alpha * cov
                i = base + x
                if mode == "over":
                    ia = 1.0 - a
                    R[i] = R[i] * ia + cr * a
                    G[i] = G[i] * ia + cg * a
                    B[i] = B[i] * ia + cb * a
                else:
                    R[i] += cr * a
                    G[i] += cg * a
                    B[i] += cb * a

    # ---- arcs / rings ----------------------------------------------------
    @staticmethod
    def _arc_bbox(cx, cy, r, half_th, a0, a1, margin):
        if a1 - a0 >= 359.5:
            return cx - r - half_th - margin, cx + r + half_th + margin, cy - r - half_th - margin, cy + r + half_th + margin
        n = max(8, int((a1 - a0) / 3.0) + 2)
        xs = []
        ys = []
        rr = r + half_th + margin
        for k in range(n + 1):
            ang = math.radians(a0 + (a1 - a0) * k / n)
            xs.append(cx + rr * math.cos(ang))
            ys.append(cy + rr * math.sin(ang))
        return min(xs), max(xs), min(ys), max(ys)

    def add_arc(self, cx, cy, r, thick, color, intensity, a0, a1, soft=1.2,
                ang_soft=2.0, mode="add", taper=0.0, power=1.0):
        """Circular arc; angles in degrees, screen convention (0=+x, 90=down)."""
        W, H = self.w, self.h
        half = thick * 0.5
        margin = 3.0 * soft + 1.0
        bx0, bx1, by0, by1 = self._arc_bbox(cx, cy, r, half, a0, a1, margin)
        x0 = max(0, int(bx0))
        x1 = min(W - 1, int(bx1) + 1)
        y0 = max(0, int(by0))
        y1 = min(H - 1, int(by1) + 1)
        if x1 < x0 or y1 < y0:
            return
        full = (a1 - a0) >= 359.5
        mid = ((a0 + a1) * 0.5) % 360.0
        half_span = (a1 - a0) * 0.5
        cr, cg, cb = color
        R, G, B = self.R, self.G, self.B
        inv_s = 1.0 / max(1e-4, soft)
        for y in range(y0, y1 + 1):
            dy = y - cy
            base = y * W
            for x in range(x0, x1 + 1):
                dx = x - cx
                d = math.sqrt(dx * dx + dy * dy)
                ad = abs(d - r)
                if ad >= half + soft:
                    continue
                if ad <= half - soft:
                    cov = 1.0
                else:
                    u = (half + soft - ad) / (2.0 * soft)
                    cov = u * u * (3.0 - 2.0 * u)
                if not full:
                    ang = math.degrees(math.atan2(dy, dx)) % 360.0
                    delta = abs(((ang - mid + 180.0) % 360.0) - 180.0)
                    if delta > half_span:
                        continue
                    if ang_soft > 0.0 and delta > half_span - ang_soft:
                        u = (half_span - delta) / ang_soft
                        cov *= u * u * (3.0 - 2.0 * u)
                    if taper > 0.0 and delta > half_span * (1.0 - taper):
                        u = (half_span - delta) / (half_span * taper)
                        cov *= (u * u * (3.0 - 2.0 * u)) if u > 0 else 0.0
                if cov <= 0.0:
                    continue
                f = cov * intensity
                if power != 1.0:
                    f = f ** power
                i = base + x
                if mode == "add":
                    R[i] += cr * f
                    G[i] += cg * f
                    B[i] += cb * f
                else:
                    if f > 1.0:
                        f = 1.0
                    ia = 1.0 - f
                    R[i] = R[i] * ia + cr * f
                    G[i] = G[i] * ia + cg * f
                    B[i] = B[i] * ia + cb * f

    def add_ring_gradient(self, cx, cy, r, thick, color_lut, intensity, soft=1.5, mode="add"):
        """Full ring whose colour follows an angular colour LUT (720 entries)."""
        W, H = self.w, self.h
        half = thick * 0.5
        margin = 3.0 * soft + 2.0
        x0 = max(0, int(cx - r - half - margin))
        x1 = min(W - 1, int(cx + r + half + margin) + 1)
        y0 = max(0, int(cy - r - half - margin))
        y1 = min(H - 1, int(cy + r + half + margin) + 1)
        nl = len(color_lut)
        R, G, B = self.R, self.G, self.B
        for y in range(y0, y1 + 1):
            dy = y - cy
            base = y * W
            for x in range(x0, x1 + 1):
                dx = x - cx
                d = math.sqrt(dx * dx + dy * dy)
                ad = abs(d - r)
                if ad >= half + soft:
                    continue
                if ad <= half - soft:
                    cov = 1.0
                else:
                    u = (half + soft - ad) / (2.0 * soft)
                    cov = u * u * (3.0 - 2.0 * u)
                ang = math.degrees(math.atan2(dy, dx)) % 360.0
                c = color_lut[int(ang * nl / 360.0) % nl]
                f = cov * intensity
                i = base + x
                if mode == "add":
                    R[i] += c[0] * f
                    G[i] += c[1] * f
                    B[i] += c[2] * f
                else:
                    if f > 1.0:
                        f = 1.0
                    ia = 1.0 - f
                    R[i] = R[i] * ia + c[0] * f
                    G[i] = G[i] * ia + c[1] * f
                    B[i] = B[i] * ia + c[2] * f

    def add_ellipse_ring(self, cx, cy, a, b, rot, thick, color, intensity,
                         soft=1.2, mode="add"):
        W, H = self.w, self.h
        cs = math.cos(rot)
        sn = math.sin(rot)
        ex = math.sqrt((a * cs) ** 2 + (b * sn) ** 2)
        ey = math.sqrt((a * sn) ** 2 + (b * cs) ** 2)
        m = thick * 0.5 + soft * 3.0 + 2.0
        x0 = max(0, int(cx - ex - m))
        x1 = min(W - 1, int(cx + ex + m) + 1)
        y0 = max(0, int(cy - ey - m))
        y1 = min(H - 1, int(cy + ey + m) + 1)
        cr, cg, cb = color
        R, G, B = self.R, self.G, self.B
        half = thick * 0.5
        unit = min(a, b)
        for y in range(y0, y1 + 1):
            dy = y - cy
            base = y * W
            for x in range(x0, x1 + 1):
                dx = x - cx
                xr = dx * cs + dy * sn
                yr = -dx * sn + dy * cs
                q = math.sqrt((xr / a) ** 2 + (yr / b) ** 2)
                if q <= 1e-6:
                    continue
                dist = abs((q - 1.0) * unit)
                if dist >= half + soft:
                    continue
                if dist <= half - soft:
                    cov = 1.0
                else:
                    u = (half + soft - dist) / (2.0 * soft)
                    cov = u * u * (3.0 - 2.0 * u)
                f = cov * intensity
                i = base + x
                if mode == "add":
                    R[i] += cr * f
                    G[i] += cg * f
                    B[i] += cb * f
                else:
                    if f > 1.0:
                        f = 1.0
                    ia = 1.0 - f
                    R[i] = R[i] * ia + cr * f
                    G[i] = G[i] * ia + cg * f
                    B[i] = B[i] * ia + cb * f

    def add_brush_path(self, pts, radii, color, alpha=1.0, mode="over"):
        """Stamp soft-edged discs along a path (renders variable-width strokes)."""
        for (x, y), r in zip(pts, radii):
            self.add_disc(x, y, r, color, alpha=alpha, mode=mode, aa=1.1)

    # ---- global finishing -------------------------------------------------
    def apply_vignette(self, strength, power=2.0, tint=(0.0, 0.0, 0.0), cx=0.5, cy=0.5):
        W, H = self.w, self.h
        tr, tg, tb = tint
        R, G, B = self.R, self.G, self.B
        for y in range(H):
            dy = (y / H - cy) * 2.0
            base = y * W
            for x in range(W):
                dx = (x / W - cx) * 2.0
                d = math.sqrt(dx * dx + dy * dy)
                u = (d - 0.45) / 0.95
                if u <= 0.0:
                    continue
                if u > 1.0:
                    u = 1.0
                a = strength * (u ** power)
                ia = 1.0 - a
                i = base + x
                R[i] = R[i] * ia + tr * a
                G[i] = G[i] * ia + tg * a
                B[i] = B[i] * ia + tb * a

    def apply_grain(self, amount, seed, chroma=0.0):
        rng = random.Random(seed)
        N = self.N
        noise = [rng.random() * 2.0 - 1.0 for _ in range(N)]
        R = self.R
        G = self.G
        B = self.B
        if chroma > 0.0:
            nr = [rng.random() * 2.0 - 1.0 for _ in range(N)]
            nb = [rng.random() * 2.0 - 1.0 for _ in range(N)]
            self.R = [v + (a + nr[i] * chroma) * amount for i, (v, a) in enumerate(zip(R, noise))]
            self.G = [v + a * amount for i, (v, a) in enumerate(zip(G, noise))]
            self.B = [v + (a + nb[i] * chroma) * amount for i, (v, a) in enumerate(zip(B, noise))]
        else:
            self.R = [v + a * amount for v, a in zip(R, noise)]
            self.G = [v + a * amount for v, a in zip(G, noise)]
            self.B = [v + a * amount for v, a in zip(B, noise)]

    def add_grain_to(self, amount, seed, x0, y0, w, h):
        """Fine grain inside a rectangle only (icon mark area stays clean)."""
        rng = random.Random(seed)
        for y in range(y0, y0 + h):
            base = y * self.w
            for x in range(x0, x0 + w):
                i = base + x
                a = (rng.random() * 2.0 - 1.0) * amount
                self.R[i] += a
                self.G[i] += a
                self.B[i] += a

    def adjust_contrast(self, contrast=1.0, lift=0.0, pivot=0.5):
        if contrast == 1.0 and lift == 0.0:
            return
        R = [((v - pivot) * contrast + pivot + lift) for v in self.R]
        G = [((v - pivot) * contrast + pivot + lift) for v in self.G]
        B = [((v - pivot) * contrast + pivot + lift) for v in self.B]
        self.R, self.G, self.B = R, G, B

    def adjust_saturation(self, factor):
        R, G, B = self.R, self.G, self.B
        self.R = [v + (v - (0.2126 * v + 0.7152 * g + 0.0722 * b)) * (factor - 1.0) for v, g, b in zip(R, G, B)]
        self.G = [g + (g - (0.2126 * v + 0.7152 * g + 0.0722 * b)) * (factor - 1.0) for v, g, b in zip(R, G, B)]
        self.B = [b + (b - (0.2126 * v + 0.7152 * g + 0.0722 * b)) * (factor - 1.0) for v, g, b in zip(R, G, B)]

    def save_ppm(self, path):
        W, H = self.w, self.h
        r8 = bytes([0 if v <= 0.0 else (255 if v >= 1.0 else int(v * 255.0 + 0.5)) for v in self.R])
        g8 = bytes([0 if v <= 0.0 else (255 if v >= 1.0 else int(v * 255.0 + 0.5)) for v in self.G])
        b8 = bytes([0 if v <= 0.0 else (255 if v >= 1.0 else int(v * 255.0 + 0.5)) for v in self.B])
        data = bytearray(3 * W * H)
        data[0::3] = r8
        data[1::3] = g8
        data[2::3] = b8
        with open(path, "wb") as f:
            f.write(("P6\n%d %d\n255\n" % (W, H)).encode("ascii"))
            f.write(bytes(data))


# --- reusable artwork motifs ---------------------------------------------

def art_stars(cv, rng, n, y_min, y_max, colors=("#cfe4f6", "#e8f2ff", "#b7c8ee"),
              inten=(0.08, 0.55), radii=(0.8, 2.0), big=0, x_min=0.0, x_max=1.0):
    W, H = cv.w, cv.h
    cols = [hex2rgb(c) for c in colors]
    for _ in range(n):
        x = rng.uniform(x_min, x_max) * W
        y = (y_min + (rng.random() ** 1.15) * (y_max - y_min)) * H
        r = rng.uniform(radii[0], radii[1])
        c = cols[rng.randrange(len(cols))]
        cv.add_glow(x, y, r * 2.4, r * 2.4, c, rng.uniform(inten[0], inten[1]), 2.0)
    for _ in range(big):
        x = rng.uniform(x_min + 0.03, x_max - 0.03) * W
        y = rng.uniform(y_min + 0.02, y_max - 0.03) * H
        s = rng.uniform(4.0, 9.0)
        c = (0.92, 0.96, 1.0)
        cv.add_streak(x - s, y, x + s, y, 0.65, c, 0.55, end_fade=0.4)
        cv.add_streak(x, y - s, x, y + s, 0.65, c, 0.55, end_fade=0.4)
        cv.add_glow(x, y, s * 0.55, s * 0.55, c, 0.9, 2.0)


def art_cloud_cluster(cv, cx, cy, w, h, rng, body="#f8e2e7", shadow="#b184b2", hi="#fff5ec",
                      alpha=0.55, n=9, mode="over"):
    """A soft, backlit cloud bank built from overlapping feathered ellipses."""
    puffs = []
    for _ in range(n):
        ox = rng.gauss(0.0, 0.21) * w
        ox = max(-0.43 * w, min(0.43 * w, ox))
        oy = rng.gauss(0.0, 0.16) * h - 0.16 * h * math.exp(-((ox / (0.34 * w)) ** 2))
        shrink = 1.0 - 0.30 * abs(ox) / max(1.0, w)
        rx = w * rng.uniform(0.090, 0.165) * shrink
        ry = h * rng.uniform(0.26, 0.46) * shrink
        puffs.append((cx + ox, cy + oy, rx, ry))
    bodyc = hex2rgb(body)
    shadc = hex2rgb(shadow)
    hic = hex2rgb(hi)
    # broad shadow base
    cv.add_ellipse(cx, cy + h * 0.30, w * 0.44, h * 0.24, 0.0, shadc, alpha * 0.42, soft=0.85, mode=mode)
    for x, y, rx, ry in puffs:
        cv.add_ellipse(x, y + ry * 0.55, rx * 1.05, ry * 0.76, 0.0, shadc, alpha * 0.38, soft=0.72, mode=mode)
    for x, y, rx, ry in puffs:
        cv.add_ellipse(x, y, rx, ry, 0.0, bodyc, alpha * 0.80, soft=0.55, mode=mode)
    for x, y, rx, ry in puffs:
        cv.add_ellipse(x - rx * 0.16, y - ry * 0.38, rx * 0.62, ry * 0.52, 0.0, hic, alpha * 0.52, soft=0.65, mode=mode)


def art_moon(cv, mx, my, R, bright="#f6ecd9", shade="#cbb6c2", craters=(), rim="#fff6e6", rim_int=0.4):
    W, H = cv.w, cv.h
    x0 = max(0, int(mx - R - 2))
    x1 = min(W - 1, int(mx + R + 2))
    y0 = max(0, int(my - R - 2))
    y1 = min(H - 1, int(my + R + 2))
    cb = hex2rgb(bright)
    cs = hex2rgb(shade)
    Rr, Gg, Bb = cv.R, cv.G, cv.B
    for y in range(y0, y1 + 1):
        dy = y - my
        base = y * W
        for x in range(x0, x1 + 1):
            dx = x - mx
            d = math.sqrt(dx * dx + dy * dy)
            cov = R + 0.5 - d
            if cov <= 0.0:
                continue
            if cov > 1.0:
                cov = 1.0
            t = 0.5 + (dx * 0.42 + dy * 0.52) / (R * 1.15)
            if t < 0.0:
                t = 0.0
            elif t > 1.0:
                t = 1.0
            t = t * t * (3.0 - 2.0 * t)
            cr = cb[0] + (cs[0] - cb[0]) * t
            cg = cb[1] + (cs[1] - cb[1]) * t
            cbb = cb[2] + (cs[2] - cb[2]) * t
            i = base + x
            ia = 1.0 - cov
            Rr[i] = Rr[i] * ia + cr * cov
            Gg[i] = Gg[i] * ia + cg * cov
            Bb[i] = Bb[i] * ia + cbb * cov
    for (ox, oy, rx, ry, rot) in craters:
        cv.add_ellipse(mx + ox * R, my + oy * R, rx * R, ry * R, rot, mix3(cs, (0.6, 0.55, 0.62), 0.25), 0.24, soft=0.65)
    # lit limb on the upper-left
    cv.add_arc(mx, my, R - 3.0, 3.0, hex2rgb(rim), rim_int, 178.0, 318.0, soft=1.4, ang_soft=14.0)
    cv.add_glow(mx - R * 0.35, my - R * 0.38, R * 0.5, R * 0.5, hex2rgb(rim), 0.10, 2.0)


def quad_bezier(p0, p1, p2, n=60):
    pts = []
    for k in range(n + 1):
        t = k / float(n)
        mt = 1.0 - t
        pts.append((mt * mt * p0[0] + 2 * mt * t * p1[0] + t * t * p2[0],
                    mt * mt * p0[1] + 2 * mt * t * p1[1] + t * t * p2[1]))
    return pts


def cubic_bezier(p0, p1, p2, p3, n=60):
    pts = []
    for k in range(n + 1):
        t = k / float(n)
        mt = 1.0 - t
        a = mt * mt * mt
        b = 3 * mt * mt * t
        c = 3 * mt * t * t
        d = t * t * t
        pts.append((a * p0[0] + b * p1[0] + c * p2[0] + d * p3[0],
                    a * p0[1] + b * p1[1] + c * p2[1] + d * p3[1]))
    return pts


def art_feather(cv, anchor, tip, width, core_color, glow_color, alpha, bend=0.0, shaft=0.5):
    """A translucent backlit feather drawn as two soft ellipses plus a bright shaft."""
    W, H = cv.w, cv.h
    ax, ay = anchor
    tx, ty = tip
    mx, my = (ax + tx) * 0.5, (ay + ty) * 0.5
    dx, dy = tx - ax, ty - ay
    length = math.sqrt(dx * dx + dy * dy)
    ang = math.atan2(dy, dx)
    # bend the midpoint perpendicular to the feather axis
    nx, ny = -dy / length, dx / length
    mx += nx * bend
    my += ny * bend
    cc = hex2rgb(core_color)
    gc = hex2rgb(glow_color)
    # broad, soft vane
    cv.add_ellipse(mx, my, length * 0.52, width, ang, gc, alpha * 0.55, soft=0.85, mode="add")
    # brighter inner vane
    cv.add_ellipse(mx, my, length * 0.46, width * 0.55, ang, cc, alpha * 0.75, soft=0.85, mode="add")
    # bright central shaft
    if shaft > 0.0:
        cv.add_streak(ax, ay, tx, ty, max(0.9, width * 0.10), cc, alpha * shaft, end_fade=0.35)


# --- covers ---------------------------------------------------------------

def cover_neon_rain(path, seed=9001):
    W = H = 1024
    rng = random.Random(seed)
    cv = Canvas(W, H)
    cv.fill_vertical([(0.0, "#04061a"), (0.30, "#080a2c"), (0.60, "#120b31"),
                      (0.82, "#1c0a2b"), (1.0, "#260818")])
    # atmospheric colour washes
    cv.add_glow(0.18 * W, 0.22 * H, 0.62 * W, 0.55 * H, hex2rgb("#1b6cff"), 0.14, 2.3)
    cv.add_glow(0.84 * W, 0.68 * H, 0.62 * W, 0.55 * H, hex2rgb("#ff2a9d"), 0.17, 2.2)
    cv.add_glow(0.52 * W, 0.88 * H, 0.72 * W, 0.30 * H, hex2rgb("#ff3b6b"), 0.08, 2.0)
    cv.add_glow(0.50 * W, 0.08 * H, 0.50 * W, 0.26 * H, hex2rgb("#3a1cff"), 0.09, 2.0)
    cv.add_glow(0.50 * W, 0.855 * H, 0.72 * W, 0.05 * H, hex2rgb("#5b2a7a"), 0.22, 1.7)

    # neon signs / vertical glow bars
    signs = [
        (0.115, 0.30, 0.62, "#ff2fa8", 0.16, 9.0, 0.32),
        (0.872, 0.27, 0.55, "#22d6ff", 0.15, 8.0, 0.30),
        (0.700, 0.18, 0.34, "#ff5a7a", 0.10, 7.0, 0.22),
        (0.935, 0.60, 0.72, "#a06bff", 0.07, 8.0, 0.12),
    ]
    for sx, sy0, sy1, col, gi, gs, ci in signs:
        c = hex2rgb(col)
        cv.add_streak(sx * W, sy0 * H, sx * W, sy1 * H, gs, c, gi, end_fade=0.25)
        cv.add_streak(sx * W, sy0 * H, sx * W, sy1 * H, gs * 0.25, lighten(c, 0.35), ci, end_fade=0.2)

    palette = [("#ff4fb0", 0.42), ("#27d7ff", 0.40), ("#8d6cff", 0.30),
               ("#ff7fd0", 0.30), ("#48f0cf", 0.22), ("#2fb3ff", 0.30),
               ("#ffb86b", 0.18), ("#22e0e6", 0.24)]
    # large out-of-focus bokeh
    for _ in range(14):
        x = rng.uniform(0.04, 0.96) * W
        y = rng.gauss(0.64, 0.15) * H
        if y < 0.36 * H or y > 0.85 * H:
            y = 0.62 * H + rng.uniform(-0.13, 0.13) * H
        r = rng.uniform(46, 98)
        col, ii = palette[rng.randrange(len(palette))]
        c = hex2rgb(col)
        cv.add_bokeh(x, y, r, c, ii * 0.30, edge=0.40, rim=0.04)
        cv.add_glow(x, y, r * 1.35, r * 1.35, c, ii * 0.15, 2.2)
    # smaller bright bokeh discs
    for _ in range(24):
        x = rng.uniform(0.03, 0.97) * W
        y = rng.gauss(0.62, 0.17) * H
        if y < 0.32 * H or y > 0.86 * H:
            y = 0.62 * H + rng.uniform(-0.15, 0.15) * H
        r = rng.uniform(7, 26)
        col, ii = palette[rng.randrange(len(palette))]
        if rng.random() < 0.70:
            # out-of-focus disc: soft edge, very faint rim
            cv.add_bokeh(x, y, r, hex2rgb(col), ii * rng.uniform(0.32, 0.62), edge=0.34, rim=0.06)
        else:
            cv.add_bokeh(x, y, r, hex2rgb(col), ii * rng.uniform(0.45, 0.85), edge=0.16, rim=0.34)
    # a few sharp little glints
    for _ in range(9):
        x = rng.uniform(0.08, 0.92) * W
        y = rng.uniform(0.38, 0.80) * H
        s = rng.uniform(4.0, 9.0)
        c = hex2rgb(rng.choice(["#ff8fd8", "#8fe8ff", "#ffffff"]))
        cv.add_streak(x - s, y, x + s, y, 0.7, c, 0.45, end_fade=0.4)
        cv.add_streak(x, y - s, x, y + s, 0.7, c, 0.45, end_fade=0.4)
        cv.add_glow(x, y, s * 0.7, s * 0.7, c, 0.8, 2.0)

    # wet-street reflections
    for _ in range(30):
        y = rng.uniform(0.868, 0.985) * H
        x = rng.uniform(0.05, 0.95) * W
        depth = (y / H - 0.86) / 0.14
        ln = rng.uniform(30, 150) * (0.55 + 0.9 * depth)
        col, ii = palette[rng.randrange(len(palette))]
        cv.add_streak(max(0, x - ln), y, min(W, x + ln * rng.uniform(0.5, 0.9)), y, 1.1,
                      hex2rgb(col), ii * rng.uniform(0.12, 0.27), end_fade=0.65, sigma_y=rng.uniform(2.0, 5.0))
    # broken horizon line dissolving into the wet street
    for _ in range(11):
        x = rng.uniform(0.02, 1.03) * W
        ln = rng.uniform(28, 105)
        col, ii = palette[rng.randrange(len(palette))]
        yy = 0.852 * H + rng.uniform(-0.004, 0.006) * H
        cv.add_streak(x - ln, yy, x + ln, yy, 0.9, lighten(hex2rgb(col), 0.25), ii * rng.uniform(0.12, 0.24),
                      end_fade=0.65, sigma_y=1.2)

    # rain streaks
    rain_cols = ["#d9efff", "#a8e6ff", "#ffc2ea", "#cfe0ff", "#ffffff", "#ff8fcf"]
    for i in range(250):
        x = rng.uniform(-0.06, 1.06) * W
        y = rng.uniform(-0.10, 1.0)
        if i < 24:
            ln = rng.uniform(0.13, 0.28)
            sig = rng.uniform(3.0, 6.5)
            inten = rng.uniform(0.022, 0.055)
        else:
            ln = rng.uniform(0.045, 0.19)
            sig = rng.uniform(0.55, 1.35)
            inten = rng.uniform(0.06, 0.25)
        dx = -ln * rng.uniform(0.16, 0.24)
        col = hex2rgb(rng.choice(rain_cols))
        cv.add_streak(x, y * H, x + dx * W, (y + ln) * H, sig, col, inten, end_fade=0.4)

    cv.adjust_contrast(1.04, 0.0)
    cv.apply_vignette(0.44, power=2.0, tint=(0.01, 0.005, 0.035))
    cv.apply_grain(0.016, seed + 1)
    cv.save_ppm(path)


def cover_ocean_4am(path, seed=9002):
    W = H = 1024
    rng = random.Random(seed)
    cv = Canvas(W, H)
    yh = 0.575
    cv.fill_vertical([(0.0, "#01030c"), (0.20, "#030b18"), (0.40, "#07192c"), (0.51, "#0b273c"),
                      (0.568, "#133d55"), (0.578, "#0c293f"), (0.66, "#071a2b"), (0.82, "#040f1d"),
                      (1.0, "#01050d")])
    cv.add_glow(0.70 * W, 0.30 * H, 0.52 * W, 0.30 * H, hex2rgb("#6aa6c9"), 0.10, 2.0)
    cv.add_glow(0.70 * W, yh * H, 0.38 * W, 0.09 * H, hex2rgb("#9fc4d8"), 0.24, 1.6)
    cv.add_glow(0.25 * W, yh * H, 0.40 * W, 0.05 * H, hex2rgb("#4c7d9c"), 0.15, 1.6)
    cv.add_glow(0.12 * W, 0.62 * H, 0.30 * W, 0.20 * H, hex2rgb("#1d3f5e"), 0.10, 2.0)

    art_stars(cv, rng, 240, 0.0, 0.53, colors=("#cfe4f6", "#e8f2ff", "#b7c8ee"), inten=(0.10, 0.55),
              radii=(0.8, 2.0), big=7)

    # moon with halo
    mx, my, mR = 0.715 * W, 0.268 * H, 54.0
    cv.add_glow(mx, my, mR * 2.5, mR * 2.5, hex2rgb("#d7e6f0"), 0.34, 2.0)
    cv.add_glow(mx, my, mR * 4.7, mR * 4.7, hex2rgb("#8fb7cf"), 0.15, 2.2)
    cv.add_glow(mx, my, mR * 8.5, mR * 8.5, hex2rgb("#44708f"), 0.09, 2.0)
    art_moon(cv, mx, my, mR, bright="#f2f3e7", shade="#b9c4c8",
             craters=[(-0.35, -0.22, 0.20, 0.16, 0.3), (0.12, -0.30, 0.10, 0.09, 0.1),
                      (-0.10, 0.22, 0.26, 0.20, 0.5), (0.38, 0.06, 0.14, 0.11, 0.2),
                      (-0.42, 0.28, 0.09, 0.08, 0.0), (0.12, 0.45, 0.08, 0.07, 0.4)],
             rim="#ffffff", rim_int=0.35)

    # silver horizon glow and line
    cv.add_glow(mx - 0.03 * W, yh * H + 0.012 * H, 0.30 * W, 0.040 * H, hex2rgb("#c9deea"), 0.26, 1.8)
    cv.add_glow(mx, yh * H + 0.020 * H, 0.46 * W, 0.055 * H, hex2rgb("#6e98b3"), 0.15, 1.8)
    cv.add_streak(0.06 * W, yh * H, 0.95 * W, yh * H, 1.1, hex2rgb("#bcd7e6"), 0.32, end_fade=0.45, sigma_y=0.85)
    cv.add_streak(mx - 0.24 * W, yh * H, mx + 0.22 * W, yh * H, 1.9, hex2rgb("#e8f2f5"), 0.5,
                  end_fade=0.6, sigma_y=1.3)

    # darker swell bands
    for _ in range(9):
        depth = rng.random()
        y = (yh + 0.03 + depth * 0.38) * H
        cv.add_glow(rng.uniform(0.15, 0.85) * W, y, rng.uniform(0.25, 0.48) * W, rng.uniform(4, 12),
                    hex2rgb("#01060f"), rng.uniform(0.06, 0.14), 1.5, mode="sub")

    # moon glade and scattered wave glints
    for i in range(300):
        depth = rng.random() ** 1.65
        y = (yh + 0.010 + depth * (0.99 - yh - 0.012)) * H
        spread = (0.035 + 0.30 * depth) * W
        if rng.random() < 0.82:
            x = mx + rng.gauss(0.0, spread * 0.42)
        else:
            x = rng.uniform(0.03, 0.97) * W
        if x < 0.01 * W or x > 0.99 * W:
            continue
        ln = (0.010 + 0.095 * depth * rng.random()) * W
        colw = max(0.10, 1.0 - abs(x - mx) / (0.42 * W))
        col = mix3(hex2rgb("#8fb3cc"), hex2rgb("#f2f8fa"), rng.uniform(0.2, 1.0) * colw)
        inten = (0.08 + 0.26 * rng.random()) * (0.55 + 0.55 * depth) * (0.45 + 0.55 * colw)
        cv.add_streak(x - ln, y, x + ln, y, 0.85, col, inten, end_fade=0.65, sigma_y=rng.uniform(0.65, 1.35))

    # dark foreground waves with soft crest highlights
    cv.add_ellipse(0.04 * W, 1.03 * H, 0.66 * W, 0.155 * H, -0.055, hex2rgb("#01050c"), 0.94, soft=0.45)
    cv.add_ellipse(0.98 * W, 1.06 * H, 0.58 * W, 0.135 * H, 0.05, hex2rgb("#01050c"), 0.94, soft=0.45)
    cv.add_ellipse(0.20 * W, 0.962 * H, 0.30 * W, 0.030 * H, -0.075, hex2rgb("#01050c"), 0.62, soft=0.7)
    crest = mix3(hex2rgb("#8fb3cc"), hex2rgb("#dbe9f0"), 0.4)
    for k in range(7):
        x0 = (0.02 + k * 0.085) * W
        y0 = (0.922 - 0.0009 * W * 0.085 * k * 0.5) * H
        cv.add_streak(x0, y0, x0 + 0.11 * W, y0 - 0.018 * H, 1.0, crest, 0.18, end_fade=0.7, sigma_y=1.3)

    cv.apply_vignette(0.40, power=2.1, tint=(0.004, 0.012, 0.03))
    cv.apply_grain(0.014, seed + 1)
    cv.save_ppm(path)


def cover_cloud_walk(path, seed=9003):
    W = H = 1024
    rng = random.Random(seed)
    cv = Canvas(W, H)
    cv.fill_vertical([(0.0, "#53458b"), (0.18, "#7e61a8"), (0.38, "#b485bd"), (0.56, "#dfa1b7"),
                      (0.72, "#f3b49f"), (0.86, "#f6c59e"), (1.0, "#efc9ae")])
    # cool top-left wash + warm low sun
    cv.add_glow(0.14 * W, 0.12 * H, 0.48 * W, 0.34 * H, hex2rgb("#6a5cba"), 0.28, 2.0)
    cv.add_glow(0.66 * W, 0.34 * H, 0.44 * W, 0.36 * H, hex2rgb("#ffe0b8"), 0.46, 2.0)
    cv.add_glow(0.66 * W, 0.34 * H, 0.16 * W, 0.15 * H, hex2rgb("#fff2d8"), 0.50, 2.0)
    cv.add_disc(0.66 * W, 0.342 * H, 24.0, hex2rgb("#fff5e2"), 0.62, mode="over", aa=1.6)

    # high, thin distant clouds
    art_cloud_cluster(cv, 0.22 * W, 0.27 * H, 0.38 * W, 0.10 * H, rng, body="#f0d9e6",
                      shadow="#b58cc0", hi="#fff0e8", alpha=0.30, n=6)
    art_cloud_cluster(cv, 0.84 * W, 0.225 * H, 0.34 * W, 0.095 * H, rng, body="#f0d8e3",
                      shadow="#b58cc0", hi="#ffefe6", alpha=0.28, n=6)
    art_cloud_cluster(cv, 0.54 * W, 0.465 * H, 0.30 * W, 0.075 * H, rng, body="#f7d6d8",
                      shadow="#cf98ab", hi="#fff0e2", alpha=0.26, n=5)
    # main billowing banks
    art_cloud_cluster(cv, 0.26 * W, 0.635 * H, 0.50 * W, 0.21 * H, rng, body="#f9e2e7",
                      shadow="#a978ae", hi="#fff6ee", alpha=0.62, n=11)
    art_cloud_cluster(cv, 0.75 * W, 0.715 * H, 0.52 * W, 0.20 * H, rng, body="#f6d6dc",
                      shadow="#b07aa4", hi="#ffece4", alpha=0.60, n=11)
    art_cloud_cluster(cv, 0.13 * W, 0.455 * H, 0.30 * W, 0.105 * H, rng, body="#f6dce6",
                      shadow="#b78bb5", hi="#fff2ea", alpha=0.44, n=7)
    art_cloud_cluster(cv, 0.88 * W, 0.485 * H, 0.30 * W, 0.105 * H, rng, body="#f5d8e0",
                      shadow="#b78bb5", hi="#fff0e6", alpha=0.42, n=7)
    # soft foreground sea of clouds along the bottom
    art_cloud_cluster(cv, 0.50 * W, 0.945 * H, 0.88 * W, 0.215 * H, rng, body="#f8d9d4",
                      shadow="#b888aa", hi="#fff0e2", alpha=0.55, n=12)
    art_cloud_cluster(cv, 0.12 * W, 0.83 * H, 0.34 * W, 0.11 * H, rng, body="#f7d5d7",
                      shadow="#b684a9", hi="#fff1e5", alpha=0.40, n=6)
    art_cloud_cluster(cv, 0.92 * W, 0.86 * H, 0.36 * W, 0.115 * H, rng, body="#f4d2d6",
                      shadow="#b684a9", hi="#ffefe3", alpha=0.42, n=6)

    # drifting light motes / wind lines
    for _ in range(30):
        x = rng.uniform(0.05, 0.95) * W
        y = rng.uniform(0.25, 0.80) * H
        r = rng.uniform(1.0, 2.4)
        cv.add_glow(x, y, r * 2.6, r * 2.6, hex2rgb("#fff4e4"), rng.uniform(0.18, 0.5), 2.0)
    for _ in range(6):
        y = rng.uniform(0.18, 0.52) * H
        x = rng.uniform(0.05, 0.7) * W
        ln = rng.uniform(60, 180)
        cv.add_streak(x, y, x + ln, y - rng.uniform(6, 22), 1.0, hex2rgb("#fff2e6"),
                      rng.uniform(0.07, 0.15), end_fade=0.6, sigma_y=0.9)

    cv.adjust_contrast(1.03, 0.0)
    cv.apply_vignette(0.34, power=2.2, tint=(0.17, 0.075, 0.22))
    cv.apply_grain(0.014, seed + 1)
    cv.save_ppm(path)


def art_glass_sphere(cv, cx, cy, R):
    """Per-pixel shaded glass sphere with prismatic refraction bands and rim light."""
    W, H = cv.w, cv.h
    x0 = max(0, int(cx - R - 2))
    x1 = min(W - 1, int(cx + R + 2))
    y0 = max(0, int(cy - R - 2))
    y1 = min(H - 1, int(cy + R + 2))
    Lx, Ly, Lz = -0.52, -0.60, 0.61
    ln = math.sqrt(Lx * Lx + Ly * Ly + Lz * Lz)
    Lx, Ly, Lz = Lx / ln, Ly / ln, Lz / ln
    c_deep = hex2rgb("#071a36")
    c_mid = hex2rgb("#2f56b6")
    c_high = hex2rgb("#7fe0e6")
    c_violet = hex2rgb("#7a3fe4")
    c_rose = hex2rgb("#ff7ad1")
    Rr, Gg, Bb = cv.R, cv.G, cv.B
    for y in range(y0, y1 + 1):
        ny = (y - cy) / R
        base = y * W
        for x in range(x0, x1 + 1):
            nx = (x - cx) / R
            rr = nx * nx + ny * ny
            if rr >= 1.0:
                continue
            d = math.sqrt(rr)
            nz = math.sqrt(1.0 - rr)
            cov = (1.0 - d) * R + 0.5
            if cov <= 0.0:
                continue
            if cov > 1.0:
                cov = 1.0
            ndl = nx * Lx + ny * Ly + nz * Lz
            if ndl < 0.0:
                ndl = 0.0
            # body gradient
            t = smoothstep01(ndl * 0.85 + 0.05)
            cr = c_deep[0] + (c_mid[0] - c_deep[0]) * t
            cg = c_deep[1] + (c_mid[1] - c_deep[1]) * t
            cb = c_deep[2] + (c_mid[2] - c_deep[2]) * t
            # cyan internal light from the upper-left
            gl = 0.40 * (ndl ** 1.7) + 0.08
            cr += (c_high[0] - cr) * gl
            cg += (c_high[1] - cg) * gl
            cb += (c_high[2] - cb) * gl
            # prismatic bands, stronger in the lower/right refracted half
            wr = clamp01(0.30 + 0.65 * (-nx * 0.45 + ny * 0.62))
            b1 = 0.5 + 0.5 * math.sin((nx * 2.4 + ny * 1.1 + nz * 2.2) * 3.0 + 1.0)
            b2 = 0.5 + 0.5 * math.sin((nx * 0.8 + ny * 2.6 - nz * 1.4) * 2.3 + 0.4)
            b3 = 0.5 + 0.5 * math.sin((nx * 1.9 - ny * 2.0 + 0.6 * nz) * 4.1 + 2.0)
            k1 = b1 * 0.42 * wr
            k2 = b2 * 0.32 * wr
            k3 = b3 * 0.22 * (1.0 - wr)
            cr = cr + (c_violet[0] - cr) * k1 + (c_rose[0] - cr) * k2 + (c_high[0] - cr) * k3
            cg = cg + (c_violet[1] - cg) * k1 + (c_rose[1] - cg) * k2 + (c_high[1] - cg) * k3
            cb = cb + (c_violet[2] - cb) * k1 + (c_rose[2] - cb) * k2 + (c_high[2] - cb) * k3
            # inner luminous core
            core = math.exp(-(((nx + 0.30) / 0.42) ** 2 + ((ny + 0.34) / 0.36) ** 2))
            cr += c_high[0] * 0.20 * core
            cg += c_high[1] * 0.20 * core
            cb += c_high[2] * 0.20 * core
            # specular highlights
            spec = math.exp(-(((nx + 0.36) / 0.085) ** 2 + ((ny + 0.40) / 0.070) ** 2))
            spec2 = math.exp(-(((nx + 0.15) / 0.032) ** 2 + ((ny + 0.19) / 0.028) ** 2))
            spec3 = math.exp(-(((nx - 0.22) / 0.20) ** 2 + ((ny - 0.30) / 0.10) ** 2))
            cr += spec * 0.90 + spec2 * 0.55 + spec3 * 0.10
            cg += spec * 0.95 + spec2 * 0.60 + spec3 * 0.08
            cb += spec * 1.00 + spec2 * 0.65 + spec3 * 0.18
            # rim: cool cyan on the lit side, magenta/violet on the dark side
            rim = 1.0 - nz
            lw = clamp01(0.5 + 0.5 * (-nx * 0.6 - ny * 0.6))
            rr3 = rim ** 2.6
            rr4 = rim ** 6.0
            cr += (c_high[0] * lw + c_rose[0] * (1.0 - lw)) * rr3 * 0.62 + c_high[0] * rr4 * 0.30
            cg += (c_high[1] * lw + c_rose[1] * (1.0 - lw)) * rr3 * 0.62 + c_high[1] * rr4 * 0.30
            cb += (c_high[2] * lw + c_rose[2] * (1.0 - lw)) * rr3 * 0.62 + c_high[2] * rr4 * 0.30
            i = base + x
            ia = 1.0 - cov
            Rr[i] = Rr[i] * ia + cr * cov
            Gg[i] = Gg[i] * ia + cg * cov
            Bb[i] = Bb[i] * ia + cb * cov


def cover_glass_planet(path, seed=9004):
    W = H = 1024
    rng = random.Random(seed)
    cv = Canvas(W, H)
    cv.fill_vertical([(0.0, "#03131c"), (0.28, "#061426"), (0.55, "#0c1032"), (0.80, "#190b35"),
                      (1.0, "#0a061c")])
    cv.add_glow(0.18 * W, 0.20 * H, 0.60 * W, 0.55 * H, hex2rgb("#0fb7c4"), 0.22, 2.2)
    cv.add_glow(0.82 * W, 0.82 * H, 0.62 * W, 0.55 * H, hex2rgb("#6b32ff"), 0.25, 2.2)
    cv.add_glow(0.08 * W, 0.85 * H, 0.45 * W, 0.40 * H, hex2rgb("#d02a9a"), 0.10, 2.2)
    cx, cy, R = 0.50 * W, 0.505 * H, 0.262 * W

    # star field (some behind the halos)
    art_stars(cv, rng, 170, 0.015, 0.985, colors=("#bfe9f4", "#e6fbff", "#c9b8ff", "#ffd7f4"),
              inten=(0.10, 0.55), radii=(0.8, 2.0), big=8)

    # big faint refraction rings behind the planet
    cv.add_arc(cx, cy, R * 1.52, 1.8, hex2rgb("#4fd6e0"), 0.16, 0, 360, soft=1.0)
    cv.add_arc(cx, cy, R * 1.68, 1.4, hex2rgb("#9a6bff"), 0.13, 0, 360, soft=1.0)
    cv.add_ellipse_ring(cx, cy, R * 1.42, R * 0.44, -0.32, 2.2, hex2rgb("#57dbe8"), 0.20, soft=1.0)
    cv.add_ellipse_ring(cx, cy, R * 1.78, R * 0.58, -0.32, 1.8, hex2rgb("#9a6bff"), 0.13, soft=1.0)
    # halo
    cv.add_glow(cx, cy, R * 2.05, R * 2.05, hex2rgb("#2ad0dd"), 0.20, 2.2)
    cv.add_glow(cx + R * 0.25, cy + R * 0.15, R * 1.8, R * 1.8, hex2rgb("#7b3fe4"), 0.18, 2.2)
    cv.add_glow(cx, cy, R * 1.35, R * 1.35, hex2rgb("#b7f4ff"), 0.10, 2.2)

    art_glass_sphere(cv, cx, cy, R)

    # caustic light pool below the sphere
    cv.add_glow(cx + R * 0.40, cy + R * 1.04, R * 1.35, R * 0.16, hex2rgb("#8a6bff"), 0.30, 1.8)
    cv.add_glow(cx + R * 0.10, cy + R * 1.06, R * 0.55, R * 0.07, hex2rgb("#7fe0ee"), 0.34, 1.8)
    cv.add_streak(cx - R * 0.35, cy + R * 1.05, cx + R * 1.15, cy + R * 1.05, 1.2,
                  hex2rgb("#b7f4ff"), 0.28, end_fade=0.55, sigma_y=1.6)

    # prismatic rim splinters hugging the sphere
    cv.add_arc(cx, cy, R + 7.0, 2.6, hex2rgb("#8ff4f4"), 0.42, 8.0, 108.0, soft=1.2, ang_soft=22.0, taper=0.6)
    cv.add_arc(cx, cy, R + 16.0, 1.8, hex2rgb("#b27cff"), 0.28, 40.0, 140.0, soft=1.0, ang_soft=24.0, taper=0.6)
    cv.add_arc(cx, cy, R + 3.0, 2.2, hex2rgb("#ffffff"), 0.26, 178.0, 252.0, soft=1.2, ang_soft=20.0, taper=0.6)

    # orbiting glass shards / glints
    orbit_pts = []
    for k in range(11):
        ang = -2.55 + k * 0.52
        t = ang
        ex, ey = cx + 1.46 * R * math.cos(t) + R * 0.10 * math.cos(t * 2.0), cy + 0.46 * R * math.sin(t) - R * 0.02
        orbit_pts.append((ex, ey))
    for (ex, ey) in orbit_pts:
        if rng.random() < 0.25:
            continue
        if math.hypot(ex - cx, ey - cy) < R * 1.08:
            continue
        s = rng.uniform(2.0, 5.5)
        col = hex2rgb(rng.choice(["#bff6ff", "#e8fbff", "#d6b8ff", "#ffd0f2", "#9feaf2"]))
        cv.add_glow(ex, ey, s * 2.4, s * 2.4, col, 0.85, 2.0)
        cv.add_streak(ex - s * 1.8, ey, ex + s * 1.8, ey, 0.6, col, 0.5, end_fade=0.4)
        if rng.random() < 0.45:
            cv.add_streak(ex, ey - s * 1.4, ex, ey + s * 1.4, 0.6, col, 0.4, end_fade=0.4)

    # a few extra far sparkles
    for _ in range(9):
        x = rng.uniform(0.06, 0.94) * W
        y = rng.uniform(0.05, 0.92) * H
        if math.hypot(x - cx, y - cy) < R * 1.12:
            continue
        s = rng.uniform(4.0, 9.0)
        col = hex2rgb(rng.choice(["#c8f6ff", "#e9ccff", "#ffffff"]))
        cv.add_streak(x - s, y, x + s, y, 0.65, col, 0.5, end_fade=0.4)
        cv.add_streak(x, y - s, x, y + s, 0.65, col, 0.5, end_fade=0.4)
        cv.add_glow(x, y, s * 0.6, s * 0.6, col, 0.9, 2.0)

    cv.adjust_contrast(1.04, 0.0)
    cv.apply_vignette(0.38, power=2.1, tint=(0.008, 0.008, 0.035))
    cv.apply_grain(0.014, seed + 1)
    cv.save_ppm(path)


def art_banded_sun(cv, cx, cy, R, top, bottom, horizon_y, bands):
    """Retro-editorial sun disc with horizontal slice bands, clipped at the horizon."""
    W, H = cv.w, cv.h
    ct = hex2rgb(top)
    cbm = hex2rgb(bottom)
    x0 = max(0, int(cx - R - 2))
    x1 = min(W - 1, int(cx + R + 2))
    y0 = max(0, int(cy - R - 2))
    y1 = min(H - 1, int(horizon_y) + 1, int(cy + R + 2))
    Rr, Gg, Bb = cv.R, cv.G, cv.B
    for y in range(y0, y1 + 1):
        dy = y - cy
        base = y * W
        tt = (dy + R) / (2.0 * R)
        tcl = 0.0 if tt < 0.0 else (1.0 if tt > 1.0 else tt)
        ts = tcl * tcl * (3.0 - 2.0 * tcl)
        cr = ct[0] + (cbm[0] - ct[0]) * ts
        cg = ct[1] + (cbm[1] - ct[1]) * ts
        cb = ct[2] + (cbm[2] - ct[2]) * ts
        skip = False
        for tc, th in bands:
            if abs(tt - tc) < th:
                skip = True
                break
        if skip:
            continue
        for x in range(x0, x1 + 1):
            dx = x - cx
            d = math.sqrt(dx * dx + dy * dy)
            cov = R + 0.6 - d
            if cov <= 0.0:
                continue
            if cov > 1.0:
                cov = 1.0
            i = base + x
            ia = 1.0 - cov
            Rr[i] = Rr[i] * ia + cr * cov
            Gg[i] = Gg[i] * ia + cg * cov
            Bb[i] = Bb[i] * ia + cb * cov


def cover_summer_radio(path, seed=9005):
    W = H = 1024
    rng = random.Random(seed)
    cv = Canvas(W, H)
    yh = 0.66
    cv.fill_vertical([(0.0, "#130823"), (0.20, "#35122f"), (0.38, "#6b213b"), (0.52, "#a63a44"),
                      (0.61, "#d95d45"), (0.655, "#f08a4c"), (0.665, "#8a2f44"), (0.74, "#5a1e3f"),
                      (0.86, "#2f1233"), (1.0, "#160a22")])
    # warm haze
    cv.add_glow(0.50 * W, 0.58 * H, 0.65 * W, 0.38 * H, hex2rgb("#ff9a4f"), 0.20, 2.1)
    cv.add_glow(0.50 * W, yh * H, 0.70 * W, 0.06 * H, hex2rgb("#ffbe6a"), 0.32, 1.8)
    cv.add_glow(0.18 * W, 0.16 * H, 0.35 * W, 0.25 * H, hex2rgb("#5b2a8a"), 0.12, 2.0)

    # small high clouds in the plum sky
    for cx0, cy0, rx, ry, a in [(0.18, 0.22, 0.20, 0.018, 0.30), (0.80, 0.19, 0.17, 0.015, 0.26),
                                (0.35, 0.33, 0.24, 0.020, 0.24), (0.72, 0.36, 0.20, 0.016, 0.22),
                                (0.10, 0.49, 0.25, 0.022, 0.38), (0.90, 0.50, 0.24, 0.020, 0.34),
                                (0.50, 0.585, 0.30, 0.018, 0.34)]:
        cv.add_ellipse(cx0 * W, cy0 * H, rx * W, ry * H, 0.0, hex2rgb("#37142f"), a, soft=0.85)
        cv.add_ellipse((cx0 - 0.02) * W, (cy0 - 0.006) * H, rx * 0.8 * W, ry * 0.45 * H, 0.0,
                       hex2rgb("#ff9b62"), a * 0.34, soft=0.85, mode="add")

    # sun with halo, then its banded disc
    sx, sy, sR = 0.50 * W, 0.598 * H, 0.112 * W
    cv.add_glow(sx, sy, sR * 4.6, sR * 4.2, hex2rgb("#ff9f52"), 0.30, 2.2)
    cv.add_glow(sx, sy, sR * 2.6, sR * 2.4, hex2rgb("#ffc673"), 0.34, 2.0)
    cv.add_glow(sx, sy, sR * 1.45, sR * 1.4, hex2rgb("#ffe3a1"), 0.34, 2.0)
    art_banded_sun(cv, sx, sy, sR, "#fff0c4", "#ff9f55", yh * H,
                   bands=[(0.56, 0.018), (0.635, 0.026), (0.705, 0.017), (0.762, 0.032)])

    # radio-wave arcs above the sun
    arcs = [(0.170, 3.2, 0.32, 184, 356), (0.235, 2.8, 0.25, 189, 351), (0.305, 2.4, 0.20, 193, 347),
            (0.385, 2.0, 0.16, 197, 343), (0.475, 1.7, 0.12, 201, 339), (0.565, 1.4, 0.09, 205, 335)]
    for rr, th, it, a0, a1 in arcs:
        cv.add_arc(sx, sy, rr * W, th, hex2rgb("#ffe5b3"), it, a0, a1, soft=1.1, ang_soft=14.0, taper=0.25)
        cv.add_arc(sx, sy, rr * W, th * 3.2, hex2rgb("#ff9c5a"), it * 0.20, a0, a1, soft=3.0, ang_soft=14.0, taper=0.3)
    # tuner dial ticks along the 4th arc
    rd = 0.385 * W
    for k in range(17):
        ang = math.radians(202.0 + k * 8.25)
        ca, sa = math.cos(ang), math.sin(ang)
        major = (k % 4 == 0)
        r_in = rd + 5.0
        r_out = rd + (18.0 if major else 11.0)
        cv.add_line(sx + r_in * ca, sy + r_in * sa, sx + r_out * ca, sy + r_out * sa,
                    2.0 if major else 1.3, hex2rgb("#ffe9bc"), 0.58 if major else 0.38, mode="add", aa=1.0)

    # dark seaboard and its reflection of the sun
    cv.blend_vertical(yh * H, 1.01 * H, [(0.0, "#b2454a"), (0.12, "#7c2c45"), (0.38, "#4a1a3c"),
                                         (0.72, "#28102f"), (1.0, "#130822")], alpha=0.86)
    yh_px = yh * H
    for _ in range(42):
        depth = rng.random() ** 1.6
        y = yh_px + (0.008 + depth * 0.315) * H
        x = sx + rng.gauss(0.0, (0.035 + 0.075 * depth) * W)
        ln = (0.012 + 0.085 * depth * rng.random()) * W
        col = mix3(hex2rgb("#ff8b4b"), hex2rgb("#ffe0a3"), rng.uniform(0.2, 1.0) * (1.0 - 0.5 * depth))
        cv.add_streak(x - ln, y, x + ln, y, 0.9, col, (0.20 + 0.22 * rng.random()) * (1.0 - 0.55 * depth),
                      end_fade=0.6, sigma_y=rng.uniform(0.7, 1.6))
    for _ in range(11):
        depth = rng.random()
        y = yh_px + (0.035 + depth * 0.30) * H
        cv.add_glow(rng.uniform(0.1, 0.9) * W, y, rng.uniform(0.18, 0.40) * W, rng.uniform(2.5, 6.0),
                    hex2rgb("#220d2c"), rng.uniform(0.10, 0.22), 1.6, mode="sub")
    cv.add_streak(0.03 * W, yh_px, 0.97 * W, yh_px, 1.1, hex2rgb("#ffcf8d"), 0.36, end_fade=0.35, sigma_y=1.0)
    cv.add_streak(sx - 0.24 * W, yh_px, sx + 0.24 * W, yh_px, 2.0, hex2rgb("#ffe6b4"), 0.55, end_fade=0.55, sigma_y=1.4)

    # tiny distant birds for scale
    for bx, by, s, a in [(0.20, 0.30, 11.0, 0.55), (0.255, 0.272, 8.0, 0.45), (0.30, 0.315, 6.0, 0.38)]:
        cv.add_line(bx * W - s, by * H, bx * W, by * H + s * 0.55, 2.0, hex2rgb("#2a1028"), a, mode="over")
        cv.add_line(bx * W, by * H + s * 0.55, bx * W + s, by * H, 2.0, hex2rgb("#2a1028"), a, mode="over")

    cv.adjust_contrast(1.03, 0.0)
    cv.apply_vignette(0.30, power=2.1, tint=(0.09, 0.035, 0.13))
    cv.apply_grain(0.015, seed + 1)
    cv.save_ppm(path)


def art_night_cloud(cv, cx, cy, w, h, rng, body="#180b20", rim="#9a7aa8", alpha=0.75, n=8):
    """Dark cloud bank with a thin moonlit top rim (long soft overlapping puffs)."""
    puffs = []
    for k in range(n):
        u = (k / float(max(1, n - 1))) * 2.0 - 1.0
        prof = max(0.30, math.cos(u * math.pi * 0.5) ** 0.7)
        ox = u * 0.34 * w + rng.gauss(0.0, 0.030) * w
        oy = -h * rng.uniform(0.0, 0.24) * prof
        rx = w * rng.uniform(0.125, 0.205) * prof
        ry = h * rng.uniform(0.26, 0.48) * prof
        puffs.append((cx + ox, cy + oy, max(8.0, rx), max(4.0, ry)))
    rimc = hex2rgb(rim)
    bodyc = hex2rgb(body)
    # faint moonlit energy along the upper edges
    for x, y, rx, ry in puffs:
        cv.add_ellipse(x, y - ry * 0.42, rx * 1.02, ry * 0.60, 0.0, rimc, alpha * 0.13, soft=0.92, mode="add")
    # main body
    for x, y, rx, ry in sorted(puffs, key=lambda q: q[1]):
        cv.add_ellipse(x, y, rx, ry, 0.0, bodyc, alpha * 0.72, soft=0.72)
    # deeper shadow at the base
    for x, y, rx, ry in puffs:
        cv.add_ellipse(x, y + ry * 0.48, rx * 1.04, ry * 0.62, 0.0, bodyc, alpha * 0.62, soft=0.74)


def cover_moonlight(path, seed=9006):
    W = H = 1024
    rng = random.Random(seed)
    cv = Canvas(W, H)
    cv.fill_vertical([(0.0, "#07030d"), (0.20, "#110716"), (0.42, "#1f0e24"), (0.62, "#2b1231"),
                      (0.82, "#190a20"), (1.0, "#090410")])
    cv.add_glow(0.50 * W, 0.52 * H, 0.64 * W, 0.56 * H, hex2rgb("#5a2c66"), 0.27, 2.0)
    cv.add_glow(0.37 * W, 0.40 * H, 0.46 * W, 0.43 * H, hex2rgb("#7b4a86"), 0.15, 2.2)
    cv.add_glow(0.85 * W, 0.14 * H, 0.40 * W, 0.30 * H, hex2rgb("#2b1a55"), 0.12, 2.0)

    art_stars(cv, rng, 330, 0.01, 0.78, colors=("#e8d9ff", "#f6ecff", "#cfd6ff", "#ffe8d6"),
              inten=(0.08, 0.55), radii=(0.7, 1.8), big=11)
    # one quiet shooting star
    cv.add_streak(0.715 * W, 0.135 * H, 0.845 * W, 0.205 * H, 0.9, hex2rgb("#fff1e2"), 0.55, end_fade=0.6)
    cv.add_glow(0.845 * W, 0.205 * H, 3.6, 3.6, hex2rgb("#ffffff"), 0.9, 2.0)
    cv.add_glow(0.845 * W, 0.205 * H, 9.0, 9.0, hex2rgb("#ffe9d6"), 0.25, 2.0)

    # moon
    mx, my, mR = 0.38 * W, 0.415 * H, 0.165 * W
    cv.add_glow(mx, my, mR * 2.15, mR * 2.15, hex2rgb("#d8b9dc"), 0.20, 2.0)
    cv.add_glow(mx, my, mR * 3.6, mR * 3.6, hex2rgb("#8a5f9d"), 0.11, 2.1)
    cv.add_glow(mx, my, mR * 6.0, mR * 6.0, hex2rgb("#4a2d63"), 0.07, 2.0)
    cv.add_arc(mx, my, mR * 1.34, 2.0, hex2rgb("#b89bd0"), 0.10, 0, 360, soft=1.2)
    cv.add_arc(mx, my, mR * 1.58, 1.2, hex2rgb("#a98bc4"), 0.07, 0, 360, soft=1.2)
    art_moon(cv, mx, my, mR, bright="#f7ecdb", shade="#c7b1c2", rim="#fff5e6", rim_int=0.30,
             craters=[(-0.34, -0.20, 0.20, 0.16, 0.3), (0.20, -0.36, 0.11, 0.09, 0.2),
                      (-0.08, 0.20, 0.30, 0.22, 0.6), (0.38, 0.05, 0.16, 0.13, 0.3),
                      (-0.45, 0.30, 0.10, 0.09, 0.1), (0.15, 0.46, 0.09, 0.07, 0.4),
                      (0.34, 0.36, 0.12, 0.10, 0.2), (-0.10, -0.48, 0.08, 0.06, 0.5)])
    # broad maria (very subtle)
    cv.add_ellipse(mx - 0.10 * mR, my - 0.05 * mR, 0.55 * mR, 0.42 * mR, 0.4, hex2rgb("#a993ad"), 0.10, soft=0.85)
    cv.add_ellipse(mx + 0.16 * mR, my + 0.25 * mR, 0.34 * mR, 0.25 * mR, 0.1, hex2rgb("#a993ad"), 0.08, soft=0.85)

    # a wispy cloud crossing the lower moon
    art_night_cloud(cv, 0.545 * W, 0.60 * H, 0.54 * W, 0.050 * H, rng, body="#170b20",
                    rim="#b592c4", alpha=0.58, n=6)
    # bottom cloud bank
    art_night_cloud(cv, 0.24 * W, 0.855 * H, 0.63 * W, 0.105 * H, rng, body="#0f0717",
                    rim="#80608f", alpha=0.80, n=8)
    art_night_cloud(cv, 0.79 * W, 0.895 * H, 0.66 * W, 0.115 * H, rng, body="#0b0512",
                    rim="#6e527f", alpha=0.86, n=8)
    art_night_cloud(cv, 0.50 * W, 0.965 * H, 0.92 * W, 0.125 * H, rng, body="#08030e",
                    rim="#5c416d", alpha=0.92, n=10)

    # soft ground mist / moonlit dew
    for _ in range(26):
        x = rng.uniform(0.05, 0.95) * W
        y = rng.uniform(0.60, 0.90) * H
        r = rng.uniform(1.0, 2.2)
        cv.add_glow(x, y, r * 2.4, r * 2.4, hex2rgb("#e8d3f2"), rng.uniform(0.10, 0.30), 2.0)

    cv.adjust_contrast(1.04, 0.0)
    cv.apply_vignette(0.46, power=2.05, tint=(0.028, 0.010, 0.048))
    cv.apply_grain(0.016, seed + 1)
    cv.save_ppm(path)


def cover_city_slowmo(path, seed=9007):
    W = H = 1024
    rng = random.Random(seed)
    cv = Canvas(W, H)
    cv.fill_vertical([(0.0, "#050202"), (0.25, "#100605"), (0.50, "#1c0b07"), (0.72, "#26100a"),
                      (1.0, "#0f0504")])
    cv.add_glow(0.18 * W, 0.52 * H, 0.56 * W, 0.55 * H, hex2rgb("#ff7a2f"), 0.22, 2.2)
    cv.add_glow(0.82 * W, 0.64 * H, 0.56 * W, 0.50 * H, hex2rgb("#ff4d4d"), 0.20, 2.2)
    cv.add_glow(0.50 * W, 0.20 * H, 0.50 * W, 0.30 * H, hex2rgb("#5a2b6a"), 0.14, 2.0)
    cv.add_glow(0.50 * W, 0.74 * H, 0.72 * W, 0.20 * H, hex2rgb("#ff9a3c"), 0.11, 2.0)

    # soft building-like silhouettes for depth
    for x, wd, top, a in [(0.07, 0.085, 0.10, 0.55), (0.81, 0.075, 0.16, 0.50), (0.30, 0.06, 0.24, 0.30),
                          (0.61, 0.07, 0.20, 0.35), (0.95, 0.10, 0.08, 0.55)]:
        cv.add_ellipse(x * W, (top + 0.38) * H, wd * W, 0.38 * H, 0.0,
                       hex2rgb("#040202"), a, soft=0.55)

    palette = [("#ffb347", 0.58), ("#ff8a3d", 0.52), ("#ffd27a", 0.48), ("#ff6a3d", 0.46),
               ("#ff4f6d", 0.40), ("#ffe7b8", 0.42), ("#ff9f1c", 0.48), ("#ffcf7a", 0.44)]
    centers = [(0.20, 0.61), (0.80, 0.65), (0.50, 0.74), (0.11, 0.79), (0.90, 0.42), (0.42, 0.45),
               (0.64, 0.50)]
    for _ in range(64):
        cx0, cy0 = centers[rng.randrange(len(centers))]
        x = (cx0 + rng.gauss(0.0, 0.13)) * W
        y = (cy0 + rng.gauss(0.0, 0.10)) * H
        if x < 0.02 * W or x > 0.98 * W:
            continue
        if y < 0.28 * H or y > 0.86 * H:
            continue
        col, ii = palette[rng.randrange(len(palette))]
        c = hex2rgb(col)
        big = rng.random() < 0.30
        if big:
            r = rng.uniform(36, 84)
            cv.add_bokeh(x, y, r, c, ii * rng.uniform(0.28, 0.48), edge=0.26, rim=0.10)
            cv.add_glow(x, y, r * 1.38, r * 1.38, c, ii * 0.14, 2.2)
        else:
            r = rng.uniform(7, 28)
            cv.add_bokeh(x, y, r, c, ii * rng.uniform(0.42, 0.95), edge=0.13, rim=0.36)
            if rng.random() < 0.30:
                cv.add_glow(x, y, r * 2.8, r * 2.8, c, ii * 0.10, 2.0)

    # motion-blurred horizontal light trails
    trail_cols = ["#fff1cf", "#ffbe5c", "#ff7a3a", "#ff4d5f", "#ffe0a8", "#ffd27a", "#ffb06b"]
    for _ in range(14):
        y = rng.uniform(0.49, 0.80) * H
        x1 = rng.uniform(-0.12, 0.55) * W
        x2 = x1 + rng.uniform(0.32, 0.64) * W
        col = hex2rgb(rng.choice(trail_cols))
        sig = rng.uniform(1.0, 2.1)
        slope = rng.uniform(-0.012, 0.012)
        inten = rng.uniform(0.32, 0.60)
        cv.add_streak(x1, y, x2, y + slope * (x2 - x1), sig, col, inten, end_fade=0.36, sigma_y=sig * 1.25)
        cv.add_streak(x1, y, x2, y + slope * (x2 - x1), sig * 4.6, col, inten * 0.18, end_fade=0.42, sigma_y=sig * 4.6)
    # wide foreground blur trails
    for _ in range(3):
        y = rng.uniform(0.86, 0.95) * H
        cv.add_streak(rng.uniform(-0.05, 0.2) * W, y, rng.uniform(0.8, 1.1) * W, y + rng.uniform(-12, 12),
                      rng.uniform(7, 11), hex2rgb("#ff8a3d"), 0.10, end_fade=0.45)

    # bright specular points in the bokeh
    for _ in range(10):
        x = rng.uniform(0.06, 0.94) * W
        y = rng.uniform(0.36, 0.82) * H
        s = rng.uniform(3.5, 8.0)
        c = hex2rgb(rng.choice(["#fff2d6", "#ffd394", "#ffb7a0"]))
        cv.add_streak(x - s, y, x + s, y, 0.75, c, 0.45, end_fade=0.4)
        cv.add_streak(x, y - s, x, y + s, 0.75, c, 0.45, end_fade=0.4)
        cv.add_glow(x, y, s * 0.7, s * 0.7, c, 0.85, 2.0)

    cv.adjust_contrast(1.04, 0.0)
    cv.apply_vignette(0.45, power=2.0, tint=(0.035, 0.012, 0.006))
    cv.apply_grain(0.016, seed + 1)
    cv.save_ppm(path)


def _quad_point(anchor, tip, bend, t):
    ax, ay = anchor
    tx, ty = tip
    dx, dy = tx - ax, ty - ay
    L = math.sqrt(dx * dx + dy * dy) or 1.0
    cx = (ax + tx) * 0.5 - dy / L * bend
    cy = (ay + ty) * 0.5 + dx / L * bend
    mt = 1.0 - t
    return (mt * mt * ax + 2 * mt * t * cx + t * t * tx, mt * mt * ay + 2 * mt * t * cy + t * t * ty)


def art_feather_leaf(cv, anchor, tip, halfw, color, alpha, bend=0.0, mode="over",
                     taper=0.72, n=34, base_round=0.82, shaft=0.0, shaft_color="#fffaf2"):
    """A pointed feather vane stamped from a smooth fan of anti-aliased discs."""
    ax, ay = anchor
    tx, ty = tip
    dx, dy = tx - ax, ty - ay
    L = math.sqrt(dx * dx + dy * dy)
    if L < 1e-6:
        return
    cx = (ax + tx) * 0.5 - dy / L * bend
    cy = (ay + ty) * 0.5 + dx / L * bend
    pts = quad_bezier(anchor, (cx, cy), tip, n=n)
    radii = []
    for k in range(n + 1):
        t = k / float(n)
        r = halfw * (math.sin(math.pi * (t ** base_round)) ** taper)
        radii.append(max(0.35, r))
    col = hex2rgb(color) if isinstance(color, str) else color
    cv.add_brush_path(pts, radii, col, alpha=alpha, mode=mode)
    if shaft > 0.0:
        sc = hex2rgb(shaft_color) if isinstance(shaft_color, str) else shaft_color
        for k in range(4, n - 2):
            x0, y0 = pts[k]
            x1, y1 = pts[k + 1]
            cv.add_line(x0, y0, x1, y1, max(1.2, halfw * 0.075), sc, shaft * alpha, mode="add", aa=1.0)


def cover_backlight(path, seed=9008):
    W = H = 1024
    rng = random.Random(seed)
    cv = Canvas(W, H)
    cv.fill_vertical([(0.0, "#0a3c5c"), (0.14, "#146389"), (0.30, "#3e9dba"), (0.46, "#8ac6d0"),
                      (0.58, "#e2c0c4"), (0.72, "#f39ea7"), (0.86, "#e26a8a"), (1.0, "#993a67")])
    cv.add_glow(0.16 * W, 0.16 * H, 0.52 * W, 0.36 * H, hex2rgb("#1b93b3"), 0.26, 2.0)
    cv.add_glow(0.14 * W, 0.93 * H, 0.52 * W, 0.28 * H, hex2rgb("#792d67"), 0.24, 2.0)
    cv.add_glow(0.86 * W, 0.94 * H, 0.45 * W, 0.25 * H, hex2rgb("#b43e6a"), 0.16, 2.0)

    sx, sy = 0.675 * W, 0.560 * H
    # restrained sun halo (tight falloff so the sky keeps its cyan/rose colour)
    cv.add_glow(sx, sy, 0.30 * W, 0.28 * W, hex2rgb("#ffd7bd"), 0.10, 3.0)
    cv.add_glow(sx, sy, 0.14 * W, 0.13 * W, hex2rgb("#ffe6cc"), 0.13, 3.2)
    cv.add_glow(sx, sy, 0.055 * W, 0.055 * W, hex2rgb("#fff1dd"), 0.16, 2.6)
    cv.add_disc(sx, sy, 40.0, hex2rgb("#fff7e8"), 0.95, mode="over", aa=1.6)
    cv.add_glow(sx, sy, 58.0, 58.0, hex2rgb("#fff0dc"), 0.08, 2.4)
    # anamorphic streak and faint rays
    cv.add_streak(sx - 0.32 * W, sy, sx + 0.32 * W, sy, 1.2, hex2rgb("#fff4e8"), 0.22, end_fade=0.5, sigma_y=1.0)
    cv.add_streak(sx - 0.25 * W, sy, sx + 0.25 * W, sy, 5.5, hex2rgb("#ffc7bd"), 0.045, end_fade=0.55, sigma_y=3.8)
    cv.add_streak(sx - 0.22 * W, sy - 0.22 * W, sx + 0.22 * W, sy + 0.22 * W, 7.0, hex2rgb("#ffe1d8"),
                  0.050, end_fade=0.6)
    cv.add_streak(sx + 0.22 * W, sy - 0.22 * W, sx - 0.22 * W, sy + 0.22 * W, 7.0, hex2rgb("#d8f2ff"),
                  0.036, end_fade=0.6)
    # lens ghosts along the sun -> centre axis
    for gx, gy, rr, col, a, th in [(0.575, 0.520, 18, "#fff0d8", 0.10, 3), (0.455, 0.487, 30, "#9fe6f4", 0.09, 4),
                                   (0.365, 0.462, 58, "#ffd6de", 0.075, 4), (0.250, 0.428, 22, "#b6f0f6", 0.11, 4),
                                   (0.155, 0.397, 80, "#ffb6c8", 0.060, 7)]:
        cv.add_ellipse_ring(gx * W, gy * H, rr, rr, 0.0, th * 2.0, hex2rgb(col), a, soft=th)
        cv.add_disc(gx * W, gy * H, rr * 0.85, hex2rgb(col), a * 0.28, mode="add")
    # two soft low cloud wisps on the right for depth
    for cx0, cy0, rx, ry, a in [(0.88, 0.80, 0.25, 0.022, 0.24), (0.94, 0.86, 0.20, 0.018, 0.20),
                                (0.10, 0.72, 0.22, 0.016, 0.16)]:
        cv.add_ellipse(cx0 * W, cy0 * H, rx * W, ry * H, 0.0, hex2rgb("#d77b98"), a * 0.55, soft=0.9)
        cv.add_ellipse((cx0 - 0.02) * W, (cy0 - 0.014) * H, rx * 0.80 * W, ry * 0.65 * H, 0.0,
                       hex2rgb("#ffe2d9"), a * 0.55, soft=0.9)

    # ---- abstract wing: backlit feather fan ------------------------------
    P0 = (0.060 * W, 0.940 * H)
    P1 = (0.270 * W, 0.270 * H)
    P2 = (0.825 * W, 0.150 * H)

    def bez(t):
        mt = 1.0 - t
        return (mt * mt * P0[0] + 2 * mt * t * P1[0] + t * t * P2[0],
                mt * mt * P0[1] + 2 * mt * t * P1[1] + t * t * P2[1])

    # primaries: (t along leading edge, length, screen angle deg, half-width)
    feathers = [(0.135, 0.145, 97.0, 14.0), (0.215, 0.215, 105.0, 20.0), (0.300, 0.280, 114.0, 25.0),
                (0.390, 0.330, 123.0, 28.0), (0.480, 0.365, 132.0, 29.5), (0.570, 0.380, 141.0, 29.0),
                (0.660, 0.365, 149.0, 27.0), (0.740, 0.330, 157.0, 24.0), (0.810, 0.285, 164.0, 20.0),
                (0.875, 0.235, 170.0, 16.5), (0.930, 0.185, 175.0, 13.5), (0.975, 0.135, 180.0, 11.0)]
    fmeta = []
    for k, (t, Lf, ang, wd) in enumerate(feathers):
        ax, ay = bez(t)
        rad = math.radians(ang)
        tx = ax + Lf * W * math.cos(rad)
        ty = ay + Lf * W * math.sin(rad)
        bend = (1 if k % 2 == 0 else -1) * (0.020 + 0.007 * (k % 3)) * W
        fmeta.append((ax, ay, tx, ty, wd, bend))
    # slim occlusion shadow just under the feather fan
    for (ax, ay, tx, ty, wd, bend) in fmeta:
        art_feather_leaf(cv, (ax + 4.0, ay + 9.0), (tx + 4.0, ty + 9.0), wd * 1.08,
                         "#5a2a62", 0.20, bend=bend, mode="over")
    # luminous primaries, tip-most first so root feathers overlap their bases
    for k in range(len(fmeta) - 1, -1, -1):
        ax, ay, tx, ty, wd, bend = fmeta[k]
        art_feather_leaf(cv, (ax, ay), (tx, ty), wd, "#ffaebb", 0.50, bend=bend, mode="over", taper=0.74)
        art_feather_leaf(cv, (ax + 3.0, ay - 2.0), (ax + 3.0 + (tx - ax) * 0.95, ay - 2.0 + (ty - ay) * 0.95),
                         wd * 0.62, "#fff3e6", 0.56, bend=bend, mode="over", taper=0.80, shaft=0.0)
        for q in range(3, 38):
            px, py = _quad_point((ax, ay), (tx, ty), bend, q / 40.0)
            qx, qy = _quad_point((ax, ay), (tx, ty), bend, (q + 1) / 40.0)
            cv.add_line(px, py, qx, qy, 2.4, hex2rgb("#fff8ee"), 0.34, mode="over", aa=1.0)
        cv.add_glow(tx, ty, 5.0, 5.0, hex2rgb("#fff6ea"), 0.50, 2.0)

    # secondaries: shorter, warmer feathers filling the inner wing plane
    secondaries = [(0.225, 0.125, 104.0, 14.0), (0.335, 0.150, 121.0, 17.0), (0.445, 0.165, 136.0, 18.5),
                   (0.555, 0.165, 150.0, 18.5), (0.660, 0.150, 160.0, 17.0), (0.760, 0.130, 168.0, 14.5),
                   (0.850, 0.105, 175.0, 12.0)]
    for k in range(len(secondaries) - 1, -1, -1):
        t, Lf, ang, wd = secondaries[k]
        ax, ay = bez(t)
        rad = math.radians(ang)
        tx = ax + Lf * W * math.cos(rad)
        ty = ay + Lf * W * math.sin(rad)
        bend = (1 if k % 2 == 1 else -1) * 0.012 * W
        art_feather_leaf(cv, (ax + 2.0, ay + 6.0), (tx + 2.0, ty + 6.0), wd * 1.06, "#5c2b63", 0.18,
                         bend=bend, mode="over")
        art_feather_leaf(cv, (ax, ay), (tx, ty), wd, "#ffb3b8", 0.50, bend=bend, mode="over", taper=0.72)
        art_feather_leaf(cv, (ax + 1.5, ay - 1.5), (ax + 1.5 + (tx - ax) * 0.95, ay - 1.5 + (ty - ay) * 0.95),
                         wd * 0.62, "#ffeadc", 0.54, bend=bend, mode="over", taper=0.80)

    # smooth leading-edge spine made of overlapping round-capped strokes
    edge_pts = [bez(i / 120.0) for i in range(121)]
    def arm_width(t):
        return 5.0 + 19.0 * (math.sin(math.pi * (t ** 0.8)) ** 0.8)
    for i in range(60, 0, -1):
        x0, y0 = edge_pts[i - 1]
        x1, y1 = edge_pts[i]
        cv.add_line(x0 + 4.0, y0 + 8.0, x1 + 4.0, y1 + 8.0, arm_width((i - 0.5) / 120.0) + 3.0,
                    hex2rgb("#56285f"), 0.20, mode="over", aa=1.1)
    for i in range(120):
        x0, y0 = edge_pts[i]
        x1, y1 = edge_pts[i + 1]
        w = arm_width((i + 0.5) / 120.0)
        f = (i + 0.5) / 120.0
        wgt = 0.45 + 0.55 * math.sin(math.pi * min(1.0, f * 1.04))
        cv.add_streak(x0, y0, x1, y1, 1.4, hex2rgb("#fff7ee"), 0.20 * wgt, end_fade=0.0)
        cv.add_streak(x0, y0, x1, y1, 6.0, hex2rgb("#ffd6d2"), 0.035 * wgt, end_fade=0.0)
    for i in range(60, 0, -1):
        x0, y0 = edge_pts[i - 1]
        x1, y1 = edge_pts[i]
        tmid = (i - 0.5) / 120.0
        w = arm_width(tmid)
        cv.add_line(x0, y0, x1, y1, w, hex2rgb("#ffc8bf"), 0.80, mode="over", aa=1.15)
    for i in range(60, 0, -1):
        x0, y0 = edge_pts[i - 1]
        x1, y1 = edge_pts[i]
        tmid = (i - 0.5) / 120.0
        w = arm_width(tmid) * 0.42
        cv.add_line(x0 - 1.0, y0 - 2.0, x1 - 1.0, y1 - 2.0, w, hex2rgb("#fff4e8"), 0.72, mode="over", aa=1.15)

    # soft coverts wrapping the leading edge and root
    for k in range(8):
        t = 0.075 + k * 0.055
        ax, ay = bez(t)
        rad = math.radians(80.0 + 5.0 * k)
        Lf = 0.110 + 0.022 * math.sin(k / 7.0 * math.pi)
        tx = ax + Lf * W * math.cos(rad)
        ty = ay + Lf * W * math.sin(rad)
        art_feather_leaf(cv, (ax + 3.0, ay + 7.0), (tx + 3.0, ty + 7.0), 16.0, "#59295f", 0.19,
                         bend=0.006 * W, mode="over")
        art_feather_leaf(cv, (ax, ay), (tx, ty), 14.5, "#ffbdbd", 0.50, bend=0.006 * W, mode="over",
                         taper=0.68)
        art_feather_leaf(cv, (ax + 1.5, ay - 2.0), (tx + 1.5, ty - 2.0), 8.5, "#fff4e8", 0.56,
                         bend=0.006 * W, mode="over", taper=0.74)

    # a few larger feathers drifting away from the wing
    for _ in range(7):
        x = rng.uniform(0.56, 0.95) * W
        y = rng.uniform(0.18, 0.90) * H
        L = rng.uniform(42.0, 86.0)
        ang = rng.uniform(0.45, 2.4)
        hw = rng.uniform(6.5, 11.5)
        bend = rng.uniform(-8.0, 8.0)
        col = rng.choice(["#ffd7d4", "#ffe7dc", "#ffc4ca", "#fff0e4"])
        art_feather_leaf(cv, (x, y), (x + L * math.cos(ang), y + L * math.sin(ang)), hw, col,
                         rng.uniform(0.34, 0.52), bend=bend, mode="over", taper=0.70)
    # warm backlight bloom behind the feather roots
    cv.add_glow(0.34 * W, 0.58 * H, 0.30 * W, 0.34 * H, hex2rgb("#ffe0d2"), 0.10, 2.4)
    cv.add_glow(0.16 * W, 0.80 * H, 0.24 * W, 0.24 * H, hex2rgb("#ffd0cc"), 0.08, 2.4)

    # drifting down feathers and light particles
    for _ in range(16):
        x = rng.uniform(0.14, 0.93) * W
        y = rng.uniform(0.46, 0.94) * H
        rx, ry = rng.uniform(6, 16), rng.uniform(2.0, 4.5)
        col = hex2rgb(rng.choice(["#fff0e6", "#ffd2d4", "#ffe3d2", "#ffc0c6"]))
        cv.add_ellipse(x, y, rx, ry, rng.uniform(0, math.pi), col, rng.uniform(0.12, 0.30), soft=0.85,
                       mode="add")
    for _ in range(34):
        x = rng.uniform(0.10, 0.95) * W
        y = rng.uniform(0.36, 0.94) * H
        r = rng.uniform(0.9, 2.3)
        col = hex2rgb(rng.choice(["#fff3ea", "#ffd6d6", "#e8f6ff", "#ffe0cf"]))
        cv.add_glow(x, y, r * 2.6, r * 2.6, col, rng.uniform(0.16, 0.46), 2.0)
    for _ in range(7):
        x = rng.uniform(0.50, 0.96) * W
        y = rng.uniform(0.16, 0.78) * H
        s = rng.uniform(4.0, 8.0)
        cv.add_streak(x - s, y, x + s, y, 0.7, hex2rgb("#fff6ec"), 0.30, end_fade=0.4)
        cv.add_streak(x, y - s, x, y + s, 0.7, hex2rgb("#fff6ec"), 0.30, end_fade=0.4)
        cv.add_glow(x, y, s * 0.65, s * 0.65, hex2rgb("#fff6ec"), 0.7, 2.0)

    cv.adjust_contrast(1.04, -0.005)
    cv.apply_vignette(0.36, power=2.2, tint=(0.085, 0.030, 0.15))
    cv.apply_grain(0.014, seed + 1)
    cv.save_ppm(path)


# ==========================================================================
# SECTION 5 - APP ICON
# ==========================================================================

def art_ellipse_solid(cv, cx, cy, rx, ry, rot, color, alpha=1.0, aa=1.0, mode="over"):
    """Anti-aliased filled rotated ellipse using an approximate signed distance."""
    W, H = cv.w, cv.h
    cs = math.cos(rot)
    sn = math.sin(rot)
    ex = math.sqrt((rx * cs) ** 2 + (ry * sn) ** 2) + aa + 1.0
    ey = math.sqrt((rx * sn) ** 2 + (ry * cs) ** 2) + aa + 1.0
    x0 = max(0, int(cx - ex))
    x1 = min(W - 1, int(cx + ex) + 1)
    y0 = max(0, int(cy - ey))
    y1 = min(H - 1, int(cy + ey) + 1)
    cr, cg, cb = color
    R, G, B = cv.R, cv.G, cv.B
    irx2 = 1.0 / (rx * rx)
    iry2 = 1.0 / (ry * ry)
    for y in range(y0, y1 + 1):
        dy = y - cy
        base = y * W
        for x in range(x0, x1 + 1):
            dx = x - cx
            xr = dx * cs + dy * sn
            yr = -dx * sn + dy * cs
            q = math.sqrt(xr * xr * irx2 + yr * yr * iry2)
            if q < 1e-9:
                cov = 1.0
            else:
                gx = xr * irx2 / q
                gy = yr * iry2 / q
                g = math.sqrt(gx * gx + gy * gy)
                dist = (q - 1.0) / max(g, 1e-9)
                cov = 0.5 - dist / aa
                if cov <= 0.0:
                    continue
                if cov > 1.0:
                    cov = 1.0
            a = alpha * cov
            i = base + x
            if mode == "over":
                ia = 1.0 - a
                R[i] = R[i] * ia + cr * a
                G[i] = G[i] * ia + cg * a
                B[i] = B[i] * ia + cb * a
            else:
                R[i] += cr * a
                G[i] += cg * a
                B[i] += cb * a


# --------------------------------------------------------------------------
# RoyM wordmark - v1.7 brand identity (hand-built, no fonts)
# --------------------------------------------------------------------------
# "RoyM" is built only from Canvas strokes and discs: R = stem + rounded bowl
# + diagonal leg, o = a vinyl record (ring + centre label), y = a V with a
# straight descender, M = two stems joined by a centre V.  The silhouette is
# filled with the app's aurora gradient (cyan #38BDF8 -> violet #A78BFA ->
# pink #F472B6) and lit by a blurred copy of its own mask.  The app icon adds
# an equalizer waveform beneath the wordmark; the in-app BrandMark reuses the
# same letterforms without it.

BRAND_FILL = [(0.0, "#38BDF8"), (0.55, "#A78BFA"), (1.0, "#F472B6")]
ROYM_CENTER = (512.0, 553.5)          # centre of the wordmark's design bounds
ROYM_BOUNDS = (63.0, 396.0, 961.0, 711.0)  # left, top, right, bottom (design px)


def _roym_map(x, y, cx, cy, scale):
    return (cx + (x - ROYM_CENTER[0]) * scale, cy + (y - ROYM_CENTER[1]) * scale)


def _roym_arc(cx, cy, r, a0, a1, n=40):
    """Sample a circular arc (degrees, 0 = +x, 90 = down) as design points."""
    return [(cx + r * math.cos(math.radians(a0 + (a1 - a0) * k / n)),
             cy + r * math.sin(math.radians(a0 + (a1 - a0) * k / n))) for k in range(n + 1)]


def _roym_stroke(cv, pts, width, color, alpha=1.0, mode="over"):
    """Round-capped, round-joined polyline made from lines and joint discs."""
    for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
        cv.add_line(x0, y0, x1, y1, width, color, alpha, mode=mode, aa=1.15)
    for (x, y) in pts:
        cv.add_disc(x, y, width * 0.5, color, alpha, mode=mode, aa=1.15)


def _draw_roym_mask(cv, cx, cy, scale, color=(1.0, 1.0, 1.0)):
    """Draw the wordmark silhouette on a mask canvas (white ink on black)."""
    def p(x, y):
        return _roym_map(x, y, cx, cy, scale)

    def stroke(pts, width):
        _roym_stroke(cv, [p(x, y) for x, y in pts], width * scale, color)

    def disc(x, y, r, fill):
        sx, sy = p(x, y)
        cv.add_disc(sx, sy, r * scale, fill, 1.0, mode="over", aa=1.15)

    rx = 63.0  # left edge of the R; the other glyphs are laid out from here

    # R: stem, top bar, rounded bowl, bottom bar, diagonal leg.
    stroke([(rx + 28.0, 600.0), (rx + 28.0, 424.0)], 56.0)
    stroke([(rx + 28.0, 424.0), (rx + 108.0, 424.0)], 56.0)
    stroke(_roym_arc(rx + 108.0, 482.0, 58.0, -90.0, 90.0, 44), 56.0)
    stroke([(rx + 108.0, 540.0), (rx + 28.0, 540.0)], 56.0)
    stroke([(rx + 148.0, 542.0), (rx + 222.0, 600.0)], 56.0)

    # o: a vinyl record - thick ring, dark hole, small centre label.
    ox = rx + 372.0
    disc(ox, 536.0, 92.0, color)
    disc(ox, 536.0, 38.0, (0.0, 0.0, 0.0))
    disc(ox, 536.0, 14.0, color)

    # y: V shape with a straight descender.
    stroke([(rx + 519.0, 470.0), (rx + 577.0, 574.0)], 54.0)
    stroke([(rx + 635.0, 470.0), (rx + 577.0, 574.0)], 54.0)
    stroke([(rx + 577.0, 574.0), (rx + 577.0, 684.0)], 54.0)

    # M: two stems joined by a centre V.
    stroke([(rx + 718.0, 600.0), (rx + 718.0, 424.0)], 56.0)
    stroke([(rx + 718.0, 424.0), (rx + 794.0, 538.0)], 56.0)
    stroke([(rx + 794.0, 538.0), (rx + 870.0, 424.0)], 56.0)
    stroke([(rx + 870.0, 424.0), (rx + 870.0, 600.0)], 56.0)


def _draw_waveform_mask(cv, cx, cy, width, scale, color=(1.0, 1.0, 1.0)):
    """Equalizer bars under the icon wordmark (music cue, not a letter)."""
    pattern = [0.16, 0.28, 0.52, 0.86, 0.54, 0.36, 0.70, 1.00, 0.76,
               0.42, 0.62, 0.88, 0.50, 0.30, 0.18]
    n = len(pattern)
    pitch = width / float(n - 1)
    bar_w = pitch * 0.34
    for i, h in enumerate(pattern):
        x = cx - width * 0.5 + i * pitch
        half = 62.0 * h * scale
        cv.add_line(x, cy - half, x, cy + half, bar_w * scale, color, 1.0, mode="over", aa=1.15)


def _box_blur_plane(src, w, h, radius, passes=3):
    """Separable box blur (3 passes ~= Gaussian) used for the neon rim light."""
    r = int(radius)
    if r <= 0:
        return list(src)
    inv = 1.0 / (2 * r + 1)
    cur = list(src)
    for _ in range(passes):
        tmp = [0.0] * (w * h)
        for y in range(h):
            row = y * w
            acc = 0.0
            for dx in range(-r, r + 1):
                acc += cur[row + (0 if dx < 0 else dx)]
            for x in range(w):
                tmp[row + x] = acc * inv
                add_i = x + r + 1
                sub_i = x - r
                acc += cur[row + (add_i if add_i < w else w - 1)]
                acc -= cur[row + (sub_i if sub_i >= 0 else 0)]
        out = [0.0] * (w * h)
        for x in range(w):
            acc = 0.0
            for dy in range(-r, r + 1):
                acc += tmp[(0 if dy < 0 else dy) * w + x]
            for y in range(h):
                out[y * w + x] = acc * inv
                add_y = y + r + 1
                sub_y = y - r
                acc += tmp[(add_y if add_y < h else h - 1) * w + x]
                acc -= tmp[(sub_y if sub_y >= 0 else 0) * w + x]
        cur = out
    return cur


def _paint_roym(cv, mask, glow, bounds, glow_strength=0.55):
    """Fill the mask with the aurora gradient and add the blurred neon glow."""
    W, H = cv.w, cv.h
    x0, y0, x1, y1 = bounds
    lut = build_lut(BRAND_FILL, 2048)
    n = len(lut) - 1
    invx = 1.0 / max(1e-6, x1 - x0)
    invy = 1.0 / max(1e-6, y1 - y0)
    M = mask.R
    GL = glow
    R, G, B = cv.R, cv.G, cv.B
    for y in range(H):
        ty = clamp01((y - y0) * invy)
        base = y * W
        shade = 1.08 - 0.24 * ty  # top of the glyphs catches a little more light
        for x in range(W):
            i = base + x
            m = M[i]
            g = GL[i]
            if m <= 0.0 and g <= 0.002:
                continue
            tx = clamp01((x - x0) * invx)
            t = clamp01(0.62 * tx + 0.38 * ty)
            c = lut[int(t * n + 0.5)]
            if g > 0.0:
                a = g * glow_strength
                R[i] += c[0] * a
                G[i] += c[1] * a
                B[i] += c[2] * a
            if m > 0.0:
                cr = c[0] * shade
                cg = c[1] * shade
                cb = c[2] * shade
                ia = 1.0 - m
                R[i] = R[i] * ia + cr * m
                G[i] = G[i] * ia + cg * m
                B[i] = B[i] * ia + cb * m
def _make_roym_artwork(ppm_path, seed, variant):
    W = H = 1024
    rng = random.Random(seed)
    cv = Canvas(W, H, color=hex2rgb("#04050a"))
    cv.fill_radial([(0.0, "#141a2c"), (0.30, "#0d1220"), (0.62, "#070a14"), (1.0, "#03040a")],
                   512.0, 470.0, 900.0, 900.0)
    # Aurora wash: cyan top-left, pink bottom-right, violet in the middle.
    cv.add_glow(0.18 * W, 0.20 * H, 0.66 * W, 0.56 * H, hex2rgb("#38BDF8"), 0.100, 2.2)
    cv.add_glow(0.84 * W, 0.82 * H, 0.66 * W, 0.56 * H, hex2rgb("#F472B6"), 0.100, 2.2)
    cv.add_glow(0.56 * W, 0.46 * H, 0.56 * W, 0.48 * H, hex2rgb("#A78BFA"), 0.065, 2.4)
    art_stars(cv, rng, 70, 0.03, 0.97, colors=("#bfe9ff", "#e6f4ff", "#d8c8ff", "#ffd7ef"),
              inten=(0.03, 0.16), radii=(0.6, 1.5))
    cv.apply_grain(0.005, seed + 1)
    cv.apply_vignette(0.22, 2.0)

    if variant == "icon":
        scale, cy = 0.92, 452.0
    else:
        scale, cy = 0.94, 512.0
    mask = Canvas(W, H)
    _draw_roym_mask(mask, 512.0, cy, scale)
    if variant == "icon":
        _draw_waveform_mask(mask, 512.0, 678.0, 600.0, scale)
    glow = _box_blur_plane(mask.R, W, H, max(8, int(round(17.0 * scale))), passes=3)
    bounds = (512.0 + (ROYM_BOUNDS[0] - ROYM_CENTER[0]) * scale,
              cy + (ROYM_BOUNDS[1] - ROYM_CENTER[1]) * scale,
              512.0 + (ROYM_BOUNDS[2] - ROYM_CENTER[0]) * scale,
              cy + (ROYM_BOUNDS[3] - ROYM_CENTER[1]) * scale)
    _paint_roym(cv, mask, glow, bounds, glow_strength=0.55)
    cv.save_ppm(ppm_path)


def make_icon(ppm_path, seed=9100):
    """App icon: aurora field + gradient RoyM wordmark + equalizer waveform."""
    _make_roym_artwork(ppm_path, seed, "icon")


def make_brandmark(ppm_path, seed=9100):
    """In-app brand mark: the same RoyM wordmark on a dark rounded tile."""
    _make_roym_artwork(ppm_path, seed, "brandmark")


# ==========================================================================
# SECTION 6 - ASSET CATALOG, PIPELINE, CLI
# ==========================================================================

COVER_SPECS = [
    ("neon_rain", "CoverNeonRain", cover_neon_rain, 9001),
    ("ocean_4am", "CoverOcean4AM", cover_ocean_4am, 9002),
    ("cloud_walk", "CoverCloudWalk", cover_cloud_walk, 9003),
    ("glass_planet", "CoverGlassPlanet", cover_glass_planet, 9004),
    ("summer_radio", "CoverSummerRadio", cover_summer_radio, 9005),
    ("moonlight", "CoverMoonlight", cover_moonlight, 9006),
    ("city_slowmo", "CoverCitySlowmo", cover_city_slowmo, 9007),
    ("backlight", "CoverBacklight", cover_backlight, 9008),
]

COVER_CONTENTS = {
    "images": [{"filename": "cover.jpg", "idiom": "universal", "scale": "1x"}],
    "info": {"author": "xcode", "version": 1},
}
ICON_CONTENTS = {
    "images": [{"filename": "AppIcon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
    "info": {"author": "xcode", "version": 1},
}
BRANDMARK_CONTENTS = {
    "images": [{"filename": "BrandMark-1024.png", "idiom": "universal", "scale": "1x"}],
    "info": {"author": "xcode", "version": 1},
}
ROOT_CONTENTS = {"info": {"author": "xcode", "version": 1}}

ATTRIBUTION = """# RoyM音乐 (RoyMMusic) — Demo Asset Attribution

All demo tracks, demo lyrics, cover artworks and the app icon in this project were
created specifically for RoyMMusic (RoyM音乐) and are original works generated by the
project's own tooling:

- **Audio** (`Demo/audio/demo_*.mp3`): original instrumental compositions written
  for this app, synthesized from scratch with a custom Python 3 (standard library
  only) additive / wavetable / FM / noise-percussion synthesizer in
  `Scripts/generate_demo_assets.py`, then mastered and encoded with the locally
  installed `ffmpeg` (libmp3lame, 44.1 kHz stereo, 192 kbps, EBU R128 −16 LUFS).
- **Lyrics** (`Demo/lyrics/lyric_*.lrc`): original Chinese lyrics written for this
  app. Artist names, album names and song titles are fictional demo metadata.
- **Artwork** (`Assets.xcassets/Cover*.imageset`): original abstract covers rendered
  procedurally (pure Python PPM renderer, then ImageMagick JPEG conversion). The
  app icon (`Assets.xcassets/AppIcon.appiconset`) is likewise an original
  procedural design.

No third-party samples, recordings, lyrics, fonts, photographs, stock images, logos
or trademarked artwork were downloaded or incorporated. Nothing here carries a
third-party license restriction; the assets are distributed under the same terms
as the rest of the RoyMMusic project. Do not add third-party fonts or media to
`Demo/` without updating this file.
"""


def write_json(path, obj):
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(obj, f, ensure_ascii=False, indent=2)
        f.write("\n")


def ensure_dirs():
    for d in (AUDIO_DIR, LYRIC_DIR, ASSETS_DIR, os.path.join(ASSETS_DIR, "AppIcon.appiconset"),
              os.path.join(ASSETS_DIR, "BrandMark.imageset"),
              os.path.join(WORK_DIR, "art")):
        os.makedirs(d, exist_ok=True)


def setup_catalog_files():
    os.makedirs(ASSETS_DIR, exist_ok=True)
    root_contents = os.path.join(ASSETS_DIR, "Contents.json")
    if not os.path.exists(root_contents):
        write_json(root_contents, ROOT_CONTENTS)
    for stem, asset, fn, seed in COVER_SPECS:
        d = os.path.join(ASSETS_DIR, asset + ".imageset")
        os.makedirs(d, exist_ok=True)
        write_json(os.path.join(d, "Contents.json"), COVER_CONTENTS)
    icon_dir = os.path.join(ASSETS_DIR, "AppIcon.appiconset")
    os.makedirs(icon_dir, exist_ok=True)
    write_json(os.path.join(icon_dir, "Contents.json"), ICON_CONTENTS)
    brand_dir = os.path.join(ASSETS_DIR, "BrandMark.imageset")
    os.makedirs(brand_dir, exist_ok=True)
    write_json(os.path.join(brand_dir, "Contents.json"), BRANDMARK_CONTENTS)


def cover_worker(args):
    stem, asset, func, seed, work_dir, force = args
    final_dir = os.path.join(ASSETS_DIR, asset + ".imageset")
    os.makedirs(final_dir, exist_ok=True)
    jpg = os.path.join(final_dir, "cover.jpg")
    if os.path.exists(jpg) and not force:
        return {"stem": stem, "asset": asset, "status": "skipped", "path": jpg}
    t0 = time.time()
    try:
        ppm = os.path.join(work_dir, "cover_%s.ppm" % stem)
        func(ppm, seed)
        cmd = ["convert", ppm, "-colorspace", "sRGB", "-quality", "88", "-sampling-factor", "4:2:0",
               "-strip", jpg]
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if p.returncode != 0:
            raise RuntimeError("convert failed: " + p.stderr[-800:])
        try:
            os.remove(ppm)
        except OSError:
            pass
        info = image_identify(jpg)
        return {"stem": stem, "asset": asset, "status": "ok", "path": jpg, "format": info.get("format"),
                "width": info.get("width"), "height": info.get("height"), "colorspace": info.get("colorspace"),
                "chroma": info.get("chroma"), "size_kb": round(os.path.getsize(jpg) / 1000.0, 1),
                "seconds": round(time.time() - t0, 1)}
    except Exception as e:  # noqa: BLE001
        return {"stem": stem, "asset": asset, "status": "error", "error": "%s: %s" % (type(e).__name__, e)}


def icon_worker(args):
    """Render the AppIcon and the BrandMark imageset (same wordmark artwork)."""
    work_dir, force = args
    targets = (
        ("icon", "AppIcon.appiconset", "AppIcon-1024.png", make_icon),
        ("brandmark", "BrandMark.imageset", "BrandMark-1024.png", make_brandmark),
    )
    report = {}
    failed = False
    for key, dirname, filename, func in targets:
        asset_dir = os.path.join(ASSETS_DIR, dirname)
        os.makedirs(asset_dir, exist_ok=True)
        png = os.path.join(asset_dir, filename)
        if os.path.exists(png) and not force:
            report[key] = {"status": "skipped", "path": png}
            continue
        t0 = time.time()
        try:
            ppm = os.path.join(work_dir, filename[:-4] + ".ppm")
            func(ppm, 9100)
            cmd = ["convert", ppm, "-strip", "PNG24:" + png]
            p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if p.returncode != 0:
                raise RuntimeError("convert failed: " + p.stderr[-800:])
            try:
                os.remove(ppm)
            except OSError:
                pass
            info = image_identify(png)
            report[key] = {"status": "ok", "path": png, "format": info.get("format"),
                           "width": info.get("width"), "height": info.get("height"),
                           "colorspace": info.get("colorspace"), "alpha": info.get("alpha"),
                           "depth": info.get("depth"),
                           "size_kb": round(os.path.getsize(png) / 1000.0, 1),
                           "seconds": round(time.time() - t0, 1)}
        except Exception as e:  # noqa: BLE001
            report[key] = {"status": "error", "error": "%s: %s" % (type(e).__name__, e)}
            failed = True
    report["status"] = "error" if failed else "ok"
    return report


def image_identify(path):
    fmt = "%m|%w|%h|%z|%[colorspace]|%[channels]|%A"
    p = subprocess.run(["identify", "-format", fmt, path], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if p.returncode != 0:
        return {}
    parts = p.stdout.strip().split("|")
    if len(parts) < 7:
        return {}
    return {"format": parts[0], "width": parts[1], "height": parts[2], "depth": parts[3],
            "colorspace": parts[4], "chroma": parts[5], "alpha": parts[6]}


def run_audio(tracks, force, jobs, keep_wav):
    os.makedirs(AUDIO_DIR, exist_ok=True)
    os.makedirs(os.path.join(WORK_DIR, "wav"), exist_ok=True)
    args = [(t, AUDIO_DIR, force, keep_wav) for t in tracks]
    if jobs <= 1 or len(args) == 1:
        return [audio_worker(a) for a in args]
    import multiprocessing as mp
    with mp.Pool(processes=min(jobs, len(args))) as pool:
        return pool.map(audio_worker, args, chunksize=1)


def run_covers(force, jobs):
    os.makedirs(os.path.join(WORK_DIR, "art"), exist_ok=True)
    args = [(stem, asset, fn, seed, os.path.join(WORK_DIR, "art"), force) for stem, asset, fn, seed in COVER_SPECS]
    if jobs <= 1 or len(args) == 1:
        return [cover_worker(a) for a in args]
    import multiprocessing as mp
    with mp.Pool(processes=min(jobs, len(args))) as pool:
        return pool.map(cover_worker, args, chunksize=1)


def build_arg_parser():
    ap = argparse.ArgumentParser(description="Generate all original RoyMMusic demo assets "
                                             "(audio, lyrics, covers, app icon + brand mark, attribution).")
    ap.add_argument("--only", default="audio,lyrics,covers,icon,attribution",
                    help="comma list of: audio,lyrics,covers,icon,attribution "
                         "(icon also writes BrandMark.imageset)")
    ap.add_argument("--force", action="store_true", help="regenerate outputs even if they already exist")
    ap.add_argument("--jobs", type=int, default=min(2, os.cpu_count() or 1),
                    help="parallel worker processes for audio / covers (default: up to 2)")
    ap.add_argument("--track", default=None, help="with --only audio: render only this file stem")
    ap.add_argument("--keep-wav", action="store_true", help="keep temp WAV renders in the work directory")
    ap.add_argument("--list", action="store_true", help="list tracks / covers and exit")
    return ap


def main(argv=None):
    args = build_arg_parser().parse_args(argv)
    if args.list:
        for t in TRACKS:
            print("%-12s %s — %s — %s  (%.1fs, %.0f BPM, %s)" % (
                t["stem"], t["title"], t["artist"], t["album"], t["duration"], t["bpm"], t["subtitle"]))
        for stem, asset, fn, seed in COVER_SPECS:
            print("%-12s -> %s.imageset" % (stem, asset))
        return 0
    steps = [s.strip() for s in args.only.split(",") if s.strip()]
    ensure_dirs()
    setup_catalog_files()
    report = {}
    t_all = time.time()
    if "audio" in steps:
        tracks = TRACKS
        if args.track:
            tracks = [t for t in TRACKS if t["stem"] == args.track]
            if not tracks:
                print("unknown track: %s" % args.track, file=sys.stderr)
                return 2
        print("[audio] rendering %d track(s) with %d job(s)..." % (len(tracks), max(1, args.jobs)), flush=True)
        res = run_audio(tracks, args.force, args.jobs, args.keep_wav)
        report["audio"] = res
        for r in res:
            if r["status"] == "ok":
                print("[audio] %-12s %.2fs  %.0f kbps  %s MB  %.2f LUFS  TP %.2f dBTP  (%.1fs)" % (
                    r["stem"], r["duration"], r["bitrate_kbps"], r["size_mb"], r["lufs"], r["true_peak"],
                    r["total_s"]), flush=True)
            else:
                print("[audio] %-12s %s %s" % (r["stem"], r["status"], r.get("error", "")), flush=True)
    if "lyrics" in steps:
        print("[lyrics] writing LRC files...", flush=True)
        res = generate_lyrics(args.force)
        report["lyrics"] = [{"stem": s, "status": st, "path": p} for s, st, p in res]
        for s, st, p in res:
            print("[lyrics] %-12s %s %s" % (s, st, p), flush=True)
    if "covers" in steps:
        print("[covers] rendering %d cover(s) with %d job(s)..." % (len(COVER_SPECS), max(1, args.jobs)), flush=True)
        res = run_covers(args.force, args.jobs)
        report["covers"] = res
        for r in res:
            if r["status"] == "ok":
                print("[covers] %-12s %-18s %sx%s %s %s  %.1f KB  (%.1fs)" % (
                    r["stem"], r["asset"], r["width"], r["height"], r["format"], r["colorspace"],
                    r["size_kb"], r["seconds"]), flush=True)
            else:
                print("[covers] %-12s %s %s" % (r["stem"], r["status"], r.get("error", "")), flush=True)
    if "icon" in steps:
        print("[icon] rendering app icon and brand mark...", flush=True)
        r = icon_worker((os.path.join(WORK_DIR, "art"), args.force))
        report["icon"] = r
        for key in ("icon", "brandmark"):
            rr = r.get(key, {})
            if rr.get("status") == "ok":
                print("[icon] %-9s %sx%s %s %s alpha=%s depth=%s  %.1f KB  (%.1fs)" % (
                    key, rr["width"], rr["height"], rr["format"], rr["colorspace"], rr["alpha"],
                    rr["depth"], rr["size_kb"], rr["seconds"]), flush=True)
            else:
                print("[icon] %-9s %s %s" % (key, rr.get("status"), rr.get("error", "")), flush=True)
    if "attribution" in steps:
        path = os.path.join(DEMO_DIR, "ATTRIBUTION.md")
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(ATTRIBUTION)
        report["attribution"] = {"status": "ok", "path": path}
        print("[attribution] %s" % path, flush=True)
    report["wall_seconds"] = round(time.time() - t_all, 1)
    report_path = os.path.join(WORK_DIR, "report.json")
    with open(report_path, "w", encoding="utf-8") as f:
        json.dump(report, f, ensure_ascii=False, indent=2)
    print("[done] %.1fs total; report: %s" % (report["wall_seconds"], report_path), flush=True)
    failed = False
    for key in ("audio", "covers"):
        for r in report.get(key, []):
            if r.get("status") == "error":
                failed = True
    if report.get("icon", {}).get("status") == "error":
        failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
