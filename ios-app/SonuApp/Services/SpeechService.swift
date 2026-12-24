import AVFoundation
import Foundation
import Speech

@MainActor
final class SpeechService: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var isListening = false
    @Published var isSpeaking = false
    @Published var liveTranscript = ""
    @Published var lastError = ""
    @Published var audioLevel: Float = 0

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var gotFinalResult = false
    private var permissionsGranted = false
    private var audioSessionConfigured = false
    private var cachedRecognizers: [String: SFSpeechRecognizer] = [:]
    private var silenceTimerTask: Task<Void, Never>?
    private var onAutoFinishCallback: (@MainActor (String) async -> Void)?
    private var onFinishedSpeakingCallback: (@MainActor () async -> Void)?
    private var isFinishing = false
    private var activeMode: SpeechInputMode = .englishUS
    private var isContinuousMode = false

    private var audioRecorder: AVAudioRecorder?
    private var recordedFileURL: URL?

    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func prepareOnLaunch(localeId: String = "en-US") {
        if cachedRecognizers[localeId] == nil {
            cachedRecognizers[localeId] = SFSpeechRecognizer(locale: Locale(identifier: localeId))
        }
        Task {
            let ok = await ensurePermissions()
            if ok {
                configureVoiceChatSessionIfNeeded()
            }
        }
    }

    private func configureVoiceChatSessionIfNeeded() {
        guard !audioSessionConfigured else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            audioSessionConfigured = true
        } catch {
            lastError = "Audio session error: \(error.localizedDescription)"
        }
    }

    func ensurePermissions() async -> Bool {
        if permissionsGranted { return true }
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
        permissionsGranted = micGranted && speechStatus == .authorized
        return permissionsGranted
    }

    func startListening(
        mode: SpeechInputMode,
        continuous: Bool = false,
        onAutoFinish: @escaping @MainActor (String) async -> Void
    ) async {
        let wasSpeaking = synthesizer.isSpeaking
        stopSpeaking()
        if wasSpeaking {
            try? await Task.sleep(nanoseconds: 140_000_000)
        }

        lastError = ""
        liveTranscript = ""
        gotFinalResult = false
        isFinishing = false
        audioLevel = 0
        activeMode = mode
        isContinuousMode = continuous
        onAutoFinishCallback = onAutoFinish

        isListening = true

        let ok = await ensurePermissions()
        guard ok else {
            isListening = false
            lastError = "Enable Microphone & Speech Recognition in Settings."
            return
        }

        configureVoiceChatSessionIfNeeded()

        if mode == .pcWhisper {
            startAudioRecording()
        } else {
            startAppleSpeechRecognition(localeId: mode.localeIdentifier)
        }
    }

    func enableContinuousMode() {
        isContinuousMode = true
    }

    func finishListening(mode: SpeechInputMode, keepContinuous: Bool = false) async -> (transcript: String, audioURL: URL?) {
        if !keepContinuous {
            isContinuousMode = false
        }
        guard !isFinishing else {
            return (liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }
        isFinishing = true
        silenceTimerTask?.cancel()
        silenceTimerTask = nil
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

        for _ in 0..<10 {
            if gotFinalResult { break }
            try? await Task.sleep(nanoseconds: 45_000_000)
        }

        let finalText = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        recognitionTask?.finish()
        recognitionTask = nil
        recognitionRequest = nil

        return (finalText, nil)
    }

    func speakEnglish(
        _ text: String,
        localeId: String = "en-US",
        onFinished: (@MainActor () async -> Void)? = nil
    ) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            if let onFinished {
                Task { @MainActor in await onFinished() }
            }
            return
        }

        if isListening {
            cleanupAppleSpeechEngine()
            isListening = false
            audioLevel = 0
        }

        configureVoiceChatSessionIfNeeded()

        onFinishedSpeakingCallback = onFinished
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = AVSpeechSynthesisVoice(language: localeId) ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = 0.52
        utterance.pitchMultiplier = 1.0
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        onFinishedSpeakingCallback = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
            let cb = self.onFinishedSpeakingCallback
            self.onFinishedSpeakingCallback = nil
            if let cb {
                try? await Task.sleep(nanoseconds: 180_000_000)
                await cb()
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
            self.onFinishedSpeakingCallback = nil
        }
    }

    // MARK: - Private Speech Helpers

    private func startAppleSpeechRecognition(localeId: String) {
        cleanupAppleSpeechEngine()

        let recognizer = cachedRecognizers[localeId]
            ?? SFSpeechRecognizer(locale: Locale(identifier: localeId))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

        guard let recognizer else {
            isListening = false
            lastError = "Speech recognizer (\(localeId)) unavailable."
            return
        }
        cachedRecognizers[localeId] = recognizer

        guard recognizer.isAvailable else {
            isListening = false
            lastError = "Speech service currently unavailable."
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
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
        } catch {
            isListening = false
            lastError = "Mic start failed: \(error.localizedDescription)"
            cleanupAppleSpeechEngine()
            return
        }

        // Refresh recognition every 12s if idle in continuous mode (Apple caps tasks at ~60s)
        resetSilenceTimer(seconds: isContinuousMode ? 12.0 : 8.0, onlyIfHasText: false)

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result {
                    let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty && text != self.liveTranscript {
                        self.liveTranscript = text
                        self.resetSilenceTimer(seconds: 1.15, onlyIfHasText: true)
                    }
                    if result.isFinal {
                        self.gotFinalResult = true
                    }
                }
                if let error {
                    if self.isListening && !self.isFinishing {
                        self.cleanupAppleSpeechEngine()
                        if self.isContinuousMode, let cb = self.onAutoFinishCallback {
                            // Silently cycle recognition on Apple's "no speech detected" timeout in Live Mode
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            if self.isContinuousMode && !self.isSpeaking {
                                await self.startListening(mode: self.activeMode, continuous: true, onAutoFinish: cb)
                            }
                        } else {
                            self.lastError = "Speech error: \(error.localizedDescription)"
                            self.isListening = false
                        }
                    }
                    self.gotFinalResult = true
                }
            }
        }
    }

    private func resetSilenceTimer(seconds: Double, onlyIfHasText: Bool) {
        silenceTimerTask?.cancel()
        silenceTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled, self.isListening, !self.isFinishing else { return }
            let hasText = !self.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if onlyIfHasText && !hasText { return }

            let res = await self.finishListening(mode: self.activeMode, keepContinuous: self.isContinuousMode)
            if !res.transcript.isEmpty {
                await self.onAutoFinishCallback?(res.transcript)
            } else if self.isContinuousMode, let cb = self.onAutoFinishCallback {
                // Keep listening seamlessly in hands-free Live Mode
                await self.startListening(mode: self.activeMode, continuous: true, onAutoFinish: cb)
            }
        }
    }

    private func cleanupAppleSpeechEngine() {
        silenceTimerTask?.cancel()
        silenceTimerTask = nil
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
        return min(1.0, rms * 14.0)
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
            isListening = false
            lastError = "Audio recorder error: \(error.localizedDescription)"
        }
    }
}
