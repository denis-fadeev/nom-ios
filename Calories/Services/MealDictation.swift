import AVFAudio
import Foundation
import Observation
import Speech

@MainActor
@Observable
final class MealDictation {
    enum Phase {
        case idle, requestingAccess, listening, finishing
    }

    private(set) var phase = Phase.idle
    private(set) var transcript = ""
    private(set) var error: String?
    @ObservationIgnored let inputLevel = DictationInputLevel()

    @ObservationIgnored private var sessionID: UUID?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var hasActiveAudioSession = false
    @ObservationIgnored private var sessionTranscript = MealDictationTranscript()

    func start() {
        guard phase == .idle else { return }
        let id = UUID()
        sessionID = id
        sessionTranscript = MealDictationTranscript()
        inputLevel.reset()
        transcript = ""
        error = nil
        phase = .requestingAccess
        Task { [weak self] in
            let authorized = await Self.speechAuthorization()
            guard let self, sessionID == id else { return }
            guard authorized == .authorized else {
                finish(error: "Allow Speech Recognition in iPhone Settings to use dictation.")
                return
            }
            let microphoneAllowed = await AVAudioApplication.requestRecordPermission()
            guard sessionID == id else { return }
            guard microphoneAllowed else {
                finish(error: "Allow microphone access in iPhone Settings to use dictation.")
                return
            }
            beginRecognition(id: id)
        }
    }

    func stop() {
        guard phase == .listening else { return }
        phase = .finishing
        releaseMicrophone()
        deadline?.cancel()
        let id = sessionID
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, sessionID == id else { return }
            finishAfterRecognition()
        }
    }

    func interrupt() {
        switch phase {
        case .listening: stop()
        case .requestingAccess: cancel()
        case .idle, .finishing: break
        }
    }

    func cancel() {
        finish()
    }

    private func beginRecognition(id: UUID) {
        // Keep dictation independent of the app's English interface locale.
        let language = Locale.preferredLanguages.first { Locale(identifier: $0).language.languageCode?.identifier == "ru" }
            .map { _ in Locale(identifier: "ru-RU") } ?? .current
        guard let recognizer = SFSpeechRecognizer(locale: language), recognizer.isAvailable else {
            finish(error: "Apple Dictation is currently unavailable. Try again in a moment.")
            return
        }
        recognizer.queue = .main

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        self.recognizer = recognizer
        self.request = request

        let audioSession = AVAudioSession.sharedInstance()
        let engine = AVAudioEngine()
        do {
            try audioSession.setCategory(.record, mode: .measurement)
            try audioSession.setActive(true)
            hasActiveAudioSession = true
            guard audioSession.isInputAvailable else {
                finish(error: "The microphone is unavailable. Try again in a moment.")
                return
            }
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                finish(error: "The microphone is unavailable. Try again in a moment.")
                return
            }
            Self.installTap(on: input, format: format, request: request, inputLevel: inputLevel)
            self.engine = engine
            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let audioRange = result.flatMap { Self.audioRange(of: $0.bestTranscription) }
                let endsPhrase = (result?.speechRecognitionMetadata?.speechDuration ?? 0) > 0
                let isFinal = result?.isFinal == true
                let failed = error != nil
                // Speech delivers recognition callbacks on the recognizer's main operation queue.
                MainActor.assumeIsolated {
                    guard let self, self.sessionID == id else { return }
                    self.receive(text: text, audioRange: audioRange, endsPhrase: endsPhrase, isFinal: isFinal, failed: failed)
                }
            }
            engine.prepare()
            try engine.start()
            phase = .listening
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(55)) } catch { return }
                self?.stop()
            }
        } catch {
            finish(error: "Couldn't start the microphone. Try recording again.")
        }
    }

    private func receive(text: String?, audioRange: Range<TimeInterval>?, endsPhrase: Bool, isFinal: Bool, failed: Bool) {
        if let text {
            sessionTranscript.update(text, audioRange: audioRange,
                                     at: ProcessInfo.processInfo.systemUptime, endsPhrase: endsPhrase)
            transcript = sessionTranscript.text
        }
        if isFinal {
            finishAfterRecognition()
        } else if failed {
            let message = phase == .finishing || !transcript.isEmpty
                ? nil : "Apple Dictation couldn't recognize your speech. Try again."
            finish(error: message)
        }
    }

    nonisolated private static func audioRange(of transcription: SFTranscription) -> Range<TimeInterval>? {
        guard let first = transcription.segments.first, let last = transcription.segments.last,
              last.duration > 0 else { return nil }
        let end = last.timestamp + last.duration
        guard first.timestamp < end else { return nil }
        return first.timestamp..<end
    }

    private func releaseMicrophone() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
            request?.endAudio()
        }
        if hasActiveAudioSession {
            hasActiveAudioSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func finishAfterRecognition() {
        finish(error: transcript.isEmpty ? "No speech was recognized. Try again." : nil)
    }

    private func finish(error: String? = nil) {
        sessionID = nil
        deadline?.cancel()
        deadline = nil
        releaseMicrophone()
        recognitionTask?.cancel()
        recognitionTask = nil
        request = nil
        recognizer = nil
        phase = .idle
        self.error = error
    }

    nonisolated private static func installTap(on input: AVAudioInputNode, format: AVAudioFormat,
                                               request: SFSpeechAudioBufferRecognitionRequest,
                                               inputLevel: DictationInputLevel) {
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            request.append(buffer)
            inputLevel.update(from: buffer)
        }
    }

    nonisolated private static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }
}
