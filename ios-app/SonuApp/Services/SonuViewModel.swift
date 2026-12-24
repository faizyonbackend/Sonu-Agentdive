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
        didSet { UserDefaults.standard.set(speechMode.rawValue, forKey: "sonu_speech_mode") }
    }
    @Published var speakReplies: Bool {
        didSet { UserDefaults.standard.set(speakReplies, forKey: "sonu_speak_replies") }
    }

    @Published var commandInput = ""
    @Published var activeGoal = ""
    @Published var taskStatus = "idle"
    @Published var steps: [AgentStep] = []
    @Published var sonuReply = "नमस्ते! मैं सोनू हूँ। नीचे बोलें या लिखें (जैसे: 'WhatsApp kholo' या कोई सवाल पूछें)।"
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

    init() {
        let savedBrain = UserDefaults.standard.string(forKey: "sonu_brain_mode") ?? AgentBrainMode.onDeviceOffline.rawValue
        self.brainMode = AgentBrainMode(rawValue: savedBrain) ?? .onDeviceOffline
        self.serverURL = UserDefaults.standard.string(forKey: "sonu_server_url") ?? "http://192.168.1.100:8765"
        self.wdaURL = UserDefaults.standard.string(forKey: "sonu_wda_url") ?? "http://127.0.0.1:8100"
        let savedSpeech = UserDefaults.standard.string(forKey: "sonu_speech_mode") ?? SpeechInputMode.iosHindi.rawValue
        self.speechMode = SpeechInputMode(rawValue: savedSpeech) ?? .iosHindi
        if UserDefaults.standard.object(forKey: "sonu_speak_replies") == nil {
            self.speakReplies = true
        } else {
            self.speakReplies = UserDefaults.standard.bool(forKey: "sonu_speak_replies")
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
                : "Phone Actions Ready (Download Qwen 1.5B for AI Chat)"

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

    func handlePickedScreenshot(_ image: UIImage) async {
        sonuReply = "स्क्रीनशॉट पढ़ रहा हूँ (ऑफलाइन OCR)..."
        do {
            let text = try await OfflineActionExecutor.recognizeText(from: image)
            pendingOCRText = text
            if text.isEmpty {
                sonuReply = "इस इमेज में कोई साफ़ टेक्स्ट नहीं मिला।"
            } else {
                let summaryCmd = commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "इस स्क्रीनशॉट में क्या लिखा है हिंदी में संक्षेप में बताओ।"
                    : commandInput
                await runCommand(summaryCmd)
            }
        } catch {
            sonuReply = "OCR में दिक्कत आई: \(error.localizedDescription)"
        }
    }

    func toggleVoice() async {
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
                sonuReply = "आवाज़ साफ़ सुनाई नहीं दी — माइक दबाकर स्पष्ट बोलें या Hinglish मोड ट्राई करें।"
            }
        } else {
            await speech.startListening(mode: speechMode)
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

    private func runOnDeviceOffline(command: String) async {
        sonuReply = "सोनू काम कर रहा है..."
        onDeviceTask = Task {
            do {
                let plan = try await localLLM.planOfflineAction(command: command, ocrText: pendingOCRText)
                pendingOCRText = ""
                let detail = await OfflineActionExecutor.execute(plan)
                let reply = plan.replyHindi ?? detail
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
                if self.speakReplies { self.speech.speakHindi(reply) }
            } catch {
                self.isRunning = false
                self.taskStatus = "error"
                self.sonuReply = "त्रुटि: \(error.localizedDescription)"
            }
        }
    }

    private func runOnDeviceWDA(goal: String) async {
        sonuReply = "Skydive शुरू हो रहा है..."
        onDeviceTask = Task {
            var history: [String] = []
            do {
                for stepNum in 1...10 {
                    if Task.isCancelled { return }
                    let screen = try await directWDA.getCompactScreen(baseURL: wdaURL)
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
                        let reply = (plan.replyHindi?.isEmpty == false) ? plan.replyHindi! : "काम पूरा हो गया!"
                        self.steps.append(AgentStep(step: stepNum, app: screen.appName, action: "done", thought: nil, detail: "Completed", replyHindi: reply))
                        self.sonuReply = reply
                        self.taskStatus = "completed"
                        self.isRunning = false
                        if self.speakReplies { self.speech.speakHindi(reply) }
                        return
                    }

                    self.steps.append(AgentStep(step: stepNum, app: screen.appName, action: action, thought: nil, detail: detail, replyHindi: plan.replyHindi))
                    try? await Task.sleep(nanoseconds: 800_000_000)
                }
                self.isRunning = false
                self.taskStatus = "completed"
                self.sonuReply = "तय स्टेप्स पूरे हो गए।"
            } catch {
                self.isRunning = false
                self.taskStatus = "error"
                self.sonuReply = "WDA/मॉडल त्रुटि: \(error.localizedDescription)"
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
        sonuReply = "PC सर्वर पर भेज रहा हूँ..."
        do {
            let started = try await client.sendCommand(baseURL: serverURL, command: command)
            currentTaskId = started.taskId
            startPolling(taskId: started.taskId)
        } catch {
            isRunning = false
            taskStatus = "error"
            sonuReply = "PC सर्वर से कनेक्ट नहीं हो पाया।"
            statusMessage = error.localizedDescription
        }
    }

    private func sendAudioToPC(audioURL: URL) async {
        pollTask?.cancel()
        isRunning = true
        taskStatus = "transcribing"
        sonuReply = "आपकी आवाज़ समझ रहा हूँ..."

        do {
            let started = try await client.sendVoice(baseURL: serverURL, audioFileURL: audioURL, language: "hi")
            if !started.transcript.isEmpty {
                commandInput = started.transcript
                activeGoal = started.transcript
            }
            if started.taskId.isEmpty {
                isRunning = false
                taskStatus = "error"
                let msg = started.replyHindi ?? "आवाज़ समझ नहीं आई।"
                sonuReply = msg
                if speakReplies { speech.speakHindi(msg) }
                return
            }
            currentTaskId = started.taskId
            startPolling(taskId: started.taskId)
        } catch {
            isRunning = false
            taskStatus = "error"
            sonuReply = "ऑडियो भेजने में दिक्कत आई।"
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
                sonuReply = "ठीक है, मैंने रद्द कर दिया।"
                if speakReplies { speech.speakHindi(sonuReply) }
            }
        } catch {
            isRunning = false
            sonuReply = "कन्फर्मेशन भेजने में त्रुटि।"
        }
    }

    func stopNow() async {
        pollTask?.cancel()
        onDeviceTask?.cancel()
        await localLLM.cancelActiveGeneration()
        speech.stopSpeaking()
        isRunning = false
        waitingConfirmation = false
        taskStatus = "stopped"
        sonuReply = "ठीक है, मैं रुक गया हूँ।"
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
                        if self.speakReplies { self.speech.speakHindi(self.sonuReply) }
                        return
                    }

                    if state.status != "running" {
                        self.isRunning = false
                        self.waitingConfirmation = false
                        if self.speakReplies { self.speech.speakHindi(self.sonuReply) }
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
