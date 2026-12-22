import Accelerate
import AVFAudio
import Synchronization

final class DictationInputLevel: Sendable {
    private let history = Mutex<SIMD4<Float>>(.zero)

    var values: SIMD4<Float> { history.withLock { $0 } }

    func reset() { history.withLock { $0 = .zero } }

    func update(from buffer: AVAudioPCMBuffer) {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }

        let stride = buffer.stride
        var rms: Float = 0
        if let samples = buffer.floatChannelData?.pointee {
            vDSP_rmsqv(samples, vDSP_Stride(stride), &rms, vDSP_Length(count))
        } else if let samples = buffer.int16ChannelData?.pointee {
            rms = Self.integerRMS(samples, stride: stride, count: count)
        } else if let samples = buffer.int32ChannelData?.pointee {
            rms = Self.integerRMS(samples, stride: stride, count: count)
        }

        let decibels = 20 * log10(max(rms, 0.000_01))
        let noiseFloor: Float = -60
        let fullHeight: Float = -40
        let level = min(max((decibels - noiseFloor) / (fullHeight - noiseFloor), 0), 1)
        // The four bars display successive short windows of microphone input.
        history.withLock { samples in
            let previous = samples.w
            // Quick attack and a gentler release keep brief dips from making the bars jitter.
            let smoothing: Float = level > previous ? 0.8775 : 0.38
            let next = previous + (level - previous) * smoothing
            samples = SIMD4(samples.y, samples.z, previous, next)
        }
    }

    private static func integerRMS<Sample: FixedWidthInteger & SignedInteger>(
        _ samples: UnsafePointer<Sample>, stride: Int, count: Int
    ) -> Float {
        var squareSum = 0.0
        for index in 0..<count {
            let sample = Double(samples[index * stride]) / Double(Sample.max)
            squareSum += sample * sample
        }
        return Float(sqrt(squareSum / Double(count)))
    }
}
