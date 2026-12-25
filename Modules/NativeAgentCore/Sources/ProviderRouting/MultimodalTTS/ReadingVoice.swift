import AVFoundation
import Foundation
import NaturalLanguage
// Blueprint: | `ReadingVoice.swift` | Which of the Mac's voices says a sentence: the user's own when it speaks the sentence's language, else the best one installed for that language; words too few to tell stay in the voice before them |

@MainActor
final class ReadingVoice {
    struct Missing: LocalizedError {
        let errorDescription: String?
    }

    private static let sure = 0.9
    private var other: AVSpeechSynthesisVoice?

    func voice(for phrase: String) throws -> AVSpeechSynthesisVoice {
        let chosen = VoicePreference.nativeName() ?? ""
        guard let own = VoicePreference.nativeVoice(identifier: chosen) else {
            throw Missing(errorDescription: """
                The read-aloud voice \"\(chosen.isEmpty ? "system default" : chosen)\" is not on this Mac, so nothing was read aloud. Set \
                chat.voice_name to an installed voice identifier, or leave it empty for the Mac's own voice.
                """)
        }
        guard let language = Self.language(of: phrase) else { return other ?? own }
        if Self.speaks(own, language) {
            other = nil
        } else if other.map({ Self.speaks($0, language) }) != true {
            other = Self.best(for: language)
        }
        return other ?? own
    }

    private static func language(of phrase: String) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(phrase)
        return recognizer.languageHypotheses(withMaximum: 1).first { $0.value >= sure }.map { Locale.Language(identifier: $0.key.rawValue) }
    }

    private static func speaks(_ voice: AVSpeechSynthesisVoice, _ language: Locale.Language) -> Bool {
        same(Locale.Language(identifier: voice.language), language)
    }

    private static func same(_ one: Locale.Language, _ other: Locale.Language) -> Bool {
        let one = Locale.Language(identifier: one.maximalIdentifier), other = Locale.Language(identifier: other.maximalIdentifier)
        return one.languageCode == other.languageCode && one.script == other.script
    }

    private static func best(for language: Locale.Language) -> AVSpeechSynthesisVoice? {
        let theirs = Locale.preferredLanguages.first { same(Locale.Language(identifier: $0), language) } ?? language.minimalIdentifier
        let usual = AVSpeechSynthesisVoice(language: theirs)
        func rank(_ voice: AVSpeechSynthesisVoice) -> (Int, Int, Int) {
            (voice.quality.rawValue, voice.language == usual?.language ? 1 : 0, voice.identifier == usual?.identifier ? 1 : 0)
        }
        return AVSpeechSynthesisVoice.speechVoices().filter { $0.voiceTraits.isEmpty && speaks($0, language) }.max { rank($0) < rank($1) }
    }
}
