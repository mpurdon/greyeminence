import Accelerate
import Foundation

/// Frame-level loudness and pitch from 16 kHz mono audio, on the CPU.
///
/// Plain signal processing, no model: normalised autocorrelation for pitch,
/// RMS for loudness. Cheap enough to run over an hour of speech in a few
/// seconds, and it leaves the Neural Engine alone. Pure, so it is tested
/// against synthetic tones.
enum ProsodyAnalyzer {

    static let sampleRate: Double = 16_000
    /// 40 ms: two periods of the lowest pitch looked for.
    static let frameLength = 640
    /// 20 ms between frames.
    static let hopLength = 320
    static var framesPerSecond: Double { sampleRate / Double(hopLength) }

    /// Speaking pitch range. Below 75 Hz is creak or hum; above 400 Hz is
    /// shouting or a harmonic.
    static let minPitchHz: Double = 75
    static let maxPitchHz: Double = 400
    static var minLag: Int { Int((sampleRate / maxPitchHz).rounded(.down)) }
    static var maxLag: Int { Int((sampleRate / minPitchHz).rounded(.up)) }

    /// Quieter than this is not speech worth measuring (dBFS).
    static let activityFloorDB: Float = -50
    /// Normalised autocorrelation a frame needs to count as voiced. Clean
    /// speech sits above 0.8; call audio, through codecs and noise
    /// suppression, lower.
    static let voicingThreshold: Float = 0.55

    struct Frame: Equatable, Sendable {
        /// RMS level in dBFS.
        let levelDB: Float
        /// Fundamental frequency in Hz, nil when unvoiced or too quiet.
        let pitchHz: Float?
    }

    /// Frames of `samples`, one every `hopLength`, each needing a full
    /// `frameLength + maxLag` of audio for the pitch search.
    static func frames(_ samples: ArraySlice<Float>) -> [Frame] {
        let span = frameLength + maxLag
        guard samples.count >= span else { return [] }
        let base = Array(samples)
        var out: [Frame] = []
        out.reserveCapacity((base.count - span) / hopLength + 1)
        var scratch = [Float](repeating: 0, count: span)
        var start = 0
        while start + span <= base.count {
            out.append(frame(base, at: start, scratch: &scratch))
            start += hopLength
        }
        return out
    }

    private static func frame(_ samples: [Float], at start: Int, scratch: inout [Float]) -> Frame {
        let span = frameLength + maxLag
        // DC removed over the span, so a hum offset doesn't read as voicing.
        var mean: Float = 0
        samples.withUnsafeBufferPointer { buffer in
            vDSP_meanv(buffer.baseAddress! + start, 1, &mean, vDSP_Length(span))
        }
        var negMean = -mean
        samples.withUnsafeBufferPointer { buffer in
            scratch.withUnsafeMutableBufferPointer { out in
                vDSP_vsadd(buffer.baseAddress! + start, 1, &negMean, out.baseAddress!, 1, vDSP_Length(span))
            }
        }

        var rms: Float = 0
        vDSP_rmsqv(scratch, 1, &rms, vDSP_Length(frameLength))
        let levelDB = 20 * log10(max(rms, 1e-7))
        guard levelDB > activityFloorDB else { return Frame(levelDB: levelDB, pitchHz: nil) }
        return Frame(levelDB: levelDB, pitchHz: pitch(scratch))
    }

    /// Pitch of the first `frameLength` samples of `x` (which holds
    /// `frameLength + maxLag`), or nil when the frame isn't voiced.
    static func pitch(_ x: [Float]) -> Float? {
        let n = frameLength
        let lags = maxLag + 1
        guard x.count >= n + maxLag else { return nil }

        // c[τ] = Σ x[p]·x[p+τ] for τ in 0...maxLag, in one call.
        var corr = [Float](repeating: 0, count: lags)
        x.withUnsafeBufferPointer { signal in
            corr.withUnsafeMutableBufferPointer { out in
                vDSP_conv(signal.baseAddress!, 1, signal.baseAddress!, 1, out.baseAddress!, 1, vDSP_Length(lags), vDSP_Length(n))
            }
        }

        // Energy of each shifted window, from a running sum of squares.
        var squares = [Float](repeating: 0, count: x.count)
        vDSP_vsq(x, 1, &squares, 1, vDSP_Length(x.count))
        var cumulative = [Float](repeating: 0, count: x.count + 1)
        for i in 0..<x.count { cumulative[i + 1] = cumulative[i] + squares[i] }
        let e0 = cumulative[n]
        guard e0 > 0 else { return nil }

        var normalised = [Float](repeating: 0, count: lags)
        for lag in minLag...maxLag {
            let eLag = cumulative[lag + n] - cumulative[lag]
            let denominator = (e0 * eLag).squareRoot()
            normalised[lag] = denominator > 0 ? corr[lag] / denominator : 0
        }

        var best = minLag
        for lag in minLag...maxLag where normalised[lag] > normalised[best] { best = lag }
        guard normalised[best] >= voicingThreshold else { return nil }

        // A period's multiples correlate nearly as well as the period, and
        // picking one halves the pitch. Take the shortest lag that is a
        // local peak and nearly as strong as the best.
        var chosen = best
        if best > minLag + 1 {
            for lag in (minLag + 1)..<best
            where normalised[lag] >= 0.85 * normalised[best]
                && normalised[lag] >= normalised[lag - 1]
                && normalised[lag] >= normalised[lag + 1] {
                chosen = lag
                break
            }
        }

        // Parabolic interpolation between neighbouring lags.
        var period = Float(chosen)
        if chosen > minLag, chosen < maxLag {
            let a = normalised[chosen - 1], b = normalised[chosen], c = normalised[chosen + 1]
            let curvature = a - 2 * b + c
            if curvature < 0 { period += 0.5 * (a - c) / curvature }
        }
        let hz = Float(sampleRate) / period
        guard hz >= Float(minPitchHz) * 0.95, hz <= Float(maxPitchHz) * 1.05 else { return nil }
        return hz
    }

    /// Semitones above 100 Hz: pitch on the scale people hear it.
    static func semitones(_ hz: Float) -> Float { 12 * log2(hz / 100) }
}
