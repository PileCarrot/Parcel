// Synthesizes Parcel's focus sounds, so the repo holds no third-party audio to license.
//   swiftc -O Tools/make_sounds.swift -o /tmp/make_sounds && /tmp/make_sounds /tmp/parcel-sounds
// Writes bamboo.wav, hearth.wav and calm.wav (seamless loops), focus-end.wav and chime-*.wav. Convert the end sounds with
//   afconvert -f caff -d ima4 x.wav App/Sounds/x.caf   (loops: afconvert -f m4af -d aac)
import Foundation

let rate = 44100.0

struct RNG {
    var s: UInt64
    mutating func next() -> Double {
        s ^= s << 13; s ^= s >> 7; s ^= s << 17
        return Double(s >> 11) / Double(1 << 53)
    }
    mutating func white() -> Double { next() * 2 - 1 }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
}

struct OnePole {
    let a: Double
    var y = 0.0
    init(_ cutoff: Double) { a = 1 - exp(-2 * .pi * cutoff / rate) }
    mutating func low(_ x: Double) -> Double { y += a * (x - y); return y }
    mutating func high(_ x: Double) -> Double { x - low(x) }
}

/// Chamberlin state-variable filter; band-pass output, cutoff may change per sample.
struct SVF {
    var low = 0.0, band = 0.0
    mutating func band(_ x: Double, cutoff: Double, q: Double) -> Double {
        let f = 2 * sin(.pi * min(cutoff, rate / 7) / rate)
        low += f * band
        let high = x - low - band / q
        band += f * high
        return band
    }
}

/// Small Freeverb-style room.
final class Reverb {
    var combs: [[Double]], ci: [Int], damp: [Double]
    var passes: [[Double]], pi: [Int]
    let feedback: Double, damping: Double
    init(spread: Int, feedback: Double = 0.84, damping: Double = 0.3) {
        combs = [1116, 1188, 1277, 1356, 1422, 1491].map { [Double](repeating: 0, count: $0 + spread) }
        ci = Array(repeating: 0, count: 6); damp = Array(repeating: 0, count: 6)
        passes = [556, 441, 341].map { [Double](repeating: 0, count: $0 + spread) }
        pi = Array(repeating: 0, count: 3)
        self.feedback = feedback; self.damping = damping
    }
    func process(_ input: Double) -> Double {
        let x = input * 0.05
        var out = 0.0
        for i in combs.indices {
            let y = combs[i][ci[i]]
            damp[i] = y * (1 - damping) + damp[i] * damping
            combs[i][ci[i]] = x + damp[i] * feedback
            ci[i] = (ci[i] + 1) % combs[i].count
            out += y
        }
        for i in passes.indices {
            let b = passes[i][pi[i]]
            passes[i][pi[i]] = out + b * 0.5
            pi[i] = (pi[i] + 1) % passes[i].count
            out = b - out
        }
        return out
    }
}

typealias Stereo = (l: [Double], r: [Double])

func rms(_ x: [Double]) -> Double { sqrt(x.reduce(0) { $0 + $1 * $1 } / Double(max(1, x.count))) }
func scaled(_ x: [Double], to target: Double) -> [Double] { let r = rms(x); return r > 0 ? x.map { $0 * target / r } : x }

/// Renders `pre + loop + fade` seconds, then folds the tail over the start: the result loops without a seam.
func loop(_ buffer: Stereo, pre: Double, seconds: Double, fade: Double) -> Stereo {
    let p = Int(pre * rate), n = Int(seconds * rate), f = Int(fade * rate)
    func fold(_ x: [Double]) -> [Double] {
        var out = Array(x[p..<(p + n)])
        for j in 0..<f {
            let w = Double(j) / Double(f) * .pi / 2
            out[j] = x[p + j] * sin(w) + x[p + n + j] * cos(w)
        }
        return out
    }
    return (fold(buffer.l), fold(buffer.r))
}

