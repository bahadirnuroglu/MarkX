# Synthesises the sound of the opening film and of the three introduction scenes, event by event, to their clocks
# (IntroView's save / find / anywhere). The language is a film's, not a game's: no tunes, no bells, no plops.
# Low soft hits, air moving past, a warm ground that opens when something is done, keys heard through felt.
#   usage: python3 scripts/make-sounds.py <out-dir>   -> intro.wav scene1.wav scene2.wav scene3.wav
import numpy as np, wave, sys, os

SR = 48000

def band(x, low, high, slope=2.0):
    """Keeps low..high, falling away smoothly on both sides."""
    f = np.maximum(np.fft.rfftfreq(len(x), 1 / SR), 1e-3)
    g = 1 / np.sqrt(1 + (low / f) ** (2 * slope)) / np.sqrt(1 + (f / high) ** (2 * slope))
    return np.fft.irfft(np.fft.rfft(x) * g, len(x))

def smooth(x): return x * x * (3 - 2 * x)

class Track:
    def __init__(self, seconds, seed):
        self.n = int(SR * seconds); self.seconds = seconds
        self.dry = np.zeros((2, self.n)); self.wet = np.zeros((2, self.n))
        self.rng = np.random.default_rng(seed)

    def put(self, at, sig, pan=0.0, gain=1.0, space=0.3):
        """`pan` may move during the sound; `space` is how much of it goes to the room."""
        i = int(at * SR)
        if i >= self.n: return
        sig = sig[: self.n - i]
        p = np.broadcast_to(pan, (len(pan) if np.ndim(pan) else len(sig),))[: len(sig)]
        both = np.stack([sig * np.sqrt(0.5 * (1 - p)), sig * np.sqrt(0.5 * (1 + p))]) * gain
        self.dry[:, i:i + len(sig)] += both * (1 - space); self.wet[:, i:i + len(sig)] += both * space

    def noise(self, n): return self.rng.standard_normal(n)

    def air(self, at, seconds, start, end, pan=(0.0, 0.0), gain=1.0, peak=0.5, width=0.55, space=0.35):
        """Air moving past: noise whose colour travels from `start` to `end` Hz, loudest at `peak`."""
        n = int(seconds * SR); hop = 512; size = 2048; out = np.zeros(n + size); w = np.hanning(size)
        f = np.maximum(np.fft.rfftfreq(size, 1 / SR), 1)
        src = self.noise(n + size)
        for i in range(0, n, hop):
            c = start * (end / start) ** smooth(i / n)
            out[i:i + size] += np.fft.irfft(np.fft.rfft(src[i:i + size] * w) * np.exp(-0.5 * (np.log(f / c) / width) ** 2) / (c / 1000) ** 0.3, size)
        x = np.arange(n) / n
        shape = np.where(x < peak, smooth(x / peak), smooth((1 - x) / (1 - peak))) ** 1.6
        self.put(at, out[:n] / 6 * shape, np.linspace(pan[0], pan[1], n), 0.95 * gain, space)

    def hit(self, at, pitch=44.0, gain=1.0, decay=0.32):
        """A low soft hit, felt more than heard, with a breath of felt on its front."""
        t = np.arange(int(1.6 * SR)) / SR
        body = np.sin(2 * np.pi * np.cumsum(pitch * (1 + 0.7 * np.exp(-t / 0.035))) / SR) * (1 - np.exp(-t / 0.006)) * np.exp(-t / decay)
        # an octave up, so it is there on a laptop's speakers too
        upper = np.sin(2 * np.pi * np.cumsum(2.5 * pitch * (1 + 0.5 * np.exp(-t / 0.03))) / SR) * (1 - np.exp(-t / 0.005)) * np.exp(-t / (decay * 0.38))
        felt = band(self.noise(len(t)), 120, 620) * np.exp(-t / 0.03) * (1 - np.exp(-t / 0.003))
        self.put(at, body * 0.62 + upper * 0.34 + felt * 0.5, 0, 0.75 * gain, 0.22)

    def touch(self, at, pan=0.0, gain=1.0):
        """Something light being set down on cloth."""
        t = np.arange(int(0.25 * SR)) / SR
        x = band(self.noise(len(t)), 200, 1700) * (1 - np.exp(-t / 0.004)) * np.exp(-t / 0.032)
        self.put(at, x + 0.35 * np.sin(2 * np.pi * 105 * t) * np.exp(-t / 0.045), pan, 0.42 * gain, 0.3)

    def key(self, at, pan=0.0, gain=1.0, weight=1.0):
        """A good keyboard, muted: down, and a fainter up."""
        for after, level in [(0.0, 1.0), (0.072 + 0.02 * self.rng.random(), 0.28)]:
            t = np.arange(int(0.12 * SR)) / SR; v = self.rng.uniform(0.88, 1.12)
            x = band(self.noise(len(t)), 300 * v, 2600 * v) * np.exp(-t / 0.009) + 0.55 * weight * np.sin(2 * np.pi * 128 * v * t) * np.exp(-t / 0.022)
            self.put(at + after, x * (1 - np.exp(-t / 0.0012)), pan, 0.36 * gain * level, 0.16)

    def typing(self, start, end, count, pan=0.0, gain=0.42):
        for i in range(count):
            self.key(start + (end - start) * (i + self.rng.uniform(-0.2, 0.2)) / count, pan + self.rng.uniform(-0.15, 0.15), gain * self.rng.uniform(0.6, 1.0), 0.5)

    def ground(self, at, seconds, notes, bright=(500, 900), gain=1.0, attack=0.8, release=1.2, space=0.55):
        """A warm chord with no start of its own; `bright` is how far it opens, from and to."""
        n = int(seconds * SR); t = np.arange(n) / SR
        shape = smooth(np.clip(t / attack, 0, 1)) * smooth(np.clip((seconds - t) / release, 0, 1))
        cut = bright[0] * (bright[1] / bright[0]) ** smooth(np.clip(t / (attack * 1.6), 0, 1))
        for note in notes:
            for cents, pan in [(-7, -0.7), (0, 0.0), (6, 0.7)]:
                f = note * 2 ** (cents / 1200); x = np.zeros(n); first = self.rng.uniform(0, 2 * np.pi)
                for h in range(1, 13):
                    if f * h > 6000: break
                    x += np.sin(2 * np.pi * f * h * t + first * h) / h / (1 + (f * h / cut) ** 3)
                self.put(at, x * shape * (0.9 + 0.1 * np.sin(2 * np.pi * 0.31 * t + first)), pan, 0.021 * gain * (110 / note) ** 0.25, space)

    def pull(self, until, seconds, notes, gain=1.0):
        """Everything drawn in, stopping dead where the hit falls: a breath and a chord, growing."""
        n = int(seconds * SR); t = np.arange(n) / SR; x = t / seconds
        grow = x ** 3 * (1 - smooth(np.clip((t - seconds + 0.025) / 0.025, 0, 1)))
        self.put(until - seconds, band(self.noise(n), 400, 4200) * grow, 0, 0.36 * gain, 0.2)
        for f in notes: self.put(until - seconds, np.sin(2 * np.pi * f * t) * grow, 0, 0.10 * gain, 0.2)

    def write(self, path, room=1.9, level=0.62):
        # The room: a dense tail, darker as it fades, different in each ear.
        m = int(room * 1.4 * SR); t = np.arange(m) / SR; out = self.dry.copy()
        for ear in range(2):
            r = np.random.default_rng(90 + ear).standard_normal(m)
            tail = band(r, 160, 5200) * np.exp(-t / (room / 5)) + 0.7 * band(r, 90, 1100) * np.exp(-t / (room / 3.2))
            tail *= 1 - np.exp(-t / 0.012); tail /= np.sqrt((tail ** 2).sum())
            size = self.n + m
            out[ear] += 1.5 * np.fft.irfft(np.fft.rfft(self.wet[ear], size) * np.fft.rfft(tail, size), size)[: self.n]
            out[ear] = band(out[ear], 28, 11000)
        out = np.tanh(out / np.abs(out).max() * 1.35) / np.tanh(1.35) * level
        t = np.arange(self.n) / SR
        out *= np.clip(t / 0.01, 0, 1) * smooth(np.clip((self.seconds - t) / 0.7, 0, 1))
        with wave.open(path, 'wb') as w:
            w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes((out.T * 32767).astype('<i2').tobytes())
        s = np.abs(np.fft.rfft(out.mean(0))) ** 2; f = np.fft.rfftfreq(self.n, 1 / SR)
        print(f'{os.path.basename(path):11} peak {np.abs(out).max():.2f} rms {np.sqrt((out ** 2).mean()):.3f} centre {(s * f).sum() / s.sum():.0f} Hz, over 3 kHz {100 * s[f > 3000].sum() / s.sum():.2f}%')

