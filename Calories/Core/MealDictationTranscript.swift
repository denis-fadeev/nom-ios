import Foundation

struct MealDictationTranscript {
    private struct Phrase {
        let text: String
        let words: [String]
        let audioRange: Range<TimeInterval>?
        let receivedAt: TimeInterval
        var ended: Bool
    }

    private var completed = ""
    private var current: Phrase?

    var text: String { [completed, current?.text ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }

    mutating func update(_ text: String, audioRange: Range<TimeInterval>?, at time: TimeInterval, endsPhrase: Bool) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            if endsPhrase { current?.ended = true }
            return
        }

        let words = Self.words(in: text)
        guard !words.isEmpty else { return }
        var phrase = Phrase(text: text, words: words, audioRange: audioRange, receivedAt: time, ended: endsPhrase)
        guard let current else {
            self.current = phrase
            return
        }

        let followsCurrent: Bool
        if let previousRange = current.audioRange, let audioRange {
            followsCurrent = audioRange.lowerBound >= previousRange.upperBound
                && audioRange.lowerBound - previousRange.lowerBound > 0.2
        } else {
            followsCurrent = false
        }

        if followsCurrent {
            completed = self.text
        } else {
            let paused = current.ended || time - current.receivedAt >= 1.5
            let extendsCurrent = words.starts(with: current.words)
            let shortensCurrent = current.words.starts(with: words)
            if !completed.isEmpty, words.starts(with: Self.words(in: completed)) {
                // Some callbacks return the cumulative transcript again, including earlier phrases.
                let existingWords = Self.words(in: self.text)
                if words.count < existingWords.count, existingWords.starts(with: words) { return }
                completed = ""
            } else if paused && !extendsCurrent && !shortensCurrent {
                // The on-device recognizer can start a new partial transcript after a pause.
                completed = self.text
            } else if paused && shortensCurrent && !extendsCurrent {
                return
            }
            if words == current.words { phrase.ended = phrase.ended || current.ended }
        }
        self.current = phrase
    }

    private static func words(in text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}
