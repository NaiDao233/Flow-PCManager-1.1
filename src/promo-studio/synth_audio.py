import math
import struct
import wave
import random
import os

SR = 48000
BPM = 134.0
BEAT = 60.0 / BPM          # 0.44776119s
BAR = BEAT * 4.0           # 1.79104478s
TOTAL_BARS = 40
DURATION = TOTAL_BARS * BAR  # 71.641791s exact!
N = int(round(SR * DURATION))

TWO_PI = 2.0 * math.pi

def m2f(m):
    return 440.0 * (2.0 ** ((m - 69.0) / 12.0))

TAB_SIZE = 2048
SAW_TAB = [0.0] * TAB_SIZE
for i in range(TAB_SIZE):
    p = i / TAB_SIZE
    v = 0.0
    for h in range(1, 11):
        v += math.sin(TWO_PI * h * p) / h
    SAW_TAB[i] = v * 0.62

SIN_TAB = [math.sin(TWO_PI * i / TAB_SIZE) for i in range(TAB_SIZE)]

def add_kick(L, R, t0, amp=0.92, punch=1.08):
    i0 = int(t0 * SR)
    length = int(0.32 * SR)
    ph = 0.0
    for k in range(length):
        idx = i0 + k
        if idx >= N:
            break
        dt = k / SR
        freq = 44.0 + 135.0 * math.exp(-dt * 42.0) * punch
        ph += TWO_PI * freq / SR
        body = math.sin(ph) * math.exp(-dt * 9.5)
        click = math.sin(TWO_PI * 1950.0 * dt) * math.exp(-dt * 195.0) * 0.42 * punch
        s = math.tanh((body * 1.38 + click) * 1.15) * amp
        L[idx] += s
        R[idx] += s

def add_snare_clap(L, R, t0, amp=0.58, tight=False):
    i0 = int(t0 * SR)
    dur = 0.14 if tight else 0.24
    length = int(dur * SR)
    rng = random.Random(int(t0 * 10000) + 17)
    lp_l = lp_r = 0.0
    for k in range(length):
        idx = i0 + k
        if idx >= N:
            break
        dt = k / SR
        env = math.exp(-dt * (34.0 if tight else 19.0))
        tap = (0.65 + 0.35 * abs(math.sin(dt * 380.0))) if dt < 0.024 else 1.0
        n_l = rng.uniform(-1.0, 1.0)
        n_r = rng.uniform(-1.0, 1.0)
        lp_l = lp_l * 0.42 + n_l * 0.58
        lp_r = lp_r * 0.42 + n_r * 0.58
        tone = math.sin(TWO_PI * (215.0 * math.exp(-dt * 18.0)) * dt) * math.exp(-dt * 36.0) * 0.52
        L[idx] += ((n_l - lp_l * 0.35) * 0.72 * tap * env + tone) * amp
        R[idx] += ((n_r - lp_r * 0.35) * 0.72 * tap * env + tone) * amp

def add_hat(L, R, t0, amp=0.18, open_hat=False):
    i0 = int(t0 * SR)
    length = int((0.18 if open_hat else 0.045) * SR)
    rng = random.Random(int(t0 * 10000) + 99)
    prev = 0.0
    for k in range(length):
        idx = i0 + k
        if idx >= N:
            break
        dt = k / SR
        env = math.exp(-dt * (20.0 if open_hat else 105.0))
        n = rng.uniform(-1.0, 1.0)
        hp = n - prev * 0.86
        prev = n
        s = hp * env * amp
        L[idx] += s * 0.92
        R[idx] += s * 1.08

def add_sub_drop(L, R, t0, amp=1.0):
    i0 = int(t0 * SR)
    length = int(1.85 * SR)
    ph = 0.0
    rng = random.Random(int(t0 * 1000) + 777)
    lp = 0.0
    for k in range(length):
        idx = i0 + k
        if idx >= N:
            break
        dt = k / SR
        freq = 33.0 + 82.0 * math.exp(-dt * 4.5)
        ph += TWO_PI * freq / SR
        sub = math.tanh(math.sin(ph) * 1.52) * math.exp(-dt * 1.7)
        n = rng.uniform(-1.0, 1.0)
        lp = lp * 0.78 + n * 0.22
        crash = (n - lp * 0.40) * math.exp(-dt * 2.7) * 0.42
        L[idx] += (sub * 0.88 + crash * 1.06) * amp
        R[idx] += (sub * 0.88 + crash * 0.94) * amp