D2, A2, D3, E3, FS3, A3, B3, E4, A4 = 73.42, 110.0, 146.83, 164.81, 185.0, 220.0, 246.94, 329.63, 440.0
out = sys.argv[1]

# The opening: the glass comes up, a wave leaves it, the name is drawn in; the drop; the X stands.
s = Track(4.8, 7)
s.ground(0.0, 1.75, [D2, A2, D3], (260, 900), 1.0, attack=0.7, release=0.3)
s.hit(0.12, 40, 0.5, 0.4)
s.air(0.35, 1.0, 700, 3200, (-0.5, 0.5), 0.8, peak=0.45)
s.pull(1.468, 0.75, [D3, A3], 1.0)
s.hit(1.468, 42, 1.25, 0.42)
s.air(1.47, 0.9, 4200, 600, (0.0, 0.0), 0.9, peak=0.06)
s.ground(1.75, 3.0, [D2, A2, E3, FS3, A3], (300, 1500), 1.25, attack=0.42, release=1.9)
s.hit(2.07, 55, 0.6, 0.3)
s.write(os.path.join(out, 'intro.wav'), 2.4, 0.7)

# 1. Five cards pass by and settle, are drawn into the bar, two words are typed, Return, done.
s = Track(7.0, 11)
s.ground(0.0, 5.3, [D2, A2], (240, 420), 0.7, attack=1.2, release=0.9)
for i, side in enumerate([-0.85, 0.85, -0.6, 0.6, 0.0]):
    at = 0.35 + 0.2 * i
    s.air(at - 0.05, 0.5, 800 + 130 * i, 2300, (side, side * 0.25), 0.55, peak=0.42)
    s.touch(at + 0.27, side * 0.35, 0.8)