/// Overall loudness, with a soft limit on peaks.
func master(_ s: Stereo, rms target: Double) -> Stereo {
    let r = (rms(s.l) + rms(s.r)) / 2
    func shape(_ x: [Double]) -> [Double] { x.map { tanh($0 * target / r * 1.1) / 1.1 } }
    return (shape(s.l), shape(s.r))
}

/// Adds `voice` (mono, starting at loop time `at`) into a loop-periodic buffer that starts `pre` seconds early.
func place(_ voice: [Double], at: Double, pan: Double, into out: inout Stereo, pre: Double, period: Double) {
    let gl = sqrt(0.5 * (1 - pan)), gr = sqrt(0.5 * (1 + pan))
    for shift in [-period, 0, period] {
        let start = Int((at + shift + pre) * rate)
        for (i, v) in voice.enumerated() {
            let j = start + i
            guard j >= 0 else { continue }
            guard j < out.l.count else { break }
            out.l[j] += v * gl; out.r[j] += v * gr
        }
    }
}

/// Slow swells, 0–1, that repeat with the loop.
func swell(_ t: Double, period: Double, _ waves: [(Double, Double, Double)]) -> Double {
    let x = 2 * .pi * t / period
    return min(1, max(0, 0.45 + waves.reduce(0) { $0 + $1.1 * sin($1.0 * x + $1.2) }))
}

// MARK: 风吹竹林: only wind and leaves, quiet; gusts pass slowly from one side to the other.

func bamboo() -> Stereo {
    let L = 90.0, pre = 4.0, fade = 3.0
    let n = Int((pre + L + fade) * rate)
    var rng = RNG(s: 0x9E3779B97F4A7C15)
    var windL = [Double](repeating: 0, count: n), windR = windL, leavesL = windL, leavesR = windL
    var lp = (0..<4).map { _ in OnePole(260) }
    var hp = [OnePole(900), OnePole(900)], top = [OnePole(3200), OnePole(3200)], soft = [OnePole(3600), OnePole(3600)]
    var flutter = [0.5, 0.5], target = [0.5, 0.5], next = [0, 0]
    for i in 0..<n {
        let t = Double(i) / rate - pre
        // The right side hears each gust a moment later.
        let gl = swell(t, period: L, [(3, 0.2, 0.7), (5, 0.16, 2.1), (8, 0.08, 4)])
        let gr = swell(t - 1.3, period: L, [(3, 0.2, 0.7), (5, 0.16, 2.1), (8, 0.08, 4)])
        let shared = rng.white()
        windL[i] = lp[1].low(lp[0].low(0.6 * shared + 0.4 * rng.white())) * (0.4 + 0.6 * gl)
        windR[i] = lp[3].low(lp[2].low(0.6 * shared + 0.4 * rng.white())) * (0.4 + 0.6 * gr)
        for side in 0..<2 {
            // Leaves rustle: noise whose loudness trembles, much more in a gust.
            if i >= next[side] { target[side] = rng.range(0.45, 1); next[side] = i + Int(rng.range(0.08, 0.25) * rate) }
            flutter[side] += (target[side] - flutter[side]) * 0.0004
            let g = side == 0 ? gl : gr
            let v = soft[side].low(top[side].low(hp[side].high(rng.white() * (0.08 + 0.92 * g * g) * flutter[side])))
            if side == 0 { leavesL[i] = v } else { leavesR[i] = v }
        }
    }
    var mix: Stereo = (scaled(windL, to: 0.06), scaled(windR, to: 0.06))
    let l = scaled(leavesL, to: 0.05), r = scaled(leavesR, to: 0.05)
    let rl = Reverb(spread: 0), rr = Reverb(spread: 23)
    for i in 0..<n {
        mix.l[i] += l[i] + rl.process(l[i]) * 0.5
        mix.r[i] += r[i] + rr.process(r[i]) * 0.5
    }
    return master(loop(mix, pre: pre, seconds: L, fade: fade), rms: 0.06)
}

