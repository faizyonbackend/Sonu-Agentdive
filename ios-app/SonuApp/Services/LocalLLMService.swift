import Foundation
import SonuLlama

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
    private var activeDownloadDest: URL?
    private lazy var downloadSession: URLSession = {
        URLSession(configuration: .default, delegate: self, delegateQueue: .main)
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
        activeDownloadDest = localModelURL
        modelStatusText = "Downloading \(selectedModel.title)..."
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
        // 1. Instant deterministic task routing (0ms, works even before model loads)
        if ocrText.isEmpty, let routed = IntentRouter.route(command: command) {
            return routed
        }

        // 2. Fast English on-device Qwen inference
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
        let hist = history.isEmpty ? "(none)" : history.suffix(4).joined(separator: "\n")
        let prompt = """
        Goal: \(goal)
        Previous steps:
        \(hist)
        Current screen:
        \(screenSummary)

        Return ONLY valid JSON:
        {"action":"open_app|tap|type|scroll|home|wait|done","app":"whatsapp|youtube|safari|settings|messages|phone|camera|photos|maps|clock|notes|spotify|instagram","element_index":0,"x":null,"y":null,"text":"text","press_enter":false,"direction":"down|up|left|right","reply":"short reply"}
        """
        let raw = try await llm.generate(
            systemPrompt: Self.wdaSystemPrompt,
            userPrompt: prompt,
            maxNewTokens: 120,
            temperature: 0.15
        )
        if let data = Self.extractJSONData(from: raw),
           let plan = try? JSONDecoder().decode(WDAPlan.self, from: data) {
            return plan
        }
        return WDAPlan(action: "done", reply: raw.isEmpty ? "Could not parse screen action." : raw)
    }

    private static let englishChatSystemPrompt = """
    You are Sonu, a fast, helpful personal AI assistant running locally on the user's iPhone 13.
    Respond directly in clear, concise English (1-3 short sentences). Do not repeat the user's question.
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
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in
            self.downloadProgress = ratio
            let mb = totalBytesWritten / (1024 * 1024)
            let totalMb = totalBytesExpectedToWrite / (1024 * 1024)
            self.modelStatusText = "Downloading: \(mb) / \(totalMb) MB"
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        Task { @MainActor in
            let dest = self.activeDownloadDest ?? self.localModelURL
            do {
                try SonuLlamaEngine.validateGGUF(at: location)
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.moveItem(at: location, to: dest)
                self.isDownloading = false
                self.downloadProgress = 1.0
                self.refreshModelPresence()
                self.preloadIfReady()
            } catch {
                self.isDownloading = false
                self.modelStatusText = "Download invalid: \(error.localizedDescription)"
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor in
            self.isDownloading = false
            self.modelStatusText = "Download error: \(error.localizedDescription)"
        }
    }
}
