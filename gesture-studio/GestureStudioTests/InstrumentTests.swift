import XCTest
@testable import GestureStudio

@MainActor
final class InstrumentTests: XCTestCase {
    func testPickerSitsTopRightAndSwitchesTheSound() {
        let buttons = BoardLayout.instrumentButtons(viewWidth: 1280)
        XCTAssertEqual(buttons.map(\.action), [.selectInstrument(.acousticGuitar), .selectInstrument(.electricGuitar), .selectInstrument(.harp)])
        XCTAssertEqual(buttons.last!.rect.maxX, 1280 - BoardLayout.instrumentRightInset, accuracy: 1e-9)
        XCTAssertLessThan(buttons.last!.rect.maxX, BoardLayout.helpButton(viewWidth: 1280).x, "leaves room for help and settings")
        XCTAssertGreaterThan(buttons.first!.rect.x, BoardLayout.buttons().last!.rect.maxX + 150, "room for the mode badge even at the smallest window")
        XCTAssertEqual(Instrument.default, .acousticGuitar)

        var session = StudioSession(viewSize: Vec2(1280, 800))
        XCTAssertTrue(session.targets.contains { $0.action == .selectInstrument(.harp) })
        XCTAssertEqual(session.perform(.selectInstrument(.electricGuitar)), [.instrumentChanged(.electricGuitar)])
        XCTAssertEqual(session.instrument, .electricGuitar)
        XCTAssertEqual(session.perform(.selectInstrument(.electricGuitar)), [], "picking the same one again does nothing")
    }

    func testEveryInstrumentPlaysInTune() throws {
        let sr = 48_000.0
        for inst in Instrument.allCases {
            for freq in [PitchMapping.midiToFreq(52), PitchMapping.midiToFreq(64), PitchMapping.midiToFreq(71)] {
                let voice = KarplusVoice(sampleRate: sr)
                voice.pluck(frequency: freq, amplitude: 0.8, velocity: 0.7, voicing: .forInstrument(inst))
                let raw = voice.renderExclusive(frameCount: Int(sr * 0.8))
                let slice = Array(raw[Int(sr * 0.08)..<Int(sr * 0.58)])
                let hz = try XCTUnwrap(PitchDetector.autocorrelationFundamental(samples: slice, sampleRate: sr, minHz: freq * 0.6, maxHz: freq * 1.6))
                XCTAssertLessThan(abs(PitchDetector.centsError(expected: freq, actual: hz)), 6, "\(inst) \(freq)")
            }
        }
    }

    func testElectricRingsLongerThanAcoustic() {
        func level(_ inst: Instrument, at seconds: Double) -> Double {
            let sr = 48_000.0
            let v = KarplusVoice(sampleRate: sr)
            v.pluck(frequency: 196, amplitude: 0.8, velocity: 0.7, voicing: .forInstrument(inst))
            let s = v.renderExclusive(frameCount: Int(sr * (seconds + 0.1)))
            let w = s[Int(sr * seconds)...]
            return sqrt(w.map { Double($0 * $0) }.reduce(0, +) / Double(w.count))
        }
        XCTAssertGreaterThan(level(.electricGuitar, at: 2.5), level(.acousticGuitar, at: 2.5))
    }

    /// Strums a G chord on each instrument through the app's full sound chain and
    /// prints it into the log as a WAV file.
    func testEachInstrumentStrumsAChordCleanly() throws {
        let g: [Double] = [98.0, 123.47, 146.83, 196.0, 246.94, 392.0]
        for inst in Instrument.allCases {
            var notes: [(time: Double, frequency: Double, velocity: Double)] = []
            if inst == .harp {
                for (i, f) in g.enumerated() { notes.append((0.05 + Double(i) * 0.12, f, 0.7)) }
                for (i, f) in g.reversed().enumerated() { notes.append((1.6 + Double(i) * 0.09, f, 0.6)) }
            } else {
                for (i, f) in g.enumerated() { notes.append((0.05 + Double(i) * 0.016, f, 0.8)) }
                for (i, f) in g.reversed().enumerated() { notes.append((1.5 + Double(i) * 0.014, f, 0.6)) }
                for (i, f) in g.enumerated() { notes.append((2.2 + Double(i) * 0.016, f, 0.85)) }
            }
            let out = try PluckEngine.renderOffline(instrument: inst, notes: notes, seconds: 4.5)
            let all = out.left + out.right
            XCTAssertFalse(all.contains { !$0.isFinite }, "\(inst)")
            let peak = all.map { abs($0) }.max() ?? 0
            let rms = sqrt(all.map { Double($0 * $0) }.reduce(0, +) / Double(max(1, all.count)))
            print("sound \(inst.rawValue): peak \(peak) rms \(rms)")
            XCTAssertLessThan(peak, 1.0, "\(inst) doesn't clip")
            XCTAssertGreaterThan(rms, 0.02, "\(inst) is audible")
            Self.printWAV("sound-\(inst.rawValue)", left: out.left, right: out.right, sampleRate: 48_000)
        }
    }

    static func printWAV(_ name: String, left: [Float], right: [Float], sampleRate: Int) {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let n = min(left.count, right.count)
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + n * 4))
        d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(2)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 4)); u16(4); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(n * 4))
        for i in 0..<n {
            for s in [left[i], right[i]] {
                let v = Int16(max(-1, min(1, s)) * 32767)
                u16(UInt16(bitPattern: v))
            }
        }
        let b64 = d.base64EncodedString()
        print("SNAPSHOT-BEGIN \(name)")
        var i = b64.startIndex
        while i < b64.endIndex {
            let j = b64.index(i, offsetBy: 8000, limitedBy: b64.endIndex) ?? b64.endIndex
            print("SNAP[\(name)]:" + b64[i..<j])
            i = j
        }
        print("SNAPSHOT-END \(name)")
    }
}
