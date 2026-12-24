import Foundation

enum AgentBrainMode: String, CaseIterable, Identifiable {
    case onDeviceOffline = "on_device_offline"
    case onDeviceWDA = "on_device_wda"
    case pcServer = "pc_server"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .onDeviceOffline:
            return "Offline iPhone (No PC)"
        case .onDeviceWDA:
            return "iPhone AI + Skydive WDA"
        case .pcServer:
            return "Windows PC Server"
        }
    }
}

enum LocalModelOption: String, CaseIterable, Identifiable {
    case qwen05B = "qwen2.5-0.5b"
    case qwen15B = "qwen2.5-1.5b"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .qwen05B: return "Qwen 2.5 0.5B (Fastest, 398 MB)"
        case .qwen15B: return "Qwen 2.5 1.5B (Smarter, 986 MB)"
        }
    }

    var filename: String {
        switch self {
        case .qwen05B: return "qwen2.5-0.5b-instruct-q4_k_m.gguf"
        case .qwen15B: return "qwen2.5-1.5b-instruct-q4_k_m.gguf"
        }
    }

    var downloadURL: String {
        switch self {
        case .qwen05B:
            return "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf"
        case .qwen15B:
            return "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf"
        }
    }

    var sizeLabel: String {
        switch self {
        case .qwen05B: return "~398 MB"
        case .qwen15B: return "~986 MB"
        }
    }
}

enum SpeechInputMode: String, CaseIterable, Identifiable {
    case englishUS = "en-US"
    case englishIN = "en-IN"
    case pcWhisper = "pc_whisper"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .englishUS:
            return "English (Fast & Accurate)"
        case .englishIN:
            return "English (India Accent)"
        case .pcWhisper:
            return "PC Whisper (Server)"
        }
    }

    var localeIdentifier: String {
        switch self {
        case .englishUS: return "en-US"
        case .englishIN: return "en-IN"
        case .pcWhisper: return "en-US"
        }
    }
}

struct OfflinePlan: Decodable {
    let action: String
    let target: String?
    let query: String?
    let message: String?
    let reply: String?

    enum CodingKeys: String, CodingKey {
        case action, target, query, message
        case reply
        case replyHindi = "reply_hindi"
    }

    init(action: String, target: String? = nil, query: String? = nil, message: String? = nil, reply: String? = nil) {
        self.action = action
        self.target = target
        self.query = query
        self.message = message
        self.reply = reply
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(String.self, forKey: .action)
        target = try c.decodeIfPresent(String.self, forKey: .target)
        query = try c.decodeIfPresent(String.self, forKey: .query)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        reply = try c.decodeIfPresent(String.self, forKey: .reply)
            ?? (try c.decodeIfPresent(String.self, forKey: .replyHindi))
    }
}

struct WDAPlan: Decodable {
    let action: String
    let app: String?
    let elementIndex: Int?
    let x: Int?
    let y: Int?
    let text: String?
    let pressEnter: Bool?
    let direction: String?
    let reply: String?

    enum CodingKeys: String, CodingKey {
        case action, app, x, y, text, direction, reply
        case elementIndex = "element_index"
        case pressEnter = "press_enter"
        case replyHindi = "reply_hindi"
    }

    init(
        action: String,
        app: String? = nil,
        elementIndex: Int? = nil,
        x: Int? = nil,
        y: Int? = nil,
        text: String? = nil,
        pressEnter: Bool? = nil,
        direction: String? = nil,
        reply: String? = nil
    ) {
        self.action = action
        self.app = app
        self.elementIndex = elementIndex
        self.x = x
        self.y = y
        self.text = text
        self.pressEnter = pressEnter
        self.direction = direction
        self.reply = reply
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(String.self, forKey: .action)
        app = try c.decodeIfPresent(String.self, forKey: .app)
        elementIndex = try c.decodeIfPresent(Int.self, forKey: .elementIndex)
        x = try c.decodeIfPresent(Int.self, forKey: .x)
        y = try c.decodeIfPresent(Int.self, forKey: .y)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        pressEnter = try c.decodeIfPresent(Bool.self, forKey: .pressEnter)
        direction = try c.decodeIfPresent(String.self, forKey: .direction)
        reply = try c.decodeIfPresent(String.self, forKey: .reply)
            ?? (try c.decodeIfPresent(String.self, forKey: .replyHindi))
    }
}

struct ServerStatusResponse: Codable {
    struct OllamaInfo: Codable {
        let reachable: Bool
        let models: [String]?
        let error: String?
    }

    struct WDAInfo: Codable {
        let reachable: Bool
        let state: String?
        let error: String?
    }

    let agent: String
    let ollama: OllamaInfo
    let wda: WDAInfo
    let textModel: String
    let visionModel: String

    enum CodingKeys: String, CodingKey {
        case agent, ollama, wda
        case textModel = "text_model"
        case visionModel = "vision_model"
    }
}

struct CommandStartResponse: Codable {
    let taskId: String
    let goal: String?
    let status: String

    enum CodingKeys: String, CodingKey {
        case taskId = "task_id"
        case goal, status
    }
}

struct VoiceStartResponse: Codable {
    let transcript: String
    let taskId: String
    let status: String
    let replyHindi: String?

    enum CodingKeys: String, CodingKey {
        case transcript
        case taskId = "task_id"
        case status
        case replyHindi = "reply_hindi"
    }
}

struct AgentStep: Codable, Identifiable {
    var id: Int { step }
    let step: Int
    let app: String?
    let action: String
    let thought: String?
    let detail: String?
    let replyHindi: String?

    enum CodingKeys: String, CodingKey {
        case step, app, action, thought, detail
        case replyHindi = "reply_hindi"
    }
}

struct TaskStatusResponse: Codable {
    let taskId: String
    let goal: String
    let status: String
    let steps: [AgentStep]
    let replyHindi: String
    let error: String

    enum CodingKeys: String, CodingKey {
        case taskId = "task_id"
        case goal, status, steps, error
        case replyHindi = "reply_hindi"
    }
}
