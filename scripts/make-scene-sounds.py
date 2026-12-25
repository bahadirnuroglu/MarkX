# Synthesises the sound of each introduction scene, event by event, to the scene's own clock
# (the times are the ones in IntroView's save / find / anywhere).
#   usage: python3 scripts/make-scene-sounds.py <out-dir>   -> scene1.wav scene2.wav scene3.wav
import numpy as np, wave, sys, os

SR = 48000

class Track:
    def __init__(self, seconds, seed):
        self.n = int(SR * seconds); self.seconds = seconds
        self.L = np.zeros(self.n); self.R = np.zeros(self.n)
        self.rng = np.random.default_rng(seed)

    def put(self, at, sig, pan=0.0, gain=1.0):
        i = int(at * SR)
        if i >= self.n: return
        sig = sig[: self.n - i]
        self.L[i:i + len(sig)] += sig * gain * np.sqrt(0.5 * (1 - pan))
        self.R[i:i + len(sig)] += sig * gain * np.sqrt(0.5 * (1 + pan))

    def noise(self, seconds, low, high):
        n = int(seconds * SR)
        spec = np.fft.rfft(self.rng.standard_normal(n))
        f = np.fft.rfftfreq(n, 1 / SR)
        spec *= np.exp(-0.5 * ((np.log(np.maximum(f, 1)) - np.log(np.sqrt(low * high))) / (np.log(high / low) / 2.2)) ** 2)
        x = np.fft.irfft(spec, n)
        return x / (np.abs(x).max() + 1e-9)

    # a key on a keyboard, heard softly: a tiny bright tick
    def tick(self, at, pan=0.0, gain=1.0):
        t = np.arange(int(0.05 * SR)) / SR
        pitch = 2100 + self.rng.uniform(-260, 260)
        sig = np.sin(2 * np.pi * pitch * t) * np.exp(-t / 0.006) * 0.5 + self.noise(0.05, 2500, 7000) * np.exp(-t / 0.004) * 0.5
        self.put(at, sig, pan, 0.11 * gain * self.rng.uniform(0.75, 1.0))

    # a real key going down: lower, with a little body
    def key(self, at, pitch=170.0, pan=0.0, gain=1.0):
        t = np.arange(int(0.16 * SR)) / SR
        sig = np.sin(2 * np.pi * pitch * t * (1 - 0.6 * t)) * np.exp(-t / 0.035) * 0.9 + self.noise(0.16, 700, 3200) * np.exp(-t / 0.010) * 0.55
        self.put(at, sig, pan, 0.30 * gain)

    # a card arriving: a soft round drop that falls in pitch
    def pop(self, at, pitch, pan=0.0, gain=1.0):
        t = np.arange(int(0.5 * SR)) / SR
        glide = pitch * (1 + 0.5 * np.exp(-t / 0.03))
        phase = 2 * np.pi * np.cumsum(glide) / SR
        sig = (np.sin(phase) + 0.25 * np.sin(2 * phase)) * np.minimum(1, t / 0.004) * np.exp(-t / 0.11)
        self.put(at, sig, pan, 0.20 * gain)

    # glass: a clear note with a long tail
    def glass(self, at, pitch, pan=0.0, gain=1.0, decay=0.9):
        t = np.arange(int(min(self.seconds - at, decay * 5) * SR)) / SR
        sig = sum(a * np.sin(2 * np.pi * pitch * m * t) * np.exp(-t / (decay / m ** 0.8))
                  for m, a in [(1, 1.0), (2.01, 0.32), (3.02, 0.12), (4.2, 0.05)])
        self.put(at, sig * np.minimum(1, t / 0.006), pan, 0.16 * gain)

    # air moving: from one colour of hiss to another
    def whoosh(self, at, seconds, start, end, pan=0.0, gain=1.0):
        n = int(seconds * SR); t = np.arange(n) / SR
        a = self.noise(seconds, start * 0.6, start * 1.6); b = self.noise(seconds, end * 0.6, end * 1.6)
        mix = t / seconds
        shape = np.sin(np.pi * np.clip(mix, 0, 1)) ** 1.5
        self.put(at, (a * (1 - mix) + b * mix) * shape, pan, 0.10 * gain)

    def thump(self, at, pitch=62.0, gain=1.0):
        t = np.arange(int(0.5 * SR)) / SR
        self.put(at, np.sin(2 * np.pi * pitch * t * (1 + 0.5 * np.exp(-t / 0.02))) * np.minimum(1, t / 0.004) * np.exp(-t / 0.12), 0, 0.34 * gain)

    def typing(self, start, end, count, pan=0.0):
        for i in range(count):
            self.tick(start + (end - start) * (i + self.rng.uniform(-0.18, 0.18)) / count, pan + self.rng.uniform(-0.12, 0.12))

    def write(self, path):
        L, R = self.L, self.R
        def room(x, shift):
            y = x.copy()
            for delay, g in [(0.0297, 0.30), (0.0411, 0.26), (0.0587, 0.21), (0.0831, 0.17), (0.1319, 0.12), (0.1973, 0.09), (0.2861, 0.06), (0.41, 0.04)]:
                k = int(delay * SR) + shift; y[k:] += g * x[:-k]
            return 0.8 * x + 0.2 * y
        L = room(L, 0); R = room(R, 41)
        peak = max(np.abs(L).max(), np.abs(R).max())
        L = np.tanh(L / peak * 1.2) * 0.7; R = np.tanh(R / peak * 1.2) * 0.7
        t = np.arange(self.n) / SR
        fade = np.clip((self.seconds - t) / 0.4, 0, 1); L *= fade; R *= fade
        pcm = (np.stack([L, R], axis=1) * 32767).astype('<i2')
        with wave.open(path, 'wb') as w:
            w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(pcm.tobytes())
        print(os.path.basename(path), 'rms', round(float(np.sqrt((L ** 2).mean())), 4))

