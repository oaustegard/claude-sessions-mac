import AVFoundation
import Foundation
import SessionsCore

/// Why a sound did not play. The raw values are the codes PopupModel.soundNotice reads.
public enum SoundFailure: String, Equatable {
    /// The audio output did not start, or stopped and did not come back.
    case output
    /// A custom file is missing or will not decode.
    case file
    /// Anything else, such as an id that is not in the catalog.
    case other
}

/// The outcome of `SoundPlayer.play` and `preview`.
public enum PlayResult: Equatable {
    case ok
    case failed(SoundFailure, String)

    /// The code to pass to PopupModel.soundNotice, or nil when the sound played.
    public var code: String? {
        if case .failed(let f, _) = self { return f.rawValue }
        return nil
    }
}

/// Plays alert sounds, ported from player.js and renderer/sound-engine.js.
///
/// Built-in sounds (`synth:<name>`) are rendered by SynthEngine once, cached as
/// PCM buffers, and played through one AVAudioPlayerNode. Custom files
/// (`custom:<file>`) play through AVAudioPlayer, cut to 2.5 s with a short fade
/// as the JS does. A new play or preview cuts off whatever is sounding.
///
/// Not thread-safe: call from the main thread.
public final class SoundPlayer {
    /// Built-in sounds are at most this long before the JS cuts them. Files only.
    static let fileMaxSeconds: Double = 2.5
    static let fileFadeSeconds: Double = 0.15
    /// Silence before the first sound, as the JS engine leaves.
    static let leadSeconds: Double = 0.03

    private let sampleRate = SynthEngine.defaultSampleRate
    private let format: AVAudioFormat
    private let fileFor: (String) -> URL?
    private var engine: AVAudioEngine
    private var node: AVAudioPlayerNode
    private var synthBuffers: [String: AVAudioPCMBuffer] = [:]
    private var filePlayer: AVAudioPlayer?
    /// Bumped on every play or stop, so pending file repeats and fades stop.
    private var generation = 0

    /// - Parameter fileFor: the file behind a `custom:` id, or nil when there is none.
    public init(fileFor: @escaping (String) -> URL?) {
        self.fileFor = fileFor
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let graph = SoundPlayer.makeEngine(format: format)
        engine = graph.engine
        node = graph.node
    }

    /// Plays a sound once, or twice for "needs" (so the two alerts are told apart),
    /// as Sounds.playPattern gives them.
    @discardableResult
    public func play(soundId: String, volume: Double, kind: String = "done") -> PlayResult {
        let pattern = Sounds.playPattern(kind: kind)
        return start(soundId: soundId, volume: volume, repeats: pattern.repeats, gap: pattern.gap)
    }

    /// Plays a sound once with no gap, cutting off whatever is sounding.
    @discardableResult
    public func preview(soundId: String, volume: Double) -> PlayResult {
        start(soundId: soundId, volume: volume, repeats: 1, gap: 0)
    }

    /// Stops whatever is sounding.
    public func stop() {
        generation += 1
        node.stop()
        filePlayer?.stop()
        filePlayer = nil
    }

    // MARK: - dispatch

    private func start(soundId: String, volume: Double, repeats: Int, gap: Double) -> PlayResult {
        stop()
        let v = SoundPlayer.clampVolume(volume)
        if soundId.hasPrefix("synth:") {
            return playSynth(soundId, volume: v, repeats: repeats, gap: gap)
        }
        if soundId.hasPrefix("custom:") {
            guard let url = fileFor(soundId), FileManager.default.fileExists(atPath: url.path) else {
                return .failed(.file, "not in the sound catalog: \(soundId)")
            }
            return playFile(url, volume: v, repeats: repeats, gap: gap, generation: generation)
        }
        return .failed(.other, "no sound \(soundId)")
    }

    // MARK: - built-in sounds

