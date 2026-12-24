import Foundation
import SonuLlama

private final class DownloadDestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var dest: URL?

    func set(_ url: URL) {
        lock.withLock { dest = url }
    }

    func get() -> URL? {
        lock.withLock { dest }
    }
}

@MainActor
final class LocalLLMService: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var selectedModel: LocalModelOption {
        didSet {
            UserDefaults.standard.set(selectedModel.rawValue, forKey: "sonu_local_model")
            engine = nil
            isModelLoaded = false
            refreshModelPresence()
        }
    }
    @Published var isModelDownloaded = false
    @Published var isModelLoaded = false
    @Published var isDownloading = false
    @Published var downloadProgress: Double = 0
    @Published var modelStatusText = "Model not downloaded"

    private var engine: SonuLlamaEngine?
    private var downloadTask: URLSessionDownloadTask?
    private let destBox = DownloadDestBox()
    private lazy var downloadSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 1800
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    var localModelURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(selectedModel.filename)
    }

    override init() {
        let saved = UserDefaults.standard.string(forKey: "sonu_local_model") ?? LocalModelOption.qwen05B.rawValue
        self.selectedModel = LocalModelOption(rawValue: saved) ?? .qwen05B
        super.init()
        refreshModelPresence()
    }

    func refreshModelPresence() {
        do {
            try SonuLlamaEngine.validateGGUF(at: localModelURL)
            isModelDownloaded = true
            let attrs = try? FileManager.default.attributesOfItem(atPath: localModelURL.path)
            let mb = ((attrs?[.size] as? NSNumber)?.int64Value ?? 0) / (1024 * 1024)
            modelStatusText = isModelLoaded
                ? "\(selectedModel.title) Loaded (\(mb) MB)"
                : "\(selectedModel.title) Ready (\(mb) MB)"
        } catch {
            isModelDownloaded = false
            isModelLoaded = false
            if FileManager.default.fileExists(atPath: localModelURL.path) {
                modelStatusText = "Incomplete GGUF file — Tap Delete & Re-download"
            } else {
                modelStatusText = "Download \(selectedModel.title) once for offline AI chat"
            }
        }
    }

    func preloadIfReady() {
        guard isModelDownloaded, !isModelLoaded else { return }
        Task {
            _ = try? await ensureLoaded()
        }
    }

    func deleteModel() {
        engine = nil
        isModelLoaded = false
        try? FileManager.default.removeItem(at: localModelURL)
        refreshModelPresence()
    }

    func startDownload() {
        guard !isDownloading, let url = URL(string: selectedModel.downloadURL) else { return }
        isDownloading = true
        downloadProgress = 0
        let dest = localModelURL
        destBox.set(dest)
        modelStatusText = "Connecting to Hugging Face..."
        downloadTask = downloadSession.downloadTask(with: url)
        downloadTask?.resume()
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        isDownloading = false
        refreshModelPresence()
    }

    func importLocalGGUF(from pickedURL: URL) throws {
        let accessing = pickedURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { pickedURL.stopAccessingSecurityScopedResource() }
        }
        try SonuLlamaEngine.validateGGUF(at: pickedURL)
        if FileManager.default.fileExists(atPath: localModelURL.path) {
            try FileManager.default.removeItem(at: localModelURL)
        }
        try FileManager.default.copyItem(at: pickedURL, to: localModelURL)
        engine = nil
        isModelLoaded = false
        refreshModelPresence()
    }

    func ensureLoaded() async throws -> SonuLlamaEngine {
        if let existing = engine {
            return existing
        }
        try SonuLlamaEngine.validateGGUF(at: localModelURL)
        modelStatusText = "Loading \(selectedModel.title)..."
        let url = localModelURL
        let created = try await Task.detached(priority: .userInitiated) {
            try SonuLlamaEngine(modelURL: url, contextSize: 768, batchSize: 512)
        }.value

        self.engine = created
        self.isModelLoaded = true
        refreshModelPresence()
        return created
    }

    func cancelActiveGeneration() async {
        await engine?.cancel()
    }

    func planOfflineAction(command: String, ocrText: String = "") async throws -> OfflinePlan {
        if ocrText.isEmpty, let routed = IntentRouter.route(command: command) {
            return routed
        }

        let llm = try await ensureLoaded()
        if !ocrText.isEmpty {
            let prompt = """
            Screenshot text:
            \(ocrText.prefix(1000))

            Question: \(command)
            Answer clearly in 1-3 short English sentences.
            """
            let reply = try await llm.generate(
                systemPrompt: Self.englishChatSystemPrompt,
                userPrompt: prompt,
                maxNewTokens: 120,
                temperature: 0.3
            )
            let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw SonuLlamaError.decodeFailed(-99) }
            return OfflinePlan(action: "chat", reply: trimmed)
        }

        let reply = try await llm.generate(
            systemPrompt: Self.englishChatSystemPrompt,
            userPrompt: command,
            maxNewTokens: 120,
            temperature: 0.3
        )
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SonuLlamaError.decodeFailed(-99)
        }
        return OfflinePlan(action: "chat", reply: trimmed)
    }

    func planWDAStep(goal: String, screenSummary: String, history: [String]) async throws -> WDAPlan {
        let llm = try await ensureLoaded()
        let hist = history.isEmpty ? "none" : history.suffix(3).joined(separator: "; ")
        let prompt = """
        Examples:
        Goal: Open Settings and tap Wi-Fi | Active App: Sonu -> {"action":"open_app","app":"settings","reply":"Opening Settings."}
        Goal: Open Settings and tap Wi-Fi | Active App: Settings, [4] Cell "Wi-Fi" -> {"action":"tap","element_index":4,"reply":"Tapping Wi-Fi."}
        Goal: Scroll down -> {"action":"scroll","direction":"down","reply":"Scrolling down."}
        Goal: Go home -> {"action":"home","reply":"Going to Home screen."}

        Now decide the NEXT single step for:
        Goal: \(goal)
        Previous steps: \(hist)
        \(screenSummary)

        Output ONE JSON object only:
        """
        let raw = try await llm.generate(
            systemPrompt: Self.wdaSystemPrompt,
            userPrompt: prompt,
            maxNewTokens: 90,
            temperature: 0.1
        )
        if let data = Self.extractJSONData(from: raw),
           let plan = try? JSONDecoder().decode(WDAPlan.self, from: data) {
            let cleanReply = (plan.reply?.lowercased() == "short reply") ? nil : plan.reply
            return WDAPlan(
                action: plan.action,
                app: plan.app,
                elementIndex: plan.elementIndex,
                x: plan.x,
                y: plan.y,
                text: plan.text,
                pressEnter: plan.pressEnter,
                direction: plan.direction,
                reply: cleanReply
            )
        }
        return WDAPlan(action: "done", reply: raw.isEmpty ? "Could not parse screen action." : raw)
    }

    nonisolated static func persistDownloadedFile(from tempLocation: URL, to destination: URL) throws {
        try SonuLlamaEngine.validateGGUF(at: tempLocation)
        let dir = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: tempLocation, to: destination)
    }

    private static let englishChatSystemPrompt = """
    You are Sonu, a fast, helpful personal AI assistant running locally on the user's iPhone 13.
    Respond directly in clear, concise English (1-2 short sentences). Do not repeat the user's question.
    """

    private static let wdaSystemPrompt = """
    You are Sonu controlling an iPhone screen. Output ONLY a single valid JSON object.
    """

    nonisolated static func extractJSONData(from text: String) -> Data? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              start <= end else {
            return nil
        }
        return String(text[start...end]).data(using: .utf8)
    }

    // MARK: - URLSessionDownloadDelegate

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let mb = totalBytesWritten / (1024 * 1024)
        if totalBytesExpectedToWrite > 0 {
            let ratio = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            let totalMb = totalBytesExpectedToWrite / (1024 * 1024)
            Task { @MainActor in
                self.downloadProgress = ratio
                self.modelStatusText = "Downloading: \(mb) / \(totalMb) MB"
            }
        } else {
            Task { @MainActor in
                self.modelStatusText = "Downloading: \(mb) MB..."
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // CRITICAL: iOS deletes `location` as soon as this delegate method returns,
        // so we MUST validate and move the file SYNCHRONOUSLY before dispatching to @MainActor.
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let code = http.statusCode
            Task { @MainActor in
                self.isDownloading = false
                self.modelStatusText = "Download failed (HTTP \(code)). Try again."
            }
            return
        }

        let fallbackDocs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(LocalModelOption.qwen05B.filename)
        let dest = destBox.get() ?? fallbackDocs

        do {
            try Self.persistDownloadedFile(from: location, to: dest)
            Task { @MainActor in
                self.isDownloading = false
                self.downloadProgress = 1.0
                self.refreshModelPresence()
                self.preloadIfReady()
            }
        } catch {
            Task { @MainActor in
                self.isDownloading = false
                self.modelStatusText = "Download invalid: \(error.localizedDescription)"
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            return
        }
        Task { @MainActor in
            self.isDownloading = false
            self.modelStatusText = "Download error: \(error.localizedDescription)"
        }
    }
}