// MARK: 雪夜炉火: a fire close by, crackling now and then, and snow wind muffled behind a window.

func hearth() -> Stereo {
    let L = 90.0, pre = 4.0, fade = 3.0
    let n = Int((pre + L + fade) * rate)
    var rng = RNG(s: 0xD1B54A32D192ED03)
    var wind = [Double](repeating: 0, count: n), flameL = wind, flameR = wind
    var howl = SVF(), muffle = OnePole(500)
    var body = (0..<4).map { _ in OnePole(170) }, air = [OnePole(700), OnePole(700)]
    var lick = 0.6, lickTarget = 0.6, nextLick = 0
    for i in 0..<n {
        let t = Double(i) / rate - pre
        let g = swell(t, period: L, [(2, 0.2, 1.1), (5, 0.15, 3.0), (9, 0.08, 0.4)])
        wind[i] = muffle.low(howl.band(rng.white(), cutoff: 260 + 240 * g, q: 2.2)) * (0.15 + 0.85 * g)
        // Flames: low noise that licks up and down a few times a second.
        if i >= nextLick { lickTarget = rng.range(0.35, 1); nextLick = i + Int(rng.range(0.06, 0.3) * rate) }
        lick += (lickTarget - lick) * 0.0005
        let nl = rng.white(), nr = rng.white()
        flameL[i] = (body[1].low(body[0].low(nl)) + 0.05 * air[0].low(nl)) * lick
        flameR[i] = (body[3].low(body[2].low(nr)) + 0.05 * air[1].low(nr)) * lick
    }
    var crackle: Stereo = ([Double](repeating: 0, count: n), [Double](repeating: 0, count: n))
    var t = 0.2
    while t < L {
        // Mostly tiny ticks in little runs; a woody pop every so often.
        let pop = rng.next() < 0.10
        for k in 0..<(pop ? 1 : Int(rng.range(1, 5.99))) {
            let f = pop ? rng.range(500, 1100) : rng.range(1400, 3800)
            let decay = pop ? rng.range(0.010, 0.022) : rng.range(0.0015, 0.005)
            let amp = pop ? rng.range(0.5, 0.9) : 0.6 * pow(rng.next(), 2) + 0.06
            var tone = SVF()
            let voice = (0..<Int(decay * 9 * rate)).map { i -> Double in
                let s = Double(i) / rate
                return amp * min(1, s / 0.0004) * exp(-s / decay) * tone.band(rng.white(), cutoff: f, q: 1.8)
            }
            place(voice, at: t + Double(k) * rng.range(0.02, 0.09), pan: rng.range(-0.45, 0.45), into: &crackle, pre: pre, period: L)
        }
        t += -log(max(1e-6, rng.next())) * 0.33 + 0.03
    }
    let w = scaled(wind, to: 0.022), fl = scaled(flameL, to: 0.055), fr = scaled(flameR, to: 0.055)
    let peak = max(crackle.l.map(abs).max() ?? 1, crackle.r.map(abs).max() ?? 1)
    var mix: Stereo = (w, w)
    let rl = Reverb(spread: 0, feedback: 0.7, damping: 0.5), rr = Reverb(spread: 23, feedback: 0.7, damping: 0.5)
    for i in 0..<n {
        let cl = crackle.l[i] / peak * 0.42, cr = crackle.r[i] / peak * 0.42
        mix.l[i] += fl[i] + cl + rl.process(cl) * 0.4
        mix.r[i] += fr[i] + cr + rr.process(cr) * 0.4
    }
    return master(loop(mix, pre: pre, seconds: L, fade: fade), rms: 0.07)
}

// MARK: 轻音乐: a slow pad in D, soft plucked notes over it.

func midi(_ m: Double) -> Double { 440 * pow(2, (m - 69) / 12) }

