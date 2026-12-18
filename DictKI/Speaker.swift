import AVFoundation
import DictCore
import SwiftUI

/// Reads German aloud with the voices built into iOS. Nothing is downloaded and no network is used.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    private let synthesizer = AVSpeechSynthesizer()
    /// What the synthesizer reports, for the `-autospeak` check; nil in normal use.
    var onEvent: ((String) -> Void)?
    /// The text of the last tap and whether it was read slowly. A second tap in a row on the same text reads it
    /// slowly, the next one at the usual speed again; another text starts at the usual speed.
    private var last: (text: String, slow: Bool)?
    /// The slow reading, as a share of the usual speed.
    static let slowShare: Float = 0.7

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// The German voice to read with: an enhanced or premium voice when the learner has added one in the iPhone's
    /// settings (Accessibility → Spoken Content → Voices), otherwise the system's standard voice for German. Read at
    /// every call, so a newly added voice is used without restarting the app.
    static var voice: AVSpeechSynthesisVoice? {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == "de-DE" && $0.quality != .default }
            .max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: "de-DE")
    }

    func stop() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    @discardableResult
    func say(_ text: String, forListening: Bool = false) -> Bool {
        stop()
        let voice = Self.voice
        // A listening question needs a German voice. The other speakers can still try the system default.
        if forListening && voice == nil { return false }
        // A tap on the speaker asks for sound, so the ring switch does not mute it. Other audio is lowered while the
        // word sounds and comes back afterwards.
        let session = AVAudioSession.sharedInstance()
        do { try session.setCategory(.playback, mode: .spokenAudio, options: .duckOthers) }
        catch { if forListening { return false } }
        do { try session.setActive(true) }
        catch { if forListening { return false } }
        let slow = last.map { $0.text == text && !$0.slow } ?? false
        last = (text, slow)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * (slow ? Self.slowShare : 1)
        onEvent?("say: \(text) | \(slow ? "slowly" : "at the usual speed"), rate \(utterance.rate) | voice: \(utterance.voice?.name ?? "none") (\(utterance.voice?.language ?? "?"), quality \(utterance.voice?.quality.rawValue ?? 0))")
        synthesizer.speak(utterance)
        return true
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor in self.onEvent?("started") }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.ended("finished") }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.ended("cancelled") }
    }

    private func ended(_ how: String) {
        onEvent?(how)
        // A new word may already be sounding: the session is released only when nothing is.
        if !synthesizer.isSpeaking { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
}

/// A speaker button that reads a German word or sentence aloud; a second tap in a row reads it slowly.
struct SpeakButton: View {
    @Environment(AppModel.self) private var app
    let text: String
    /// The size of the icon; beside a headword it is larger, to go with the word.
    var font: Font?

    var body: some View {
        Button { Speaker.shared.say(Spoken.text(text)) } label: {
            Image(systemName: "speaker.wave.2")
                .font(font)
                .thinLine()
                .padding(.horizontal, 6).padding(.vertical, 4)
                .tapArea(9)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(app.t("Произнести: \(text)", "Pronounce: \(text)"))
        .accessibilityHint(app.t("Повторное нажатие читает медленно", "A second tap reads it slowly"))
        .accessibilityIdentifier("speakButton")
    }
}

/// The trainer's sound settings shared by the settings page and the study session.
enum TrainerSound {
    /// "Study without sound": on for whoever always studies silently.
    static let silentKey = "trainerSilent"
}
