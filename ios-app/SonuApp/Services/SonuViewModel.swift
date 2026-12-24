import Combine
import Foundation
import UIKit

@MainActor
final class SonuViewModel: ObservableObject {
    @Published var brainMode: AgentBrainMode {
        didSet { UserDefaults.standard.set(brainMode.rawValue, forKey: "sonu_brain_mode") }
    }
    @Published var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: "sonu_server_url") }
    }
    @Published var wdaURL: String {
        didSet { UserDefaults.standard.set(wdaURL, forKey: "sonu_wda_url") }
    }
    @Published var speechMode: SpeechInputMode {
        didSet {
            UserDefaults.standard.set(speechMode.rawValue, forKey: "sonu_speech_mode")
            speech.prepareOnLaunch(localeId: speechMode.localeIdentifier)
        }
    }
    @Published var speakReplies: Bool {
        didSet { UserDefaults.standard.set(speakReplies, forKey: "sonu_speak_replies") }
    }
    @Published var isLiveMode = false

    @Published var commandInput = ""
    @Published var activeGoal = ""
    @Published var taskStatus = "idle"
    @Published var steps: [AgentStep] = []
    @Published var sonuReply = "Tap the orb to talk, or turn on Live Mode for hands-free Skydive control."
    @Published var currentTaskId: String?
    @Published var isRunning = false
    @Published var waitingConfirmation = false
    @Published var serverConnected = false
    @Published var wdaConnected = false
    @Published var statusMessage = "Checking..."
    @Published var pendingOCRText = ""

    let speech = SpeechService()
    let localLLM = LocalLLMService()

    private let client = ServerClient()
    private let directWDA = DirectWDAClient()
    private var pollTask: Task<Void, Never>?
    private var onDeviceTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    init() {
        let savedBrain = UserDefaults.standard.string(forKey: "sonu_brain_mode") ?? AgentBrainMode.onDeviceOffline.rawValue
        self.brainMode = AgentBrainMode(rawValue: savedBrain) ?? .onDeviceOffline
        self.serverURL = UserDefaults.standard.string(forKey: "sonu_server_url") ?? "http://192.168.1.100:8765"
        self.wdaURL = UserDefaults.standard.string(forKey: "sonu_wda_url") ?? "http://127.0.0.1:8100"
        let savedSpeech = UserDefaults.standard.string(forKey: "sonu_speech_mode") ?? SpeechInputMode.englishUS.rawValue
        self.speechMode = SpeechInputMode(rawValue: savedSpeech) ?? .englishUS
        if UserDefaults.standard.object(forKey: "sonu_speak_replies") == nil {
            self.speakReplies = true
        } else {
            self.speakReplies = UserDefaults.standard.bool(forKey: "sonu_speak_replies")
        }

        speech.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        localLLM.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func startup() async {
        speech.prepareOnLaunch(localeId: speechMode.localeIdentifier)
        await refreshStatus()
        if brainMode != .pcServer {
            localLLM.preloadIfReady()
        }
    }

    func refreshStatus() async {
        localLLM.refreshModelPresence()
        switch brainMode {
        case .onDeviceOffline:
            serverConnected = localLLM.isModelDownloaded
            wdaConnected = true
            statusMessage = localLLM.isModelDownloaded
                ? "Offline AI + Phone Actions Ready"
                : "Phone Actions Ready (Download \(localLLM.selectedModel.sizeLabel) AI)"

        case .onDeviceWDA:
            let wdaOK = await directWDA.checkReachable(baseURL: wdaURL)
            serverConnected = localLLM.isModelDownloaded
            wdaConnected = wdaOK
            statusMessage = wdaOK
                ? "iPhone AI + Skydive WDA Ready"
                : "WDA not found at \(wdaURL)"

        case .pcServer:
            do {
                let status = try await client.fetchStatus(baseURL: serverURL)
                serverConnected = true
                wdaConnected = status.wda.reachable
                statusMessage = status.wda.reachable
                    ? "PC + WDA Ready (\(status.textModel))"
                    : "PC OK, WDA Offline"
            } catch {
                serverConnected = false
                wdaConnected = false
                statusMessage = "PC Offline — Check IP in Settings"
            }
        }
    }

    func toggleLiveMode() async {
        isLiveMode.toggle()
        if isLiveMode {
            if speech.isListening {
                speech.enableContinuousMode()
            } else {
                await beginListeningLoop()
            }
        } else {
            await stopNow()
        }
    }

    /// Tapping the center orb either interrupts active speaking/running and listens immediately,
    /// or finishes the current utterance and sends it.
    func onOrbTapped() async {
        if speech.isListening {
            let result = await speech.finishListening(mode: speechMode)
            if speechMode == .pcWhisper && brainMode == .pcServer, let audioURL = result.audioURL {
                await sendAudioToPC(audioURL: audioURL)
            } else if !result.transcript.isEmpty {
                commandInput = result.transcript
                await runCommand(result.transcript)
            } else if !speech.lastError.isEmpty {
                sonuReply = speech.lastError
            } else {
                sonuReply = "Didn't catch that — tap the orb and speak."
            }
        } else {
            // Instant barge-in: stop speaking / running task and listen right away
            if isRunning || speech.isSpeaking {
                pollTask?.cancel()
                onDeviceTask?.cancel()
                await localLLM.cancelActiveGeneration()
                speech.stopSpeaking()
                isRunning = false
            }
            await beginListeningLoop()
        }
    }

    private func beginListeningLoop() async {
        await speech.startListening(mode: speechMode, continuous: isLiveMode) { [weak self] transcript in
            guard let self else { return }
            self.commandInput = transcript
            await self.runCommand(transcript)
        }
    }

    func handlePickedScreenshot(_ image: UIImage) async {
        sonuReply = "Reading screenshot offline..."
        do {
            let text = try await OfflineActionExecutor.recognizeText(from: image)
            pendingOCRText = text
            if text.isEmpty {
                sonuReply = "No readable text found in that image."
            } else {
                let summaryCmd = commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "Summarize what is written in this screenshot."
                    : commandInput
                await runCommand(summaryCmd)
            }
        } catch {
            sonuReply = "OCR error: \(error.localizedDescription)"
        }
    }

    func runCommand(_ rawCommand: String) async {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        pollTask?.cancel()
        onDeviceTask?.cancel()
        await localLLM.cancelActiveGeneration()
        speech.stopSpeaking()
        activeGoal = trimmed
        steps = []
        waitingConfirmation = false
        isRunning = true
        taskStatus = "running"

        switch brainMode {
        case .onDeviceOffline:
            await runOnDeviceOffline(command: trimmed)
        case .onDeviceWDA:
            await runOnDeviceWDA(goal: trimmed)
        case .pcServer:
            await runOnPCServer(command: trimmed)
        }
    }

    private func speakAndMaybeResume(_ reply: String, openedExternalApp: Bool = false) {
        guard speakReplies else {
            if isLiveMode {
                Task { await beginListeningLoop() }
            }
            return
        }
        speech.speakEnglish(reply, localeId: speechMode.localeIdentifier) { [weak self] in
            guard let self, self.isLiveMode else { return }
            await self.beginListeningLoop()
        }
    }

    private func runOnDeviceOffline(command: String) async {
        sonuReply = "Thinking..."
        onDeviceTask = Task {
            do {
                let plan = try await localLLM.planOfflineAction(command: command, ocrText: pendingOCRText)
                pendingOCRText = ""
                let detail = await OfflineActionExecutor.execute(plan)
                let reply = plan.reply ?? detail
                let openedExternal = detail.hasPrefix("Executed ") || detail.hasPrefix("Opened ")
                self.steps = [
                    AgentStep(
                        step: 1,
                        app: "iPhone Offline",
                        action: plan.action,
                        thought: nil,
                        detail: detail,
                        replyHindi: reply
                    )
                ]
                self.sonuReply = reply
                self.taskStatus = "completed"
                self.isRunning = false
                self.speakAndMaybeResume(reply, openedExternalApp: openedExternal)
            } catch {
                self.isRunning = false
                self.taskStatus = "error"
                self.sonuReply = "Error: \(error.localizedDescription)"
            }
        }
    }

    private func runOnDeviceWDA(goal: String) async {
        sonuReply = "Running Skydive..."
        onDeviceTask = Task {
            var history: [String] = []
            let knownApps = ["whatsapp", "youtube", "safari", "settings", "messages", "phone", "camera", "photos", "maps", "clock", "notes", "spotify", "instagram"]
            let goalLower = goal.lowercased()
            do {
                for stepNum in 1...10 {
                    if Task.isCancelled { return }
                    let screen = try await directWDA.getCompactScreen(baseURL: wdaURL)

                    // Fast Step-1 shortcut: if still in Sonu and user named a known app, launch it directly
                    if stepNum == 1 && screen.appName.lowercased() == "sonu",
                       let targetApp = knownApps.first(where: { goalLower.contains("open \($0)") || goalLower.contains("launch \($0)") }) {
                        try await directWDA.launchApp(baseURL: wdaURL, app: targetApp)
                        let detail = "Opened \(targetApp)"
                        history.append("Step 1: open_app(\(targetApp))")
                        self.steps.append(AgentStep(step: 1, app: screen.appName, action: "open_app", thought: nil, detail: detail, replyHindi: nil))
                        // If goal was only opening the app, finish right away
                        let leftover = goalLower
                            .replacingOccurrences(of: "open \(targetApp)", with: "")
                            .replacingOccurrences(of: "launch \(targetApp)", with: "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if leftover.isEmpty {
                            let reply = "Opened \(targetApp.capitalized)."
                            self.sonuReply = reply
                            self.taskStatus = "completed"
                            self.isRunning = false
                            self.speakAndMaybeResume(reply)
                            return
                        }
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        continue
                    }

                    // Fast deterministic scroll check when user already opened the app
                    if history.count == 1 && (goalLower.hasSuffix("scroll down") || goalLower.hasSuffix("scroll up")) {
                        let dir = goalLower.hasSuffix("scroll up") ? "up" : "down"
                        try await directWDA.scroll(baseURL: wdaURL, direction: dir)
                        let reply = "Scrolled \(dir)."
                        self.steps.append(AgentStep(step: stepNum, app: screen.appName, action: "scroll", thought: nil, detail: reply, replyHindi: reply))
                        self.sonuReply = reply
                        self.taskStatus = "completed"
                        self.isRunning = false
                        self.speakAndMaybeResume(reply)
                        return
                    }

                    let plan = try await localLLM.planWDAStep(goal: goal, screenSummary: screen.summary, history: history)
                    let action = plan.action.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                    var detail = ""

                    switch action {
                    case "open_app":
                        let target = plan.app ?? ""
                        try await directWDA.launchApp(baseURL: wdaURL, app: target)
                        detail = "Opened \(target)"
                        history.append("Step \(stepNum): open_app(\(target))")
                    case "tap":
                        let (tx, ty) = resolveCoords(plan: plan, elements: screen.elements)
                        try await directWDA.tap(baseURL: wdaURL, x: tx, y: ty)
                        detail = "Tapped (\(tx), \(ty))"
                        history.append("Step \(stepNum): tap(\(tx), \(ty))")
                    case "type":
                        if let idx = plan.elementIndex, idx >= 0, idx < screen.elements.count {
                            let el = screen.elements[idx]
                            try await directWDA.tap(baseURL: wdaURL, x: el.cx, y: el.cy)
                            try? await Task.sleep(nanoseconds: 300_000_000)
                        }
                        let txt = plan.text ?? ""
                        try await directWDA.typeText(baseURL: wdaURL, text: txt, pressEnter: plan.pressEnter ?? false)
                        detail = "Typed \"\(txt)\""
                        history.append("Step \(stepNum): type(\"\(txt)\")")
                    case "scroll":
                        let dir = plan.direction ?? "down"
                        try await directWDA.scroll(baseURL: wdaURL, direction: dir)
                        detail = "Scrolled \(dir)"
                        history.append("Step \(stepNum): scroll(\(dir))")
                    case "home":
                        try await directWDA.pressHome(baseURL: wdaURL)
                        detail = "Home"
                        history.append("Step \(stepNum): home")
                    case "wait":
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        detail = "Waited"
                    default:
                        let reply = (plan.reply?.isEmpty == false) ? plan.reply! : "Done!"
                        self.steps.append(AgentStep(step: stepNum, app: screen.appName, action: "done", thought: nil, detail: "Completed", replyHindi: reply))
                        self.sonuReply = reply
                        self.taskStatus = "completed"
                        self.isRunning = false
                        self.speakAndMaybeResume(reply)
                        return
                    }

                    self.steps.append(AgentStep(step: stepNum, app: screen.appName, action: action, thought: nil, detail: detail, replyHindi: plan.reply))
                    try? await Task.sleep(nanoseconds: 800_000_000)
                }
                self.isRunning = false
                self.taskStatus = "completed"
                self.sonuReply = "Finished step limit."
            } catch {
                self.isRunning = false
                self.taskStatus = "error"
                self.sonuReply = "WDA/Model error: \(error.localizedDescription)"
            }
        }
    }

    private func resolveCoords(plan: WDAPlan, elements: [DirectUIElement]) -> (Int, Int) {
        if let idx = plan.elementIndex, idx >= 0, idx < elements.count {
            return (elements[idx].cx, elements[idx].cy)
        }
        return (plan.x ?? 195, plan.y ?? 422)
    }

    private func runOnPCServer(command: String) async {
        sonuReply = "Sending to PC server..."
        do {
            let started = try await client.sendCommand(baseURL: serverURL, command: command)
            currentTaskId = started.taskId
            startPolling(taskId: started.taskId)
        } catch {
            isRunning = false
            taskStatus = "error"
            sonuReply = "Cannot reach PC server."
            statusMessage = error.localizedDescription
        }
    }

    private func sendAudioToPC(audioURL: URL) async {
        pollTask?.cancel()
        isRunning = true
        taskStatus = "transcribing"
        sonuReply = "Transcribing audio on PC..."

        do {
            let started = try await client.sendVoice(baseURL: serverURL, audioFileURL: audioURL, language: "en")
            if !started.transcript.isEmpty {
                commandInput = started.transcript
                activeGoal = started.transcript
            }
            if started.taskId.isEmpty {
                isRunning = false
                taskStatus = "error"
                let msg = started.replyHindi ?? "Could not understand audio."
                sonuReply = msg
                speakAndMaybeResume(msg)
                return
            }
            currentTaskId = started.taskId
            startPolling(taskId: started.taskId)
        } catch {
            isRunning = false
            taskStatus = "error"
            sonuReply = "Audio upload error."
            statusMessage = error.localizedDescription
        }
    }

    func respondConfirmation(approved: Bool) async {
        guard let taskId = currentTaskId else { return }
        waitingConfirmation = false
        isRunning = true
        do {
            let res = try await client.confirmTask(baseURL: serverURL, taskId: taskId, approved: approved)
            if approved {
                currentTaskId = res.taskId
                startPolling(taskId: res.taskId)
            } else {
                isRunning = false
                taskStatus = "stopped"
                sonuReply = "Cancelled."
                speakAndMaybeResume(sonuReply)
            }
        } catch {
            isRunning = false
            sonuReply = "Confirmation error."
        }
    }

    func stopNow() async {
        pollTask?.cancel()
        onDeviceTask?.cancel()
        await localLLM.cancelActiveGeneration()
        if speech.isListening {
            _ = await speech.finishListening(mode: speechMode)
        }
        speech.stopSpeaking()
        isRunning = false
        waitingConfirmation = false
        taskStatus = "stopped"
        sonuReply = "Stopped."
        if brainMode == .pcServer {
            try? await client.stopAgent(baseURL: serverURL)
        }
    }

    private func startPolling(taskId: String) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    let state = try await self.client.fetchTask(baseURL: self.serverURL, taskId: taskId)
                    self.steps = state.steps
                    self.taskStatus = state.status
                    if !state.replyHindi.isEmpty {
                        self.sonuReply = state.replyHindi
                    }

                    if state.status == "waiting_confirmation" {
                        self.isRunning = false
                        self.waitingConfirmation = true
                        self.speakAndMaybeResume(self.sonuReply)
                        return
                    }

                    if state.status != "running" {
                        self.isRunning = false
                        self.waitingConfirmation = false
                        self.speakAndMaybeResume(self.sonuReply)
                        return
                    }
                } catch {
                    // Retry briefly on transient LAN hiccup
                }
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
        }
    }
}