def add_whoosh(L, R, t_peak, dur=0.45, amp=0.34):
    i0 = max(0, int((t_peak - dur * 0.65) * SR))
    length = int(dur * SR)
    rng = random.Random(int(t_peak * 1000) + 321)
    lp = 0.0
    for k in range(length):
        idx = i0 + k
        if idx >= N:
            break
        u = k / max(1, length - 1)
        env = (u ** 1.8) * ((1.0 - u) ** 0.9) * 3.8
        n = rng.uniform(-1.0, 1.0)
        lp += (0.05 + 0.55 * (u ** 1.5)) * (n - lp)
        s = lp * env * amp
        pan = 0.35 + 0.3 * u
        L[idx] += s * (1.0 - pan * 0.35)
        R[idx] += s * (0.65 + pan * 0.35)

def add_riser(L, R, t_start, t_end, amp=0.52):
    i0 = int(t_start * SR)
    i1 = min(N, int(t_end * SR))
    length = max(1, i1 - i0)
    ph1 = ph2 = 0.0
    rng = random.Random(4242)
    lp = 0.0
    for k in range(length):
        idx = i0 + k
        u = k / length
        env = (u ** 1.7) * amp
        f = 175.0 * (2.0 ** (u * 3.1))
        ph1 += TWO_PI * f / SR
        ph2 += TWO_PI * (f * 1.008) / SR
        s1 = SAW_TAB[int((ph1 / TWO_PI) * TAB_SIZE) & (TAB_SIZE - 1)]
        s2 = SAW_TAB[int((ph2 / TWO_PI) * TAB_SIZE) & (TAB_SIZE - 1)]
        n = rng.uniform(-1.0, 1.0)
        lp += (0.04 + 0.45 * u) * (n - lp)
        L[idx] += (s1 * 0.55 + lp * 0.60) * env
        R[idx] += (s2 * 0.55 + lp * 0.60) * env

def add_shutter_click(L, R, t0, amp=0.45):
    """Crisp luxury optical camera shutter / mechanical glass click foley!"""
    i0 = int(t0 * SR)
    length = int(0.065 * SR)
    rng = random.Random(int(t0 * 10000) + 505)
    for k in range(length):
        idx = i0 + k
        if idx >= N:
            break
        dt = k / SR
        # Dual-blade camera shutter transient (0ms + 24ms)
        e1 = math.exp(-dt * 260.0)
        e2 = math.exp(-max(0.0, dt - 0.022) * 280.0) if dt >= 0.022 else 0.0
        n = rng.uniform(-1.0, 1.0)
        ping = math.sin(TWO_PI * 3400.0 * dt) * e1 * 0.45 + math.sin(TWO_PI * 2650.0 * max(0.0, dt - 0.022)) * e2 * 0.40
        s = (n * (e1 * 0.65 + e2 * 0.55) + ping) * amp
        L[idx] += s
        R[idx] += s

def add_brass_swell(L, R, t_start, t_end, root_midi, amp=0.26):
    """Cinema keynote warm Hans-Zimmer-style deep horn/string swell."""
    i0 = max(0, int(t_start * SR))
    i1 = min(N, int(t_end * SR))
    length = max(1, i1 - i0)
    freqs = [m2f(root_midi), m2f(root_midi + 7), m2f(root_midi + 12)]
    incs = [f / SR * TAB_SIZE for f in freqs]
    phs = [0.0, 0.3 * TAB_SIZE, 0.7 * TAB_SIZE]
    lp = 0.0
    for k in range(length):
        idx = i0 + k
        u = k / length
        env = math.sin(u * math.pi) ** 1.3 * amp
        v = 0.0
        for j in range(3):
            p = phs[j] + incs[j]
            if p >= TAB_SIZE:
                p -= TAB_SIZE
            phs[j] = p
            v += SAW_TAB[int(p)] * (1.0 if j == 0 else 0.65)
        alpha = 0.05 + 0.24 * math.sin(u * math.pi)
        lp += alpha * (v * 0.45 - lp)
        L[idx] += lp * env
        R[idx] += lp * env

