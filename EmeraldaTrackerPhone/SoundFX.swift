import AVFoundation
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// Small UI sounds, synthesized once at launch so the app ships no audio files.
/// Every sound is short and quiet; Settings has an on/off switch and a volume.
/// Safe to call from anywhere: playback happens on its own queue.
@Observable
final class SoundFX: @unchecked Sendable {
    static let shared = SoundFX()

    enum Effect: String, CaseIterable, Sendable {
        case tap        // any quiet button
        case press      // a prominent button
        case select     // sidebar, tabs, pills
        case toggle     // switches and segmented choices
        case coin       // a card added to the collection
        case sale       // a sale recorded
        case success    // something finished well
        case notify     // a plain banner
        case error      // something went wrong
        case whoosh     // a panel opens or closes
        case refresh    // prices refreshed
        case pop        // a search result arrives
    }

    private enum Keys {
        static let enabled = "PokemonTracker.soundEnabled"
        static let volume = "PokemonTracker.soundVolume"
    }

    private(set) var enabled: Bool
    private(set) var volume: Double

    @ObservationIgnored private let queue = DispatchQueue(label: "PokemonTracker.SoundFX", qos: .userInteractive)
    @ObservationIgnored private let sampleRate = 44_100.0
    @ObservationIgnored private let headless: Bool
    // Everything below is only touched on `queue`.
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var players: [AVAudioPlayerNode] = []
    @ObservationIgnored private var next = 0
    @ObservationIgnored private var buffers: [Effect: AVAudioPCMBuffer] = [:]
    @ObservationIgnored private var lastPlayed: [Effect: TimeInterval] = [:]
    @ObservationIgnored private var failed = false
    @ObservationIgnored private var currentVolume: Float = 0.55

    private init() {
        let defaults = UserDefaults.standard
        let storedEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        let storedVolume = defaults.object(forKey: Keys.volume) as? Double ?? 0.55
        enabled = storedEnabled
        volume = storedVolume
        currentVolume = Float(storedVolume)
        headless = CommandLine.arguments.contains { $0.hasPrefix("--") }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: Keys.enabled)
        if value { preview(.toggle) }
    }

    func setVolume(_ value: Double) {
        let clamped = min(1, max(0, value))
        volume = clamped
        UserDefaults.standard.set(clamped, forKey: Keys.volume)
        queue.async {
            self.currentVolume = Float(clamped)
            self.engine?.mainMixerNode.outputVolume = Float(clamped)
        }
    }

    func play(_ effect: Effect) {
        guard enabled, !headless else { return }
        #if os(iOS)
        Haptics.play(effect)
        #endif
        guard volume > 0.001 else { return }
        queue.async { self.render(effect, force: false) }
    }

    /// Plays the sound for a preview in Settings, even right after another one.
    func preview(_ effect: Effect) {
        guard !headless else { return }
        queue.async { self.render(effect, force: true) }
    }

    private func render(_ effect: Effect, force: Bool) {
        guard !failed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !force, let last = lastPlayed[effect], now - last < 0.045 { return }
        lastPlayed[effect] = now
        guard let engine = prepared(), let buffer = buffer(for: effect) else { return }
        if !engine.isRunning {
            do { try engine.start() } catch { return }
        }
        let player = players[next]
        next = (next + 1) % players.count
        player.stop()
        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        player.play()
    }

    private func prepared() -> AVAudioEngine? {
        if let engine { return engine }
        #if os(iOS)
        // Mix with music and respect the silent switch.
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let engine = AVAudioEngine()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            failed = true
            return nil
        }
        for _ in 0..<8 {
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            players.append(player)
        }
        engine.mainMixerNode.outputVolume = currentVolume
        do {
            try engine.start()
        } catch {
            failed = true
            return nil
        }
        self.engine = engine
        return engine
    }

    private func buffer(for effect: Effect) -> AVAudioPCMBuffer? {
        if let cached = buffers[effect] { return cached }
        let samples = Synth.render(effect, sampleRate: sampleRate)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (index, sample) in samples.enumerated() {
            channel[index] = sample
        }
        buffers[effect] = buffer
        return buffer
    }
}

/// Tiny additive synth: sine partials with exponential decay, a little noise, and soft clipping.
private enum Synth {
    struct Note {
        var start: Double       // seconds
        var frequency: Double   // Hz
        var length: Double      // seconds
        var gain: Double
        var decay: Double       // larger = shorter tail
        var glide: Double = 0   // Hz per second
        var bell = false        // add inharmonic partials
    }