func calm() -> Stereo {
    let L = 96.0, pre = 4.0, fade = 4.0, bar = 8.0
    let n = Int((pre + L + fade) * rate)
    var rng = RNG(s: 0xD1B54A32D192ED03)
    let chords: [[Double]] = [[50, 57, 61, 64, 66], [47, 54, 57, 62, 64], [43, 50, 54, 57, 59], [45, 52, 59, 61, 64]]
        .map { $0.map(midi) }

    var pad: Stereo = ([Double](repeating: 0, count: n), [Double](repeating: 0, count: n))
    var tone = [OnePole(1600), OnePole(1600)]
    func smooth(_ x: Double) -> Double { let c = min(1, max(0, x)); return c * c * (3 - 2 * c) }
    for i in 0..<n {
        let t = Double(i) / rate - pre
        let slot = Int(floor(t / bar))
        var l = 0.0, r = 0.0
        for k in (slot - 1)...(slot + 1) {
            let local = t - Double(k) * bar
            let env = smooth((local + 1) / 3.5) * (1 - smooth((local - bar + 0.5) / 3))
            guard env > 0 else { continue }
            for f in chords[((k % 4) + 4) % 4] {
                for (detune, side) in [(0.9985, 0), (1.0015, 1)] {
                    let x = 2 * .pi * f * detune * t
                    let v = env * (sin(x) + 0.3 * sin(2 * x) + 0.1 * sin(3 * x))
                    if side == 0 { l += v } else { r += v }
                }
            }
        }
        pad.l[i] = tone[0].low(l); pad.r[i] = tone[1].low(r)
    }

    var plucks: Stereo = ([Double](repeating: 0, count: n), [Double](repeating: 0, count: n))
    let scale = [62.0, 64, 66, 69, 71, 74, 76, 78, 81].map(midi)
    var note = 4
    var beat = 0.0
    while beat < L {
        let rest = Int(beat / bar) % 4 == 3 && rng.next() < 0.5
        if !rest, rng.next() < 0.55 {
            note = min(scale.count - 1, max(0, note + [-2, -1, -1, 1, 1, 2][Int(rng.next() * 5.99)]))
            let f = scale[note], velocity = rng.range(0.35, 0.8)
            let voice = (0..<Int(3 * rate)).map { i -> Double in
                let s = Double(i) / rate
                var v = 0.0
                for (ratio, gain, decay) in [(1.0, 1.0, 1.6), (2.01, 0.25, 0.6), (5.43, 0.08, 0.15)] {
                    v += gain * exp(-s / decay) * sin(2 * .pi * f * ratio * s)
                }
                return velocity * min(1, s / 0.003) * v
            }
            let at = beat + (rng.next() < 0.2 ? 0.5 : 0) + rng.range(0, 0.02)
            place(voice, at: at, pan: rng.range(-0.4, 0.4), into: &plucks, pre: pre, period: L)
        }
        beat += 1
    }

    let padL = scaled(pad.l, to: 0.08), padR = scaled(pad.r, to: 0.08)
    let plL = scaled(plucks.l, to: 0.05), plR = scaled(plucks.r, to: 0.05)
    let rl = Reverb(spread: 0, feedback: 0.88), rr = Reverb(spread: 23, feedback: 0.88)
    var mix: Stereo = ([Double](repeating: 0, count: n), [Double](repeating: 0, count: n))
    for i in 0..<n {
        let wl = rl.process(plL[i] + padL[i] * 0.3), wr = rr.process(plR[i] + padR[i] * 0.3)
        mix.l[i] = padL[i] + plL[i] + wl * 0.7
        mix.r[i] = padR[i] + plR[i] + wr * 0.7
    }
    return master(loop(mix, pre: pre, seconds: L, fade: fade), rms: 0.1)
}

// MARK: Focus end: two soft strikes of a small bowl.