    private func playSynth(_ id: String, volume: Double, repeats: Int, gap: Double) -> PlayResult {
        guard let buffer = synthBuffer(id) else {
            return .failed(.other, "no built-in sound \(id)")
        }
        do {
            try ensureRunning()
        } catch {
            return .failed(.output, "could not start the audio output: \(error)")
        }
        node.volume = Float(volume)
        node.scheduleBuffer(silence(seconds: SoundPlayer.leadSeconds), completionHandler: nil)
        for i in 0..<max(1, repeats) {
            node.scheduleBuffer(buffer, completionHandler: nil)
            if i < repeats - 1 && gap > 0 {
                node.scheduleBuffer(silence(seconds: gap), completionHandler: nil)
            }
        }
        node.play()
        return .ok
    }

    /// The rendered sound, cached. SynthEngine renders at full level; the node's
    /// volume sets the level, as the JS master gain does.
    private func synthBuffer(_ id: String) -> AVAudioPCMBuffer? {
        if let cached = synthBuffers[id] { return cached }
        guard let samples = SynthEngine.samples(forId: id, sampleRate: sampleRate, volume: 1) else { return nil }
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buf.frameLength = AVAudioFrameCount(samples.count)
        let dst = buf.floatChannelData![0]
        for (i, s) in samples.enumerated() { dst[i] = s }
        synthBuffers[id] = buf
        return buf
    }

    private func silence(seconds: Double) -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount((seconds * sampleRate).rounded(.up))
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buf.frameLength = frames
        let dst = buf.floatChannelData![0]
        for i in 0..<Int(frames) { dst[i] = 0 }
        return buf
    }

    /// Starts the output if it is not running. If it will not start, the graph is
    /// rebuilt once (the output device may have changed) and tried again.
    private func ensureRunning() throws {
        if engine.isRunning { return }
        do {
            try engine.start()
        } catch {
            let rebuilt = SoundPlayer.makeEngine(format: format)
            engine = rebuilt.engine
            node = rebuilt.node
            try engine.start()
        }
        node.play()
    }

    private static func makeEngine(format: AVAudioFormat) -> (engine: AVAudioEngine, node: AVAudioPlayerNode) {
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        return (engine, node)
    }

    // MARK: - custom files

    private func playFile(_ url: URL, volume: Double, repeats: Int, gap: Double, generation gen: Int) -> PlayResult {
        let player: AVAudioPlayer
        do {
            player = try AVAudioPlayer(contentsOf: url)
        } catch {
            return .failed(.file, "could not load \(url.lastPathComponent): \(error.localizedDescription)")
        }
        player.volume = Float(volume)
        player.prepareToPlay()
        guard player.play() else {
            return .failed(.output, "could not start the audio output")
        }
        filePlayer = player
        scheduleFileCut(player, generation: gen)
        if repeats > 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + min(player.duration, SoundPlayer.fileMaxSeconds) + gap) { [weak self] in
                guard let self = self, self.generation == gen else { return }
                _ = self.playFile(url, volume: volume, repeats: repeats - 1, gap: gap, generation: gen)
            }
        }
        return .ok
    }

    /// Long files are cut at fileMaxSeconds with a short fade, as playBuffer does.
    private func scheduleFileCut(_ player: AVAudioPlayer, generation gen: Int) {
        guard player.duration > SoundPlayer.fileMaxSeconds else { return }
        let fadeAt = SoundPlayer.fileMaxSeconds - SoundPlayer.fileFadeSeconds
        DispatchQueue.main.asyncAfter(deadline: .now() + fadeAt) { [weak self] in
            guard let self = self, self.generation == gen else { return }
            player.setVolume(0, fadeDuration: SoundPlayer.fileFadeSeconds)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + SoundPlayer.fileMaxSeconds) { [weak self] in
            guard let self = self, self.generation == gen else { return }
            player.stop()
        }
    }

    // MARK: - helpers

    /// Clamps to 0...1; a non-finite level falls back to the JS default.
    static func clampVolume(_ v: Double) -> Double {
        guard v.isFinite else { return SynthEngine.defaultVolume }
        return min(1, max(0, v))
    }
}