    static func render(_ effect: SoundFX.Effect, sampleRate: Double) -> [Float] {
        var notes: [Note] = []
        var noise: (start: Double, length: Double, gain: Double, bright: Double)?
        switch effect {
        case .tap:
            notes = [Note(start: 0, frequency: 1850, length: 0.05, gain: 0.16, decay: 70)]
        case .press:
            notes = [
                Note(start: 0, frequency: 740, length: 0.08, gain: 0.18, decay: 45),
                Note(start: 0, frequency: 1480, length: 0.06, gain: 0.07, decay: 60)
            ]
        case .select:
            notes = [Note(start: 0, frequency: 1320, length: 0.07, gain: 0.13, decay: 50, glide: 900)]
        case .toggle:
            notes = [
                Note(start: 0, frequency: 880, length: 0.05, gain: 0.12, decay: 60),
                Note(start: 0.045, frequency: 1175, length: 0.07, gain: 0.12, decay: 50)
            ]
        case .coin:
            notes = [
                Note(start: 0, frequency: 987.8, length: 0.08, gain: 0.20, decay: 30, bell: true),
                Note(start: 0.075, frequency: 1318.5, length: 0.38, gain: 0.22, decay: 9, bell: true)
            ]
        case .sale:
            noise = (0, 0.05, 0.10, 0.85)
            notes = [
                Note(start: 0.03, frequency: 1567.98, length: 0.5, gain: 0.18, decay: 8, bell: true),
                Note(start: 0.03, frequency: 2093.0, length: 0.45, gain: 0.12, decay: 9, bell: true),
                Note(start: 0.11, frequency: 2637.0, length: 0.4, gain: 0.08, decay: 10, bell: true)
            ]
        case .success:
            notes = [
                Note(start: 0, frequency: 1046.5, length: 0.25, gain: 0.15, decay: 14, bell: true),
                Note(start: 0.07, frequency: 1318.5, length: 0.25, gain: 0.15, decay: 14, bell: true),
                Note(start: 0.14, frequency: 1568.0, length: 0.42, gain: 0.16, decay: 9, bell: true)
            ]
        case .notify:
            notes = [
                Note(start: 0, frequency: 1174.7, length: 0.18, gain: 0.12, decay: 18, bell: true),
                Note(start: 0.06, frequency: 1568.0, length: 0.26, gain: 0.11, decay: 14, bell: true)
            ]
        case .error:
            notes = [
                Note(start: 0, frequency: 392, length: 0.14, gain: 0.18, decay: 18),
                Note(start: 0.11, frequency: 311.1, length: 0.24, gain: 0.18, decay: 12)
            ]
        case .whoosh:
            noise = (0, 0.2, 0.07, 0.25)
            notes = [Note(start: 0, frequency: 240, length: 0.18, gain: 0.05, decay: 16, glide: 900)]
        case .refresh:
            notes = [
                Note(start: 0, frequency: 660, length: 0.3, gain: 0.10, decay: 10, glide: 1400),
                Note(start: 0.12, frequency: 1760, length: 0.3, gain: 0.10, decay: 12, bell: true)
            ]
        case .pop:
            notes = [Note(start: 0, frequency: 520, length: 0.07, gain: 0.14, decay: 40, glide: 2600)]
        }

        let total = max(notes.map { $0.start + $0.length }.max() ?? 0, noise.map { $0.start + $0.length } ?? 0) + 0.02
        let count = Int(total * sampleRate)
        var output = [Float](repeating: 0, count: count)
        let twoPi = 2.0 * Double.pi

        for note in notes {
            let first = Int(note.start * sampleRate)
            let length = Int(note.length * sampleRate)
            var phase = 0.0
            var phase2 = 0.0
            var phase3 = 0.0
            for offset in 0..<length {
                let index = first + offset
                guard index < count else { break }
                let t = Double(offset) / sampleRate
                let attack = min(1, t / 0.004)
                let release = min(1, Double(length - offset) / (0.01 * sampleRate))
                let envelope = attack * release * exp(-note.decay * t)
                let frequency = note.frequency + note.glide * t
                phase += twoPi * frequency / sampleRate
                var value = sin(phase)
                if note.bell {
                    phase2 += twoPi * frequency * 2.756 / sampleRate
                    phase3 += twoPi * frequency * 5.404 / sampleRate
                    value += 0.28 * sin(phase2) * exp(-note.decay * 2 * t) + 0.12 * sin(phase3) * exp(-note.decay * 3 * t)
                }
                output[index] += Float(value * envelope * note.gain)
            }
        }

        if let noise {
            var state: UInt32 = 0x9E3779B9
            var low = 0.0
            let first = Int(noise.start * sampleRate)
            let length = Int(noise.length * sampleRate)
            for offset in 0..<length {
                let index = first + offset
                guard index < count else { break }
                state ^= state << 13
                state ^= state >> 17
                state ^= state << 5
                let white = Double(state) / Double(UInt32.max) * 2 - 1
                low += (white - low) * noise.bright
                let t = Double(offset) / Double(length)
                let envelope = sin(Double.pi * t) * (1 - t * 0.5)
                output[index] += Float(low * envelope * noise.gain)
            }
        }

        return output.map { Float(tanh(Double($0) * 1.4) / 1.4) }
    }
}

#if os(iOS)
/// A light tap to go with each sound on iPhone.
private enum Haptics {
    static func play(_ effect: SoundFX.Effect) {
        DispatchQueue.main.async {
            switch effect {
            case .tap, .select, .toggle:
                UISelectionFeedbackGenerator().selectionChanged()
            case .press, .pop, .whoosh:
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case .coin, .sale, .success, .refresh:
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .notify:
                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            case .error:
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }
}
#endif