func focusEnd() -> [Double] {
    let n = Int(4 * rate)
    var dry = [Double](repeating: 0, count: n)
    for (at, f, gain) in [(0.0, midi(76), 1.0), (0.45, midi(83), 0.8)] {
        let start = Int(at * rate)
        for i in 0..<(n - start) {
            let s = Double(i) / rate
            var v = 0.0
            for (ratio, g, decay) in [(1.0, 1.0, 2.2), (1.0018, 0.5, 2.2), (2.76, 0.35, 1.0), (5.4, 0.12, 0.4)] {
                v += g * exp(-s / decay) * sin(2 * .pi * f * ratio * s)
            }
            dry[start + i] += gain * min(1, s / 0.006) * v
        }
    }
    let room = Reverb(spread: 0)
    var out = dry.map { $0 + room.process($0) * 0.6 }
    let fadeStart = n - Int(0.6 * rate)
    for i in fadeStart..<n { out[i] *= Double(n - i) / Double(n - fadeStart) }
    let peak = out.map(abs).max() ?? 1
    return out.map { $0 / peak * 0.6 }
}

// MARK: Chimes for the end of a focus session, picked in Settings.

/// Mixes struck notes `(time, frequency, gain)` with the given partials `(ratio, gain, decay)` into `seconds` of mono.
func strikes(_ notes: [(Double, Double, Double)], partials: [(Double, Double, Double)], seconds: Double,
             attack: Double = 0.002, room: Double = 0.5) -> [Double] {
    let n = Int(seconds * rate)
    var dry = [Double](repeating: 0, count: n)
    for (at, f, gain) in notes {
        let start = Int(at * rate)
        for i in 0..<(n - start) {
            let s = Double(i) / rate
            var v = 0.0
            for (ratio, g, decay) in partials { v += g * exp(-s / decay) * sin(2 * .pi * f * ratio * s) }
            dry[start + i] += gain * min(1, s / attack) * v
        }
    }
    let reverb = Reverb(spread: 0)
    var out = dry.map { $0 + reverb.process($0) * room }
    let fadeStart = n - Int(0.5 * rate)
    for i in fadeStart..<n { out[i] *= Double(n - i) / Double(n - fadeStart) }
    let peak = out.map(abs).max() ?? 1
    return out.map { $0 / peak * 0.6 }
}

/// 当当当当: four bright bells going up, the last one left to ring.
func chimeBells() -> [Double] {
    strikes([(0, midi(84), 0.8), (0.2, midi(88), 0.8), (0.4, midi(91), 0.85), (0.6, midi(96), 1)],
            partials: [(1, 1, 1.1), (2.76, 0.3, 0.35), (5.4, 0.1, 0.12)], seconds: 3)
}

/// 风铃: a few metal tubes touched by the wind, in a pentatonic scale.
func chimeWind() -> [Double] {
    var rng = RNG(s: 0xA0761D6478BD642F)
    let scale = [79.0, 81, 84, 86, 88, 91].map(midi)
    var notes: [(Double, Double, Double)] = []
    var t = 0.0
    for _ in 0..<7 {
        notes.append((t, scale[Int(rng.next() * 5.99)], rng.range(0.5, 1)))
        t += rng.range(0.12, 0.35)
    }
    return strikes(notes, partials: [(1, 1, 1.8), (2.76, 0.4, 0.9), (5.4, 0.18, 0.35), (8.93, 0.06, 0.15)],
                   seconds: 4, room: 0.7)
}

/// 木琴: a quick wooden do-mi-sol-do.
func chimeMarimba() -> [Double] {
    strikes([(0, midi(72), 0.9), (0.13, midi(76), 0.9), (0.26, midi(79), 0.95), (0.39, midi(84), 1)],
            partials: [(1, 1, 0.45), (3.93, 0.25, 0.08), (9.2, 0.05, 0.03)], seconds: 2.2, attack: 0.001, room: 0.3)
}

