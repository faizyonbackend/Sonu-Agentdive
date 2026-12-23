import Foundation
import LLM

actor OfflineLLMActor {
    private let bot: LLM

    init(modelURL: URL, systemPrompt: String) throws {
        guard let loaded = LLM(from: modelURL, template: .chatML(systemPrompt)) else {
            throw NSError(
                domain: "SonuLLM",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Could not load GGUF model. Try re-downloading."]
            )
        }
        self.bot = loaded
    }

    func complete(prompt: String) async -> String {
        let formatted = bot.preprocess(prompt, [], .none)
        return await bot.getCompletion(from: formatted)
    }
}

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

    private var llmActor: OfflineLLMActor?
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
        let exists = FileManager.default.fileExists(atPath: localModelURL.path)
        isModelDownloaded = exists
        if exists {
            if isModelLoaded {
                modelStatusText = "On-Device Model Ready (100% Offline)"
            } else {
                modelStatusText = "Downloaded (~1 GB) — Tap Load or Send Command"
            }
        } else {
            modelStatusText = "Download Qwen 2.5 (1.5B) once (~986 MB) for 100% offline AI"
        }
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
        if FileManager.default.fileExists(atPath: localModelURL.path) {
            try FileManager.default.removeItem(at: localModelURL)
        }
        try FileManager.default.copyItem(at: pickedURL, to: localModelURL)
        llmActor = nil
        isModelLoaded = false
        refreshModelPresence()
    }

    private func ensureLoaded() async throws -> OfflineLLMActor {
        if let existing = llmActor {
            return existing
        }
        guard FileManager.default.fileExists(atPath: localModelURL.path) else {
            throw NSError(
                domain: "SonuLLM",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Offline model not downloaded yet. Open Model Setup to download (~986 MB) or import a .gguf file."]
            )
        }
        modelStatusText = "Loading Qwen 1.5B on A15 GPU..."
        let url = localModelURL
        let created = try await Task.detached(priority: .userInitiated) {
            try OfflineLLMActor(modelURL: url, systemPrompt: Self.offlineSystemPrompt)
        }.value

        self.llmActor = created
        self.isModelLoaded = true
        self.modelStatusText = "On-Device Model Ready (100% Offline)"
        return created
    }

    func planOfflineAction(command: String, ocrText: String = "") async throws -> OfflinePlan {
        let actor = try await ensureLoaded()
        let contextPart = ocrText.isEmpty ? "" : "\nScreen OCR Text:\n\(ocrText.prefix(1200))\n"
        let prompt = """
        User Command: \(command)
        \(contextPart)
        Return ONLY valid JSON:
        {"action":"chat|whatsapp|call|sms|youtube|maps|safari|settings|shortcut","target":"phone number, shortcut name, or URL","query":"search query if youtube/maps/safari","message":"message text if whatsapp/sms","reply_hindi":"friendly 1-2 sentence reply in Hindi Devanagari"}
        """
        let raw = await actor.complete(prompt: prompt)
        if let data = Self.extractJSONData(from: raw),
           let plan = try? JSONDecoder().decode(OfflinePlan.self, from: data) {
            return plan
        }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return OfflinePlan(action: "chat", target: nil, query: nil, message: nil, replyHindi: cleaned.isEmpty ? "मैं तैयार हूँ।" : cleaned)
    }

    func planWDAStep(goal: String, screenSummary: String, history: [String]) async throws -> WDAPlan {
        let actor = try await ensureLoaded()
        let hist = history.isEmpty ? "(none)" : history.suffix(5).joined(separator: "\n")
        let prompt = """
        You are Sonu (सोनू) controlling an iPhone screen.
        Goal: \(goal)
        Previous steps:
        \(hist)
        Current screen:
        \(screenSummary)

        Return ONLY valid JSON:
        {"action":"open_app|tap|type|scroll|home|wait|done","app":"whatsapp|youtube|safari|settings|messages|phone|camera|photos|maps|clock|notes|spotify|instagram","element_index":0,"x":null,"y":null,"text":"text","press_enter":false,"direction":"down|up|left|right","reply_hindi":"short Hindi reply"}
        """
        let raw = await actor.complete(prompt: prompt)
        if let data = Self.extractJSONData(from: raw),
           let plan = try? JSONDecoder().decode(WDAPlan.self, from: data) {
            return plan
        }
        return WDAPlan(action: "done", app: nil, elementIndex: nil, x: nil, y: nil, text: nil, pressEnter: nil, direction: nil, replyHindi: "स्क्रीन समझने में दिक्कत आई, कृपया दोबारा बोलें।")
    }

    private static let offlineSystemPrompt = """
    You are "Sonu" (सोनू), a warm, fast personal AI agent on the user's iPhone 13.
    You understand Hindi, Hinglish (Hindi in English letters), and English.
    Always write `reply_hindi` in natural Devanagari Hindi (keeping app names like WhatsApp, YouTube, Settings in English).
    When outputting JSON, output ONLY raw JSON with no markdown or extra text.
    """

    private static func extractJSONData(from text: String) -> Data? {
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
                self.modelStatusText = "Save failed: \(error.localizedDescription)"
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
