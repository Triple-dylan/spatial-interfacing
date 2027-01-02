import Foundation

/// What a piece of dictation turns into at the cursor.
public enum DictationPiece: Equatable, Sendable {
    case text(String)
    case newLine
    case newParagraph
    /// "Delete that" / "scratch that": remove what was typed last.
    case deleteLast
}

/// Turns what you said into clean text: drops filler sounds, follows spoken
/// punctuation ("comma", "new line"), and fixes capitals and spacing.
public enum TranscriptCleaner {
    static let fillers: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "erm", "er", "ah", "hmm", "mm"]

    static let spoken: [(words: [String], mark: String)] = [
        (["question", "mark"], "?"),
        (["exclamation", "point"], "!"),
        (["exclamation", "mark"], "!"),
        (["full", "stop"], "."),
        (["period"], "."),
        (["comma"], ","),
        (["semicolon"], ";"),
        (["colon"], ":"),
    ]

    /// `continuing`: text is being added after earlier dictation on the same line.
    public static func clean(_ raw: String, continuing: Bool = false) -> [DictationPiece] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = trimmed.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        if ["delete that", "scratch that", "undo that"].contains(plain) { return [.deleteLast] }
        guard !trimmed.isEmpty else { return [] }

        // Split into words, keeping punctuation the recognizer already added.
        var words = trimmed.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        words.removeAll { fillers.contains(Self.bare($0)) }

        var pieces: [DictationPiece] = []
        var line: [String] = []
        var sentenceStart = !continuing
        func flush() {
            let text = Self.join(line)
            if !text.isEmpty { pieces.append(.text(text)) }
            line.removeAll()
        }
        var i = 0
        while i < words.count {
            let b = Self.bare(words[i])
            let next = i + 1 < words.count ? Self.bare(words[i + 1]) : ""
            if b == "new", next == "line" || next == "paragraph" {
                flush()
                pieces.append(next == "line" ? .newLine : .newParagraph)
                sentenceStart = true
                i += 2
                continue
            }
            if let hit = spoken.first(where: { phrase in
                phrase.words.enumerated().allSatisfy { pair in
                    i + pair.offset < words.count && Self.bare(words[i + pair.offset]) == pair.element
                }
            }) {
                if let last = line.popLast() {
                    line.append(Self.stripTrailingPunctuation(last) + hit.mark)
                } else {
                    line.append(hit.mark)
                }
                if ".?!".contains(hit.mark) { sentenceStart = true }
                i += hit.words.count
                continue
            }
            var w = words[i]
            if b == "i" || b.hasPrefix("i'") { w = "I" + w.dropFirst() }
            if sentenceStart, let f = w.first, f.isLetter {
                w = f.uppercased() + w.dropFirst()
                sentenceStart = false
            }
            if let last = w.last, ".?!".contains(last) { sentenceStart = true }
            line.append(w)
            i += 1
        }
        flush()
        if continuing, case let .text(t)? = pieces.first, let f = t.first, f.isLetter || f.isNumber {
            pieces[0] = .text(" " + t)
        }
        return pieces
    }

    static func bare(_ w: String) -> String {
        w.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters)
    }

    static func stripTrailingPunctuation(_ w: String) -> String {
        var s = w
        while let l = s.last, ",.;:".contains(l) { s.removeLast() }
        return s
    }

    /// Join words, with no space before punctuation marks.
    static func join(_ words: [String]) -> String {
        var out = ""
        for w in words {
            if out.isEmpty || (w.count == 1 && ",.;:?!".contains(w)) {
                out += w
            } else {
                out += " " + w
            }
        }
        return out
    }

    /// How many characters a piece put on screen (for "delete that").
    public static func typedLength(_ pieces: [DictationPiece]) -> Int {
        pieces.reduce(0) { n, p in
            switch p {
            case let .text(t): return n + t.count
            case .newLine: return n + 1
            case .newParagraph: return n + 2
            case .deleteLast: return n
            }
        }
    }
}

/// Things you can say to the app instead of typing.
public enum VoiceCommand: Equatable, Sendable {
    case mode(AppMode)
    case clearBoard
    case instrument(Instrument)
    case toggleXRay
    case throwToWall
    case bringBack
    case calibrate

    /// What the listening bubble says after running it.
    public var title: String {
        switch self {
        case let .mode(m): return m.title
        case .clearBoard: return "Board cleared"
        case let .instrument(i): return "Sound: \(i.title)"
        case .toggleXRay: return "X-ray"
        case .throwToWall: return "Thrown to the wall"
        case .bringBack: return "Brought back"
        case .calibrate: return "Calibrating"
        }
    }

    static let phrases: [(String, VoiceCommand)] = [
        ("control mode", .mode(.control)),
        ("switch to control mode", .mode(.control)),
        ("studio mode", .mode(.studio)),
        ("switch to studio mode", .mode(.studio)),
        ("back to studio", .mode(.studio)),
        ("clear board", .clearBoard),
        ("clear the board", .clearBoard),
        ("clear the strings", .clearBoard),
        ("switch to electric", .instrument(.electricGuitar)),
        ("electric guitar", .instrument(.electricGuitar)),
        ("switch to acoustic", .instrument(.acousticGuitar)),
        ("acoustic guitar", .instrument(.acousticGuitar)),
        ("switch to harp", .instrument(.harp)),
        ("open x ray", .toggleXRay),
        ("close x ray", .toggleXRay),
        ("toggle x ray", .toggleXRay),
        ("throw this to the wall", .throwToWall),
        ("throw it to the wall", .throwToWall),
        ("throw to the wall", .throwToWall),
        ("send to the wall", .throwToWall),
        ("bring it back", .bringBack),
        ("bring that back", .bringBack),
        ("calibrate control mode", .calibrate),
        ("calibrate the cursor", .calibrate),
    ]

    /// A command only when the whole thing you said is the command, so normal
    /// dictation that happens to contain these words is still typed.
    public static func parse(_ said: String) -> VoiceCommand? {
        let words = said.lowercased()
            .replacingOccurrences(of: "x-ray", with: "x ray")
            .replacingOccurrences(of: "xray", with: "x ray")
            .components(separatedBy: CharacterSet.letters.union(.whitespaces).inverted).joined()
            .split(separator: " ").map(String.init)
        var text = words.joined(separator: " ")
        for lead in ["hey spatial ", "spatial ", "please "] where text.hasPrefix(lead) {
            text.removeFirst(lead.count)
        }
        return phrases.first { $0.0 == text }?.1
    }
}