A4, CS5, E5, A5, CS6, E6 = 440.0, 554.37, 659.25, 880.0, 1108.73, 1318.51
out = sys.argv[1]

# 1. "Gördüğünü kaydet": five cards fly in, sink into the bar, two words are typed, Return, saved.
s = Track(6.6, 11)
for i, (pitch, pan) in enumerate([(A4, -0.6), (CS5, 0.6), (E5, -0.4), (A5, 0.4), (CS6, 0.0)]):
    s.pop(0.35 + 0.2 * i + 0.22, pitch * 0.5, pan)          # each lands a little after it sets off
s.whoosh(2.45, 0.95, 2600, 500, 0, 1.1)                    # drawn down into the bar
s.thump(3.2, 64, 0.8)
s.typing(3.6, 4.5, 14, -0.1)
s.key(4.8, 150, 0.1)
s.glass(5.1, A5, -0.2); s.glass(5.19, E6, 0.25, 0.8)        # saved
s.write(os.path.join(out, 'scene1.wav'))

# 2. "Bir kelimeyle bul": a word is typed, and what matches lights up out of the wall of cards.
s = Track(5.6, 12)
s.typing(1.6, 2.3, 5, 0.0)
s.whoosh(2.3, 0.9, 700, 3800, 0, 0.8)                      # the rest falls back
for i, (pitch, pan) in enumerate([(E5, -0.5), (A5, 0.5), (CS6, -0.2), (E6, 0.3), (A5 * 2, 0.0)]):
    s.glass(2.42 + 0.12 * i, pitch, pan, 0.55, 0.7)        # found, one after another
s.glass(3.1, A4, 0, 0.5, 1.2)
s.write(os.path.join(out, 'scene2.wav'))

# 3. "Her yerden": three keys go down, the bar rises, a link is typed, saved.
s = Track(6.2, 13)
for i in range(3):
    s.key(0.8 + 0.22 * i, 150 + 22 * i, -0.35 + 0.35 * i)
s.whoosh(1.9, 0.7, 500, 2800, 0, 1.0)                      # the bar comes up
s.glass(2.3, A4, 0, 0.55, 1.1); s.thump(2.3, 70, 0.45)
s.typing(3.0, 4.1, 18, 0.0)
s.glass(4.7, A5, -0.2); s.glass(4.79, E6, 0.25, 0.8)        # saved
s.write(os.path.join(out, 'scene3.wav'))
