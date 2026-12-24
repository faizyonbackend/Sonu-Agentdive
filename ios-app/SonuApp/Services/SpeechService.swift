import AVFoundation
import Foundation
import Speech

@MainActor
final class SpeechService: NSObject, ObservableObject {
    @Published var isListening = false
    @Published var liveTranscript = ""
    @Published var lastError = ""
    @Published var audioLevel: Float = 0

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var gotFinalResult = false
    private var audioRecorder: AVAudioRecorder?
    private var recordedFileURL: URL?

    private let synthesizer = AVSpeechSynthesizer()

    func requestPermissions() async -> Bool {
        let micGranted: Bool
        if #available(iOS 17.0, *) {
            micGranted = await AVAudioApplication.requestRecordPermission()
        } else {
            micGranted = await withCheckedContinuation { cont in
                AVAudioSession.sharedInstance().requestRecordPermission { ok in
                    cont.resume(returning: ok)
                }
            }
        }

        let speechStatus: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        return micGranted && speechStatus == .authorized
    }

    func startListening(mode: SpeechInputMode) async {
        stopSpeaking()
        lastError = ""
        liveTranscript = ""
        gotFinalResult = false
        audioLevel = 0

        let ok = await requestPermissions()
        guard ok else {
            lastError = "Settings में Microphone और Speech Recognition परमिशन ऑन करें।"
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.defaultToSpeaker, .allowBluetooth, .duckOthers]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            lastError = "Audio session error: \(error.localizedDescription)"
            return
        }

        if mode == .pcWhisper {
            startAudioRecording()
        } else {
            startAppleSpeechRecognition(localeId: mode.localeIdentifier)
        }
    }

    func finishListening(mode: SpeechInputMode) async -> (transcript: String, audioURL: URL?) {
        isListening = false
        audioLevel = 0

        if mode == .pcWhisper {
            audioRecorder?.stop()
            audioRecorder = nil
            return ("", recordedFileURL)
        }

        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()

        // Wait up to 650ms for final speech words to settle before reading transcript
        for _ in 0..<13 {
            if gotFinalResult { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        let finalText = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        recognitionTask?.finish()
        recognitionTask = nil
        recognitionRequest = nil

        return (finalText, nil)
    }

    func speakHindi(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
        } catch {
            // Best effort
        }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = AVSpeechSynthesisVoice(language: "hi-IN") ?? AVSpeechSynthesisVoice(language: "en-IN")
        utterance.rate = 0.50
        utterance.pitchMultiplier = 1.0
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func startAppleSpeechRecognition(localeId: String) {
        cleanupAppleSpeechEngine()

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId))
                ?? SFSpeechRecognizer(locale: Locale(identifier: "en-IN")) else {
            lastError = "Speech recognizer (\(localeId)) इस डिवाइस पर उपलब्ध नहीं है।"
            return
        }

        guard recognizer.isAvailable else {
            lastError = "Speech service अभी उपलब्ध नहीं है (Dictation चेक करें)।"
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        // Do NOT force requiresOnDeviceRecognition = true; iOS automatically runs on-device when cached,
        // and forcing it causes silent failures if offline Hindi dictation pack isn't downloaded yet.
        request.requiresOnDeviceRecognition = false
        self.recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
            request.append(buffer)
            let level = Self.computeRMS(buffer: buffer)
            Task { @MainActor [weak self] in
                self?.audioLevel = level
            }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
            isListening = true
        } catch {
            lastError = "Mic start failed: \(error.localizedDescription)"
            cleanupAppleSpeechEngine()
            return
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    if !text.isEmpty {
                        self.liveTranscript = text
                    }
                    if result.isFinal {
                        self.gotFinalResult = true
                    }
                }
                if let error {
                    // Ignore harmless cancellation error after user stops
                    if self.isListening {
                        self.lastError = "Speech error: \(error.localizedDescription)"
                        self.cleanupAppleSpeechEngine()
                        self.isListening = false
                    }
                    self.gotFinalResult = true
                }
            }
        }
    }

    private func cleanupAppleSpeechEngine() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    private nonisolated static func computeRMS(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<frameLength {
            let s = channelData[i]
            sum += s * s
        }
        let rms = sqrt(sum / Float(frameLength))
        return min(1.0, rms * 12.0)
    }

    private func startAudioRecording() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sonu_voice.m4a")
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.record()
            self.audioRecorder = recorder
            self.recordedFileURL = url
            self.isListening = true
        } catch {
            lastError = "Audio recorder error: \(error.localizedDescription)"
        }
    }
}
