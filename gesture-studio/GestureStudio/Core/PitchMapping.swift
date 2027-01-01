import Foundation

public enum ScaleName: String, CaseIterable, Sendable {
    case pentatonic
    case major
    case chromatic
}

public enum PitchMapping {
    public static let noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    public static let defaultRootMIDI = 48 // C3
    public static let defaultOctaves = 3
    public static let minLengthFraction = 80.0 / hypot(1280.0, 800.0) // ~0.053 of diagonal

    public static let scaleSteps: [ScaleName: [Int]] = [
        .pentatonic: [0, 2, 4, 7, 9],
        .major: [0, 2, 4, 5, 7, 9, 11],
        .chromatic: Array(0..<12),
    ]

    public static func midiToFreq(_ midi: Double) -> Double {
        440.0 * pow(2.0, (midi - 69.0) / 12.0)
    }

    public static func midiToName(_ midi: Int) -> String {
        let name = noteNames[((midi % 12) + 12) % 12]
        let octave = midi / 12 - 1
        return "\(name)\(octave)"
    }

    public static func scaleMidis(
        _ scale: ScaleName = .pentatonic,
        rootMIDI: Int = defaultRootMIDI,
        octaves: Int = defaultOctaves
    ) -> [Int] {
        let steps = scaleSteps[scale] ?? [0]
        var notes: [Int] = []
        for oct in 0..<octaves {
            let base = rootMIDI + 12 * oct
            for step in steps {
                notes.append(base + step)
            }
        }
        let top = rootMIDI + 12 * octaves
        if notes.last != top {
            notes.append(top)
        }
        return notes
    }

    public static func nextScale(_ scale: ScaleName) -> ScaleName {
        let all = ScaleName.allCases
        guard let idx = all.firstIndex(of: scale) else { return .pentatonic }
        return all[(idx + 1) % all.count]
    }

    /// Map length (as fraction of window diagonal, or absolute px with maxLen) onto a quantized scale.
    /// Longer → lower.
    public static func lengthToMIDI(
        length: Double,
        minLen: Double,
        maxLen: Double,
        scale: ScaleName = .pentatonic,
        rootMIDI: Int = defaultRootMIDI,
        octaves: Int = defaultOctaves
    ) -> Int {
        let notes = scaleMidis(scale, rootMIDI: rootMIDI, octaves: octaves)
        guard maxLen > minLen else { return notes[0] }
        var t = (length - minLen) / (maxLen - minLen)
        t = Geometry.clamp(t, 0, 1)
        let rounded = Int(round((1.0 - t) * Double(notes.count - 1)))
        let safe = Int(Geometry.clamp(Double(rounded), 0, Double(notes.count - 1)))
        return notes[safe]
    }

    public static func lengthToNote(
        length: Double,
        minLen: Double,
        maxLen: Double,
        scale: ScaleName = .pentatonic
    ) -> (freq: Double, name: String, midi: Int) {
        let midi = lengthToMIDI(length: length, minLen: minLen, maxLen: maxLen, scale: scale)
        return (midiToFreq(Double(midi)), midiToName(midi), midi)
    }

    /// Length as fraction of view diagonal — stable across resize.
    public static func lengthFraction(_ lengthPx: Double, viewWidth: Double, viewHeight: Double) -> Double {
        let diag = Geometry.screenDiagonal(width: viewWidth, height: viewHeight)
        return lengthPx / max(diag, 1)
    }

    public static func noteForStringLength(
        _ lengthPx: Double,
        viewWidth: Double,
        viewHeight: Double,
        scale: ScaleName = .pentatonic
    ) -> (freq: Double, name: String, midi: Int) {
        let diag = Geometry.screenDiagonal(width: viewWidth, height: viewHeight)
        let minLen = max(48.0, diag * 0.05)
        return lengthToNote(length: lengthPx, minLen: minLen, maxLen: diag, scale: scale)
    }
}
