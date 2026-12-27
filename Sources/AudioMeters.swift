import Cocoa
import ScreenCaptureKit
import AVFoundation
import Accelerate

// Observe the same stream that feeds the recorder, without opening another microphone.
@available(macOS 15.0, *)
final class AudioProbe: NSObject, SCStreamOutput {
    let queue = DispatchQueue(label: "Vellum.audio.levels")
    private let lock = NSLock()
    private var peaks = [Float](repeating: 0, count: 2)
    private var received = [false, false]

    func drain() -> ([Float], [Bool]) {
        lock.lock()
        defer { lock.unlock() }
        let result = (peaks, received)
        peaks = [0, 0]
        received = [false, false]
        return result
    }

    static func peak(_ sample: CMSampleBuffer) -> Float? {
        guard let desc = sample.formatDescription,
              let fmt = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
              fmt.mFormatID == kAudioFormatLinearPCM else { return nil }
        return try? sample.withAudioBufferList { buffers, _ -> Float? in
            var peak: Float = 0
            for b in buffers {
                guard let data = b.mData, b.mDataByteSize > 0 else { continue }
                let bytes = Int(b.mDataByteSize)
                if fmt.mFormatFlags & kAudioFormatFlagIsFloat != 0 && fmt.mBitsPerChannel == 32 {
                    var value: Float = 0
                    vDSP_maxmgv(data.assumingMemoryBound(to: Float.self), 1, &value, vDSP_Length(bytes / 4))
                    peak = max(peak, value)
                } else if fmt.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 && fmt.mBitsPerChannel == 16 {
                    for v in UnsafeBufferPointer(start: data.assumingMemoryBound(to: Int16.self), count: bytes / 2) {
                        peak = max(peak, abs(Float(v)) / 32768)
                    }
                } else { return nil }
            }
            return peak
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .microphone || type == .audio, let value = Self.peak(sample) else { return }
        let i = type == .microphone ? 0 : 1
        lock.lock()
        peaks[i] = max(peaks[i], value)
        received[i] = true
        lock.unlock()
    }
}