def add_bell_hit(L, R, t0, midi_notes, amp=0.26, decay=3.6):
    i0 = int(t0 * SR)
    length = int(1.3 * SR)
    freqs = [m2f(m) for m in midi_notes]
    for k in range(length):
        idx = i0 + k
        if idx >= N:
            break
        dt = k / SR
        env = (1.0 - math.exp(-dt * 260.0)) * math.exp(-dt * decay)
        vl = vr = 0.0
        for j, f in enumerate(freqs):
            p1 = TWO_PI * f * dt
            val = math.sin(p1) + 0.35 * math.sin(p1 * 2.0) * math.exp(-dt * 9.0) + 0.14 * math.sin(p1 * 3.0) * math.exp(-dt * 15.0)
            pan = 0.3 + 0.4 * (j / max(1, len(freqs) - 1))
            vl += val * (1.0 - pan * 0.45)
            vr += val * (0.55 + pan * 0.45)
        L[idx] += vl * env * amp / len(freqs)
        R[idx] += vr * env * amp / len(freqs)

def add_supersaw_bar(L, R, t_start, t_end, root_midi, chord_midis, amp=0.36, sidechain=True, bright=0.9, fade_tail=0.0):
    i0 = max(0, int(t_start * SR))
    i1 = min(N, int(t_end * SR))
    f_root = m2f(root_midi)
    voices_l, voices_r = [], []
    for m in chord_midis:
        f = m2f(m)
        voices_l.append(f * 0.9945 / SR * TAB_SIZE)
        voices_l.append(f * 1.0055 / SR * TAB_SIZE)
        voices_r.append(f * 0.9960 / SR * TAB_SIZE)
        voices_r.append(f * 1.0042 / SR * TAB_SIZE)
    ph_l = [random.random() * TAB_SIZE for _ in voices_l]
    ph_r = [random.random() * TAB_SIZE for _ in voices_r]
    sub_inc = f_root / SR * TAB_SIZE
    sub_ph = 0.0
    n_v = len(voices_l)
    inv_v = 1.0 / n_v
    lp_l = lp_r = 0.0
    lp_alpha = min(0.95, 0.22 + 0.56 * bright)
    tail_samples = int(fade_tail * SR)

    for idx in range(i0, i1):
        t = idx / SR
        env = 1.0
        if idx - i0 < 400:
            env = (idx - i0) / 400.0
        elif tail_samples > 0 and i1 - idx < tail_samples:
            u = (i1 - idx) / tail_samples
            env = u * u
        elif i1 - idx < 900:
            env = (i1 - idx) / 900.0

        if sidechain:
            b_frac = (t % BEAT) / BEAT
            pump = 0.14 + 0.86 * (1.0 - math.exp(-b_frac * 6.8))
        else:
            pump = 1.0

        sl = 0.0
        for v in range(n_v):
            p = ph_l[v] + voices_l[v]
            if p >= TAB_SIZE:
                p -= TAB_SIZE
            ph_l[v] = p
            sl += SAW_TAB[int(p)]
        sr = 0.0
        for v in range(n_v):
            p = ph_r[v] + voices_r[v]
            if p >= TAB_SIZE:
                p -= TAB_SIZE
            ph_r[v] = p
            sr += SAW_TAB[int(p)]

        lp_l += lp_alpha * (sl * inv_v - lp_l)
        lp_r += lp_alpha * (sr * inv_v - lp_r)

        sub_ph += sub_inc
        if sub_ph >= TAB_SIZE:
            sub_ph -= TAB_SIZE
        sub = SIN_TAB[int(sub_ph)] * 0.68 + SAW_TAB[int(sub_ph)] * 0.24

        g = env * pump * amp
        L[idx] += (lp_l * 0.96 + sub * 0.65) * g
        R[idx] += (lp_r * 0.96 + sub * 0.65) * g

