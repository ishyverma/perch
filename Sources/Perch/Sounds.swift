import AVFoundation

/// Short notes made in code, so nothing is loaded from disk. Each agent has its
/// own pitch, and people learn to tell who finished without looking.
@MainActor
enum Sounds {
    enum Cue { case finished(Agent), needsYou(Agent), warning, limitBack }

    enum Style: String, CaseIterable { case bells = "Soft Bells", arcade = "8-Bit", wood = "Wood Blocks", glass = "Glass" }
    enum Volume: String, CaseIterable {
        case low = "Quiet", normal = "Normal", high = "Loud"
        var level: Float { switch self { case .low: 0.35; case .normal: 1; case .high: 2.2 } }
    }
    static var style: Style {
        get { UserDefaults.standard.string(forKey: "soundStyle").flatMap(Style.init(rawValue:)) ?? .bells }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "soundStyle") }
    }
    static var volume: Volume {
        get { UserDefaults.standard.string(forKey: "soundVolume").flatMap(Volume.init(rawValue:)) ?? .normal }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "soundVolume") }
    }

    private static let key = "soundsOff"
    static var isOn: Bool {
        get { !UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(!newValue, forKey: key) }
    }
    /// Opening the audio output can take most of a second, so it never happens on the
    /// main thread, where it would freeze whatever is moving.
    private static let queue = DispatchQueue(label: "perch.sounds", qos: .userInitiated)
    nonisolated(unsafe) private static var playing: AVAudioPlayer? // only touched on `queue`

    static func play(_ cue: Cue) {
        guard isOn else { return }
        // A rising pair means done, two equal taps mean "over to you", a falling pair is a warning.
        let notes: [(hertz: Double, at: Double)] = switch cue {
        case .finished(let agent): [(pitch(agent), 0), (pitch(agent) * 1.5, 0.11)]
        case .needsYou(let agent): [(pitch(agent) * 1.25, 0), (pitch(agent) * 1.25, 0.16)]
        case .warning: [(440, 0), (329.6, 0.14)]
        case .limitBack: [(523.3, 0), (659.3, 0.09), (784, 0.18)]
        }
        let style = style, level = volume.level
        queue.async {
            playing = try? AVAudioPlayer(data: wave(notes, style: style, level: Double(level)))
            playing?.play()
        }
    }

    /// Notes of one scale, so any two agents sound good together.
    private static func pitch(_ agent: Agent) -> Double {
        let scale = [0, 2, 4, 7, 9, 12, 14, 16, 19, 21]
        let index = Agent.allCases.firstIndex(of: agent) ?? 0
        return 440 * pow(2, Double(scale[index % scale.count]) / 12)
    }

    nonisolated static func wave(_ notes: [(hertz: Double, at: Double)], style: Style = .bells, level: Double = 1) -> Data {
        let rate = 44_100.0, length = (notes.map(\.at).max() ?? 0) + 0.5
        var samples = [Double](repeating: 0, count: Int(length * rate))
        for note in notes {
            for index in Int(note.at * rate)..<samples.count {
                let time = Double(index) / rate - note.at
                let turns = note.hertz * time, start = min(1, time / 0.004)
                func tone(_ times: Double) -> Double { sin(2 * .pi * turns * times) }
                let sample = switch style {
                // A soft struck bar: quick start, long fade, a little overtone.
                case .bells: start * exp(-time * 11) * (tone(1) + 0.22 * exp(-time * 20) * tone(3))
                // A square wave in small steps, as an old console plays it.
                case .arcade: start * (exp(-time * 9) * 8).rounded() / 8 * ((turns * 2).truncatingRemainder(dividingBy: 1) < 0.5 ? 0.42 : -0.42)
                case .wood: start * exp(-time * 38) * (tone(0.5) + 0.5 * tone(1.98))
                case .glass: start * exp(-time * 6) * (0.6 * tone(2) + 0.3 * exp(-time * 4) * tone(5.4))
                }
                samples[index] += sample
            }
        }
        var data = Data("RIFF".utf8)
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        add(UInt32(36 + samples.count * 2)); data.append(Data("WAVEfmt ".utf8))
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate) * 2); add(UInt16(2)); add(UInt16(16))
        data.append(Data("data".utf8)); add(UInt32(samples.count * 2))
        for sample in samples { add(Int16(max(-1, min(1, sample * 0.22 * level)) * 32_767)) }
        return data
    }
}
