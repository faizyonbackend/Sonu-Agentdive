import Foundation
import SonuLlama

@MainActor
final class LocalLLMService: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var isModelDownloaded = false
    @Published var isModelLoaded = false
    @Published var isDownloading = false
    @Published var downloadProgress: Double = 0
    @Published var modelStatusText = "Model not downloaded"

    static let defaultModelFilename = "qwen2.5-1.5b-instruct-q4_k_m.gguf"
    static let defaultModelURLString =
        "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf"

    private var engine: SonuLlamaEngine?
    private var downloadTask: URLSessionDownloadTask?
    private lazy var downloadSession: URLSession = {
        URLSession(configuration: .default, delegate: self, delegateQueue: .main)
    }()

    var localModelURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(Self.defaultModelFilename)
    }

    override init() {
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
                ? "Qwen 1.5B Loaded (\(mb) MB, 100% Offline)"
                : "Qwen 1.5B Verified (\(mb) MB) — Ready"
        } catch {
            isModelDownloaded = false
            isModelLoaded = false
            if FileManager.default.fileExists(atPath: localModelURL.path) {
                modelStatusText = "Invalid/incomplete GGUF file — Tap Delete & Re-download"
            } else {
                modelStatusText = "Download Qwen 2.5 (1.5B, ~986 MB) once for offline AI chat"
            }
        }
    }

    func deleteModel() {
        engine = nil
        isModelLoaded = false
        try? FileManager.default.removeItem(at: localModelURL)
        refreshModelPresence()
    }

    func startDownload() {
        guard !isDownloading, let url = URL(string: Self.defaultModelURLString) else { return }
        isDownloading = true
        downloadProgress = 0
        modelStatusText = "Downloading Qwen 2.5 1.5B (~986 MB)..."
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
        modelStatusText = "Loading Qwen 1.5B into memory..."
        let url = localModelURL
        let created = try await Task.detached(priority: .userInitiated) {
            try SonuLlamaEngine(modelURL: url, contextSize: 1024, batchSize: 512)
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
        // 1. Instant deterministic task routing for phone actions (0ms, works even before LLM loads)
        if ocrText.isEmpty, let routed = IntentRouter.route(command: command) {
            return routed
        }

        // 2. Real on-device Qwen 1.5B inference for Hindi chat, writing, Q&A, and OCR analysis
        let llm = try await ensureLoaded()
        let userPrompt: String
        if !ocrText.isEmpty {
            userPrompt = """
            Screenshot text:
            \(ocrText.prefix(1200))

            User question: \(command)
            Answer clearly in natural Hindi (Devanagari) in 2-4 short sentences.
            """
        } else {
            userPrompt = command
        }

        let reply = try await llm.generate(
            systemPrompt: Self.chatSystemPrompt,
            userPrompt: userPrompt,
            maxNewTokens: 200,
            temperature: 0.35
        )

        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SonuLlamaError.decodeFailed(-99)
        }
        return OfflinePlan(action: "chat", target: nil, query: nil, message: nil, replyHindi: trimmed)
    }

    func planWDAStep(goal: String, screenSummary: String, history: [String]) async throws -> WDAPlan {
        let llm = try await ensureLoaded()
        let hist = history.isEmpty ? "(none)" : history.suffix(5).joined(separator: "\n")
        let prompt = """
        Goal: \(goal)
        Previous steps:
        \(hist)
        Current screen:
        \(screenSummary)

        Return ONLY valid JSON:
        {"action":"open_app|tap|type|scroll|home|wait|done","app":"whatsapp|youtube|safari|settings|messages|phone|camera|photos|maps|clock|notes|spotify|instagram","element_index":0,"x":null,"y":null,"text":"text","press_enter":false,"direction":"down|up|left|right","reply_hindi":"short Hindi reply"}
        """
        let raw = try await llm.generate(
            systemPrompt: Self.wdaSystemPrompt,
            userPrompt: prompt,
            maxNewTokens: 160,
            temperature: 0.15
        )
        if let data = Self.extractJSONData(from: raw),
           let plan = try? JSONDecoder().decode(WDAPlan.self, from: data) {
            return plan
        }
        return WDAPlan(
            action: "done",
            app: nil,
            elementIndex: nil,
            x: nil,
            y: nil,
            text: nil,
            pressEnter: nil,
            direction: nil,
            replyHindi: raw.isEmpty ? "स्क्रीन एक्शन JSON नहीं बन पाया।" : raw
        )
    }

    private static let chatSystemPrompt = """
    You are "Sonu" (सोनू), a helpful, smart personal AI assistant on the user's iPhone 13.
    The user speaks in Hindi, Hinglish (Hindi in English letters), or English.
    Always respond concisely and naturally in Hindi (Devanagari script, keeping English words like WhatsApp, YouTube, iPhone as-is).
    Never say "मैं तैयार हूँ" as a placeholder — actually answer the user's question or request directly.
    """

    private static let wdaSystemPrompt = """
    You are "Sonu" (सोनू) controlling an iPhone screen.
    Output ONLY a single valid JSON object with no markdown fences or extra commentary.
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
            self.modelStatusText = "Downloading Qwen 1.5B: \(mb) / \(totalMb) MB"
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let dest = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Self.defaultModelFilename)
        do {
            try SonuLlamaEngine.validateGGUF(at: location)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: location, to: dest)
            Task { @MainActor in
                self.isDownloading = false
                self.downloadProgress = 1.0
                self.refreshModelPresence()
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
        Task { @MainActor in
            self.isDownloading = false
            self.modelStatusText = "Download error: \(error.localizedDescription)"
        }
    }
}