def add_pluck_arp(L, R, t0, midi, amp=0.18, pan=0.5):
    i0 = int(t0 * SR)
    length = int(0.26 * SR)
    f = m2f(midi)
    inc = f / SR * TAB_SIZE
    ph = 0.0
    lp = 0.0
    for k in range(length):
        idx = i0 + k
        if idx >= N:
            break
        dt = k / SR
        ph += inc
        if ph >= TAB_SIZE:
            ph -= TAB_SIZE
        raw = SAW_TAB[int(ph)] * 0.72 + SIN_TAB[int((ph * 2.0) % TAB_SIZE)] * 0.28
        lp += (0.06 + 0.66 * math.exp(-dt * 24.0)) * (raw - lp)
        env = (1.0 - math.exp(-dt * 320.0)) * math.exp(-dt * 10.5)
        s = lp * env * amp
        L[idx] += s * (1.0 - pan * 0.45)
        R[idx] += s * (0.55 + pan * 0.45)

def main():
    random.seed(20261210)
    L = [0.0] * N
    R = [0.0] * N

    print(f"Synthesizing 68.06s 134 BPM High-Adrenaline Anthem ({N} samples)...")

    prog_main = [
        (45, [57, 60, 64, 67, 71]),  # Am9
        (41, [53, 57, 60, 64, 67]),  # Fmaj9
        (48, [60, 64, 67, 71, 74]),  # Cmaj9
        (43, [55, 59, 62, 67, 71]),  # G6
    ]
    prog_climax = [
        (47, [59, 62, 66, 69, 73]),  # Bm9 (+2 semitones)
        (43, [55, 59, 62, 66, 69]),  # Gmaj9
        (50, [62, 66, 69, 73, 76]),  # Dmaj9
        (45, [57, 61, 64, 69, 73]),  # A6
    ]
    prog_killshot = [
        (52, [64, 68, 71, 75, 78]),  # Emaj9 (+4 semitones SOARING KILL-SHOT!)
        (49, [61, 64, 68, 71, 75]),  # C#m9
        (45, [57, 61, 64, 68, 71]),  # Amaj9
        (47, [59, 63, 66, 71, 75]),  # B6
    ]

    # Bars 0-2 (0.0 - 3.58s): Tense dark pulsing intro hook
    add_supersaw_bar(L, R, 0.0, 2.0 * BAR, 45, [57, 64, 69], amp=0.22, sidechain=True, bright=0.42)
    add_riser(L, R, 1.45 * BAR, 2.0 * BAR, amp=0.38)

    # Bars 2-26 (3.58 - 46.57s): High-energy driving groove (extra boost on Bars 11-16 4K120!)
    for b in range(2, 26):
        root, ch = prog_main[(b - 2) % 4]
        is_4k = (11 <= b < 16)
        bright = 1.0 if is_4k else (0.72 if b < 5 else 0.85)
        amp = 0.42 if is_4k else 0.34
        add_supersaw_bar(L, R, b * BAR, (b + 1) * BAR, root, ch, amp=amp, sidechain=True, bright=bright)

    # Bars 26-27.75 (46.57 - 49.70s): Snare roll buildup -> 1-beat SILENCE (49.70 - 50.15s)!
    add_supersaw_bar(L, R, 26 * BAR, 27.75 * BAR, 41, [53, 60, 64, 69], amp=0.38, sidechain=False, bright=0.95)
    add_riser(L, R, 26.0 * BAR, 27.75 * BAR, amp=0.54)

    # Bars 28-31 (50.15 - 55.52s): CLIMAX 1 — ROADMAP 1.0 -> 1.1 -> 2.0 -> X.0
    for b in range(28, 31):
        root, ch = prog_climax[(b - 28) % 4]
        add_supersaw_bar(L, R, b * BAR, (b + 1) * BAR, root, ch, amp=0.46, sidechain=True, bright=1.0)

    # Bars 31-33.38 (55.52 - 59.78s): THE FAKE ENDING -> fades to TOTAL SILENCE (59.78 - 60.90s = 1.11s silence!)
    add_supersaw_bar(L, R, 31 * BAR, 33.38 * BAR, 50, [62, 66, 69, 73, 78], amp=0.28, sidechain=False, bright=0.52, fade_tail=2.5)

    # Bar 34-35 (60.90 - 62.69s): POST-CREDITS TWIST ("等一下……还有一个压轴秘密。")
    add_bell_hit(L, R, 34.0 * BAR, [76, 83], amp=0.32, decay=2.8)
    add_bell_hit(L, R, 34.5 * BAR, [78, 85], amp=0.36, decay=2.8)
    add_riser(L, R, 34.35 * BAR, 34.97 * BAR, amp=0.56)

    # Bars 35-40 (62.69 - 71.64s): COLOSSAL E-MAJOR GITHUB KILL-SHOT!!
    for b in range(35, 39):
        root, ch = prog_killshot[(b - 35) % 4]
        add_supersaw_bar(L, R, b * BAR, (b + 1) * BAR, root, ch, amp=0.50, sidechain=True, bright=1.0)
    add_supersaw_bar(L, R, 39 * BAR, 40 * BAR, 52, [64, 68, 71, 75, 78], amp=0.38, sidechain=False, bright=0.72, fade_tail=1.45)

    # Percussion
    print("Layering 134 BPM punchy kicks, claps, 16th hats & snare buildup...")
    for b_idx in [0, 2, 4, 6]:
        add_kick(L, R, b_idx * BEAT, amp=0.94, punch=1.2)
        if b_idx in (2, 6):
            add_snare_clap(L, R, b_idx * BEAT, amp=0.60)
    add_kick(L, R, 7.5 * BEAT, amp=0.84)
    add_snare_clap(L, R, 7.75 * BEAT, amp=0.58, tight=True)

    # Driving groove across Acts 1-6 (2..25), Climax 1 (28..30), and Kill-Shot (35..38)
    for b in list(range(2, 26)) + list(range(28, 31)) + list(range(35, 39)):
        is_kill = b >= 35
        is_peak = is_kill or (28 <= b < 31) or (11 <= b < 16)
        for beat in range(4):
            t_beat = (b * 4 + beat) * BEAT
            add_kick(L, R, t_beat, amp=(1.04 if is_kill else (0.96 if is_peak else 0.86)), punch=(1.22 if is_peak else 1.05))
            if beat in (1, 3):
                add_snare_clap(L, R, t_beat, amp=(0.68 if is_kill else (0.62 if is_peak else 0.54)))
            if beat == 2 and (b % 2 == 1 or is_peak):
                add_kick(L, R, t_beat + 0.5 * BEAT, amp=(0.74 if is_peak else 0.64))
            for sub in range(4):
                t_sub = t_beat + sub * 0.25 * BEAT
                open_h = (sub == 2 and beat in (1, 3) and is_peak)
                h_amp = (0.20 if sub % 2 == 0 else 0.11) * (1.25 if is_peak else 1.0)
                add_hat(L, R, t_sub, amp=h_amp, open_hat=open_h)

    # Accelerating snare roll buildup (Bars 26-27.75)
    t_b26 = 26 * BAR
    for i in range(4):
        add_snare_clap(L, R, t_b26 + i * BEAT, amp=0.46 + i * 0.05, tight=True)
        add_kick(L, R, t_b26 + i * BEAT, amp=0.74)
    t_b27 = 27 * BAR
    for i in range(4):
        add_snare_clap(L, R, t_b27 + i * 0.5 * BEAT, amp=0.58 + i * 0.04, tight=True)
    for i in range(4):
        add_snare_clap(L, R, t_b27 + 2.0 * BEAT + i * 0.25 * BEAT, amp=0.68 + i * 0.03, tight=True)

    # Soaring kinetic synth arpeggio
    arp_main = [69, 72, 76, 79, 81, 79, 76, 72]
    arp_climax = [74, 78, 81, 83, 86, 83, 81, 78]
    arp_kill = [76, 80, 83, 87, 88, 87, 83, 80]
    for b in list(range(2, 26)) + list(range(28, 31)) + list(range(35, 39)):
        seq = arp_kill if b >= 35 else (arp_climax if b >= 28 else arp_main)
        is_4k = (11 <= b < 16)
        a_amp = 0.25 if b >= 35 else (0.22 if (b >= 28 or is_4k) else 0.14)
        for step in range(8):
            t_s = b * BAR + step * 0.5 * BEAT
            midi = seq[step % len(seq)]
            if (b >= 35 or is_4k) and step % 4 == 0:
                midi += 12
            pan = 0.2 + 0.6 * ((step % 4) / 3.0)
            add_pluck_arp(L, R, t_s, midi, amp=a_amp, pan=pan)

    # Cinema Drops, Whooshes & Chimes
    add_sub_drop(L, R, 2 * BAR, amp=0.96)     # 3.58s SURPRISE BRAND DROP!
    add_sub_drop(L, R, 11 * BAR, amp=1.05)    # 19.70s 4K 120FPS 100Mbps RECORDING DROP!
    add_sub_drop(L, R, 16 * BAR, amp=0.80)    # 28.66s Dedicated Multi-Screen Collab!
    add_sub_drop(L, R, 19 * BAR, amp=0.78)    # 34.03s Dedicated Huawei Share!
    add_sub_drop(L, R, 22 * BAR, amp=0.78)    # 39.40s NIC Brands
    add_sub_drop(L, R, 28 * BAR, amp=1.10)    # 50.15s CLIMAX 1 (Roadmap)
    add_sub_drop(L, R, 31 * BAR, amp=0.72)    # 55.52s Fake-Out End Card
    add_sub_drop(L, R, 35 * BAR, amp=1.20)    # 62.69s COLOSSAL GITHUB KILL-SHOT DROP!
    add_sub_drop(L, R, 39 * BAR, amp=0.84)    # 69.85s Final Emaj9 Ring Out!

    for bar_cut in [2, 5, 8, 11, 16, 19, 22, 28, 31, 35]:
        add_whoosh(L, R, bar_cut * BAR, dur=0.42, amp=0.34)

    # Cinema Hybrid Brass Swells & Camera Shutter / Glass Click Foley!
    add_brass_swell(L, R, 2 * BAR, 5 * BAR, 33, amp=0.26)       # Hero Brand Reveal
    add_brass_swell(L, R, 11 * BAR, 15.5 * BAR, 33, amp=0.30)   # 4K 120FPS Cinema Reveal
    add_brass_swell(L, R, 28 * BAR, 31 * BAR, 35, amp=0.32)     # Roadmap Climax
    add_brass_swell(L, R, 35 * BAR, 39.5 * BAR, 40, amp=0.36)   # E-major GitHub Kill-Shot!
    add_shutter_click(L, R, 5 * BAR + 2.25, amp=0.42)           # Installer click foley
    add_shutter_click(L, R, 11 * BAR + 0.02, amp=0.58)          # 4K120 ● REC camera shutter click!
    add_shutter_click(L, R, 19 * BAR + 0.85, amp=0.42)          # Share Control Center toggle click!

    add_bell_hit(L, R, 2 * BAR, [72, 76, 79, 84], amp=0.28)
    add_bell_hit(L, R, 11 * BAR, [72, 76, 79, 84, 88], amp=0.32)
    add_bell_hit(L, R, 16 * BAR, [72, 76, 79], amp=0.24)
    add_bell_hit(L, R, 28 * BAR, [74, 78, 81, 86], amp=0.36)
    add_bell_hit(L, R, 35 * BAR, [76, 80, 83, 88, 92], amp=0.42, decay=2.8)
    add_bell_hit(L, R, 39 * BAR, [76, 80, 83, 88, 95], amp=0.36, decay=2.4)

    print("Mastering 68.06s high-punch stereo 48kHz WAV...")
    fade_out_len = int(1.4 * SR)
    peak = 0.001
    for i in range(N):
        L[i] = math.tanh(L[i] * 0.94)
        R[i] = math.tanh(R[i] * 0.94)
        if i >= N - fade_out_len:
            u = (N - i) / fade_out_len
            g = u * u
            L[i] *= g
            R[i] *= g
        ap = max(abs(L[i]), abs(R[i]))
        if ap > peak:
            peak = ap

    gain = 0.93 / peak
    out_wav = os.path.join(os.path.dirname(__file__), "soundtrack.wav")
    with wave.open(out_wav, "wb") as wf:
        wf.setnchannels(2)
        wf.setsampwidth(2)
        wf.setframerate(SR)
        buf = bytearray(N * 4)
        pack_into = struct.pack_into
        for i in range(N):
            sl = int(max(-32767, min(32767, L[i] * gain * 32767.0)))
            sr = int(max(-32767, min(32767, R[i] * gain * 32767.0)))
            pack_into("<hh", buf, i * 4, sl, sr)
        wf.writeframes(buf)

    print(f"Saved 68.06s 134 BPM anthem: {out_wav} ({os.path.getsize(out_wav)} bytes, {DURATION:.3f}s)")

if __name__ == "__main__":
    main()
