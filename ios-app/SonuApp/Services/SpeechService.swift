import AVFoundation
import Foundation
import Speech

@MainActor
final class SpeechService: NSObject, ObservableObject {
    @Published var isListening = false
    @Published var liveTranscript = ""
    @Published var lastError = ""

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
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

        let ok = await requestPermissions()
        guard ok else {
            lastError = "माइक्रोफ़ोन और स्पीच परमिशन सेटिंग्स में ऑन करें।"
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .duckOthers])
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

    func stopListening(mode: SpeechInputMode) -> (transcript: String, audioURL: URL?) {
        isListening = false
        if mode == .pcWhisper {
            audioRecorder?.stop()
            audioRecorder = nil
            return ("", recordedFileURL)
        } else {
            stopAppleSpeechEngine()
            return (liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }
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
        utterance.voice = AVSpeechSynthesisVoice(language: "hi-IN")
        utterance.rate = 0.50
        utterance.pitchMultiplier = 1.02
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func startAppleSpeechRecognition(localeId: String) {
        stopAppleSpeechEngine()

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId)),
              recognizer.isAvailable else {
            lastError = "Speech recognizer (\(localeId)) उपलब्ध नहीं है।"
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { buffer, _ in
            request.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
            isListening = true
        } catch {
            lastError = "Mic start failed: \(error.localizedDescription)"
            stopAppleSpeechEngine()
            return
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result {
                    self.liveTranscript = result.bestTranscription.formattedString
                }
                if error != nil && self.isListening {
                    self.stopAppleSpeechEngine()
                    self.isListening = false
                }
            }
        }
    }

    private func stopAppleSpeechEngine() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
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