s.air(2.4, 1.05, 3200, 420, (0.0, -0.15), 1.0, peak=0.6)
s.hit(3.3, 44, 0.75)
s.typing(3.6, 4.5, 13, -0.08)
s.key(4.8, 0.1, 1.15, 1.5)
s.hit(5.1, 46, 0.7, 0.4)
s.ground(4.95, 2.05, [D2, A2, E3, FS3, A3], (350, 1500), 1.15, attack=0.3, release=1.5)
s.write(os.path.join(out, 'scene1.wav'))

# 2. A wall of cards comes up; a word; the rest falls back and what matches comes forward.
s = Track(6.2, 12)
s.ground(0.0, 2.9, [D2, A2, B3 / 2], (240, 420), 0.75, attack=1.0, release=0.7)
s.air(0.1, 1.1, 500, 1600, (-0.6, 0.6), 0.6, peak=0.4)
s.typing(1.6, 2.3, 4, 0.0, 0.55)
s.pull(2.62, 0.5, [E3, B3], 0.7)
s.hit(2.62, 44, 0.95, 0.4)
s.air(2.55, 1.3, 3000, 600, (0.3, -0.3), 0.7, peak=0.12)
s.ground(2.5, 3.6, [D2, A2, E3, FS3, B3], (320, 1700), 1.3, attack=0.5, release=2.0)
s.write(os.path.join(out, 'scene2.wav'))

# 3. Three keys go down, the bar rises through them, a link is typed, done.
s = Track(6.7, 13)
s.ground(0.0, 5.0, [D2, A2], (240, 460), 0.7, attack=0.9, release=0.9)
for i in range(3):
    s.key(0.82 + 0.22 * i, -0.3 + 0.3 * i, 1.35, 1.8); s.hit(0.82 + 0.22 * i, 52, 0.28, 0.12)
s.air(1.7, 0.95, 420, 2800, (0.0, 0.0), 0.95, peak=0.55)
s.hit(2.22, 44, 0.85, 0.38)
s.typing(3.0, 4.1, 17, 0.0)
s.hit(4.7, 46, 0.7, 0.4)
s.ground(4.55, 2.15, [D2, A2, E3, FS3, A3], (350, 1500), 1.15, attack=0.3, release=1.6)
s.write(os.path.join(out, 'scene3.wav'))
# The app's copies are these, brought to -17 LUFS and encoded:
#   ffmpeg -i scene1.wav -af "volume=<gain>dB,alimiter=limit=0.85:level=0" -c:a aac -b:a 160k Resources/scene1.m4a
