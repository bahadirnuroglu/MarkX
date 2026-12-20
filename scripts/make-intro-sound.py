# Synthesises the launch sound to match the picture, event by event.
#   0.00  the glass tile swells up out of the dark      -> a soft low bloom and a breath of air
#   0.55  a wave of oil leaves the tile                  -> a slow shimmer moving outward
#   1.20  the wordmark falls away into the dark          -> everything is drawn inward, rising
#   1.47  the drop lands: the lens appears               -> a water drop and a low thump
#   1.50  rings run through the lens                     -> a bell that trembles at the rings' pace
#   2.07  the X stands                                   -> a clear two-note chime
#   2.1+  ripples travel out to the edges                -> the chime's tail, and a fading tremble
import numpy as np, wave, sys

SR = 48000
N = int(SR * 4.8)
t = np.arange(N) / SR
L = np.zeros(N); R = np.zeros(N)

def env(start, attack, decay, power=1.0):
    x = t - start
    e = np.where(x < 0, 0.0, np.where(x < attack, (x / max(attack, 1e-6)) ** 2, np.exp(-(x - attack) / decay)))
    return e ** power

def add(sig, pan=0.0, gain=1.0):
    global L, R
    L += sig * gain * np.sqrt(0.5 * (1 - pan)); R += sig * gain * np.sqrt(0.5 * (1 + pan))

def lowpass(x, cutoff):
    a = np.exp(-2 * np.pi * cutoff / SR); y = np.empty_like(x); acc = 0.0
    for i in range(len(x)):
        acc = (1 - a) * x[i] + a * acc; y[i] = acc
    return y

rng = np.random.default_rng(7)
noise = rng.standard_normal(N)

# 0.00 bloom: a low note that opens, with a little air over it
bloom = np.sin(2 * np.pi * (52 * t + 9 * np.minimum(t, 0.5) ** 2)) * env(0.0, 0.22, 0.38)
add(bloom, 0, 0.42)
air = lowpass(noise, 1800) - lowpass(noise, 300)
add(air * env(0.0, 0.3, 0.35), -0.1, 0.10)
# a soft glass chord under the first shot
for f, pan in [(220.0, -0.4), (329.63, 0.3), (440.0, 0.0), (659.25, 0.5)]:
    tone = np.sin(2 * np.pi * f * t + 0.6 * np.sin(2 * np.pi * 2.1 * t))
    add(tone * env(0.08, 0.5, 0.6), pan, 0.045)

# 0.55 the wave leaving the tile: a shimmer that drifts from centre outward
shimmer = (lowpass(noise, 6000) - lowpass(noise, 2500)) * env(0.55, 0.25, 0.3)
drift = np.clip((t - 0.55) / 0.6, 0, 1)
L += shimmer * 0.05 * (1 - 0.5 * drift); R += shimmer * 0.05 * (0.5 + 0.5 * drift)

# 1.20 drawn inward: a rising pull that stops dead on the cut
x = np.clip((t - 1.12) / 0.345, 0, 1)
pull = np.sin(2 * np.pi * np.cumsum(140 + 520 * x ** 2.2) / SR) * (x ** 2.5) * (t < 1.465)
add(pull, 0, 0.13)
add((lowpass(noise, 5000) - lowpass(noise, 900)) * (x ** 3) * (t < 1.465), 0, 0.10)

# 1.47 the drop: a quick falling plop over a soft thump
d = t - 1.468
plop = np.sin(2 * np.pi * np.cumsum(np.where(d > 0, 1250 * np.exp(-d / 0.035) + 330, 0)) / SR) * env(1.468, 0.004, 0.07)
add(plop, 0, 0.42)
thump = np.sin(2 * np.pi * (48 * d + 30 * np.exp(-np.maximum(d, 0) / 0.05) * 0.05)) * env(1.468, 0.008, 0.22)
add(thump, 0, 0.6)

# 1.50 the rings: a bell whose loudness trembles at about five a second, slowing as they calm
trem = 0.5 + 0.5 * np.cos(2 * np.pi * (5.0 * (t - 1.5) - 0.45 * np.maximum(t - 1.5, 0) ** 2))
for f, g, pan in [(587.33, 1.0, -0.25), (880.0, 0.7, 0.25), (1174.66, 0.35, 0.0), (1760.0, 0.16, 0.4)]:
    bell = np.sin(2 * np.pi * f * t + 1.4 * np.exp(-np.maximum(t - 1.5, 0) / 0.25) * np.sin(2 * np.pi * f * 2.76 * t))
    add(bell * env(1.5, 0.02, 0.5) * (0.35 + 0.65 * trem), pan, 0.085 * g)

# 2.07 the X stands: two clear notes, a fifth apart, the second a breath after the first
for start, f, pan in [(2.07, 880.0, -0.2), (2.07, 1318.5, 0.2), (2.19, 1760.0, 0.0)]:
    note = np.sin(2 * np.pi * f * t) + 0.25 * np.sin(2 * np.pi * f * 2.0 * t) + 0.08 * np.sin(2 * np.pi * f * 3.01 * t)
    add(note * env(start, 0.006, 0.75), pan, 0.085)
# and the ripples going out under it: a low, slow, fading tremble
out = np.sin(2 * np.pi * 110 * t) * env(2.07, 0.25, 0.9) * (0.6 + 0.4 * np.cos(2 * np.pi * 5.0 * (t - 2.07)))
add(out, 0, 0.07)

# a small room around all of it
def room(x):
    y = x.copy()
    for delay, gain in [(0.0297, 0.33), (0.0411, 0.29), (0.0587, 0.24), (0.0831, 0.19), (0.1319, 0.14), (0.1973, 0.10), (0.2861, 0.07)]:
        n = int(delay * SR); y[n:] += gain * x[:-n]
    tail = np.zeros_like(x); fb = 0.5; n = int(0.0713 * SR)
    buf = y.copy()
    for start in range(n, len(x), n):
        end = min(len(x), start + n)
        buf[start:end] += fb * buf[start - n:start - n + (end - start)]
    return 0.78 * x + 0.22 * lowpass(buf, 5200)
L = room(L); R = room(np.roll(R, 37))

# level, a gentle limiter, clean ends
peak = max(np.abs(L).max(), np.abs(R).max())
L = np.tanh(L / peak * 1.25) * 0.82; R = np.tanh(R / peak * 1.25) * 0.82
fade = np.clip((4.8 - t) / 0.5, 0, 1); L *= fade; R *= fade
pcm = (np.stack([L, R], axis=1) * 32767).astype('<i2')
with wave.open(sys.argv[1], 'wb') as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(pcm.tobytes())
print('peak', round(float(max(np.abs(L).max(), np.abs(R).max())), 3), 'rms', round(float(np.sqrt((L ** 2).mean())), 4))
