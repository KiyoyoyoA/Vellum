import AVFoundation

// swiftc Sources/AudioMeters.swift Tests/AudioProbeCheck.swift -o /tmp/probe-check
// Pass a silent file followed by one with an audible track.
@main
struct ProbeCheck {
    static func main() async throws {
        guard #available(macOS 15, *) else { return }
        precondition(CommandLine.arguments.count == 3)
        for (index, path) in CommandLine.arguments.dropFirst().enumerated() {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            let track = try await asset.loadTracks(withMediaType: .audio).first!
            for bits in [16, 32] {
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: bits,
                    AVLinearPCMIsFloatKey: bits == 32, AVLinearPCMIsNonInterleaved: bits == 32
                ])
                reader.add(output)
                precondition(reader.startReading())
                var peak: Float = 0
                while let sample = output.copyNextSampleBuffer() {
                    peak = max(peak, AudioProbe.peak(sample)!)
                }
                precondition(reader.status == .completed)
                print(bits, peak)
                precondition(index == 0 ? peak < 0.0001 : peak > 0.01)
            }
        }
    }
}