/// 欢快: a quick run up on marimba, then a bright chord with bells on top, for a finished pomodoro.
func chimeCheer() -> [Double] {
    let run = strikes([(0, midi(67), 0.8), (0.1, midi(72), 0.85), (0.2, midi(76), 0.9), (0.3, midi(79), 0.95),
                       (0.45, midi(72), 0.8), (0.45, midi(76), 0.8), (0.45, midi(79), 0.8), (0.45, midi(84), 1)],
                      partials: [(1, 1, 0.5), (3.93, 0.25, 0.08), (9.2, 0.05, 0.03)], seconds: 2.4, attack: 0.001, room: 0.3)
    let sparkle = strikes([(0.45, midi(91), 0.9), (0.57, midi(96), 1), (0.69, midi(100), 0.8)],
                          partials: [(1, 1, 0.9), (2.76, 0.3, 0.3), (5.4, 0.1, 0.1)], seconds: 2.4, room: 0.5)
    let mixed = zip(run, sparkle).map { $0 + 0.45 * $1 }
    let peak = mixed.map(abs).max() ?? 1
    return mixed.map { $0 / peak * 0.6 }
}

/// One soft marimba note for ticking off a 启动清单 item; the app raises its pitch item by item.
func tick() -> [Double] {
    let note = strikes([(0, midi(76), 1)], partials: [(1, 1, 0.35), (3.93, 0.3, 0.06), (9.2, 0.06, 0.02)],
                       seconds: 0.7, attack: 0.001, room: 0.2)
    let peak = note.map(abs).max() ?? 1
    return note.map { $0 / peak * 0.55 }
}

/// An alarm-clock ring: two bursts of quick bright beeps, about a second and a half.
func alarm() -> [Double] {
    let n = Int(1.5 * rate)
    var out = [Double](repeating: 0, count: n)
    let beep = 0.07, gap = 0.05
    for burst in 0..<2 {
        for k in 0..<4 {
            let start = Double(burst) * 0.75 + Double(k) * (beep + gap)
            let a = Int(start * rate), b = min(n, Int((start + beep) * rate))
            for i in a..<b {
                let t = Double(i - a) / rate
                let env = min(1, t / 0.004) * min(1, (beep - t) / 0.01)
                let f = 2093.0
                out[i] += env * (sin(2 * .pi * f * t) + 0.35 * sin(2 * .pi * 2 * f * t) + 0.15 * sin(2 * .pi * 3 * f * t))
            }
        }
    }
    let peak = out.map(abs).max() ?? 1
    return out.map { $0 / peak * 0.5 }
}

func writeWAV(_ channels: [[Double]], to url: URL) throws {
    let frames = channels[0].count, count = channels.count
    var data = Data()
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + frames * count * 2))
    data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(count))
    put(UInt32(rate)); put(UInt32(Int(rate) * count * 2)); put(UInt16(count * 2)); put(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); put(UInt32(frames * count * 2))
    for i in 0..<frames {
        for c in channels { put(Int16(max(-1, min(1, c[i])) * 32767)) }
    }
    try data.write(to: url)
}

let dir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let b = bamboo()
try writeWAV([b.l, b.r], to: dir.appendingPathComponent("bamboo.wav"))
let h = hearth()
try writeWAV([h.l, h.r], to: dir.appendingPathComponent("hearth.wav"))
let c = calm()
try writeWAV([c.l, c.r], to: dir.appendingPathComponent("calm.wav"))
try writeWAV([focusEnd()], to: dir.appendingPathComponent("focus-end.wav"))
try writeWAV([chimeBells()], to: dir.appendingPathComponent("chime-bells.wav"))
try writeWAV([chimeWind()], to: dir.appendingPathComponent("chime-wind.wav"))
try writeWAV([chimeMarimba()], to: dir.appendingPathComponent("chime-marimba.wav"))
try writeWAV([chimeCheer()], to: dir.appendingPathComponent("chime-cheer.wav"))
try writeWAV([tick()], to: dir.appendingPathComponent("tick.wav"))
try writeWAV([alarm()], to: dir.appendingPathComponent("alarm.wav"))
print("Wrote bamboo.wav, hearth.wav, calm.wav, focus-end.wav and the chime-*.wav files to \(dir.path)")
