import Foundation

enum AgentBrainMode: String, CaseIterable, Identifiable {
    case onDeviceOffline = "on_device_offline"
    case onDeviceWDA = "on_device_wda"
    case pcServer = "pc_server"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .onDeviceOffline:
            return "100% Offline iPhone (No PC Needed)"
        case .onDeviceWDA:
            return "iPhone AI + Skydive WDA (Zero PC AI)"
        case .pcServer:
            return "Windows PC Server (Ollama)"
        }
    }
}

enum SpeechInputMode: String, CaseIterable, Identifiable {
    case iosHindi = "ios_hi"
    case iosHinglish = "ios_en_in"
    case pcWhisper = "pc_whisper"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .iosHindi:
            return "iPhone Hindi (Offline & Fastest)"
        case .iosHinglish:
            return "iPhone Hinglish (en-IN Offline)"
        case .pcWhisper:
            return "PC Whisper (Requires PC Server)"
        }
    }

    var localeIdentifier: String {
        switch self {
        case .iosHindi: return "hi-IN"
        case .iosHinglish: return "en-IN"
        case .pcWhisper: return "hi-IN"
        }
    }
}

struct OfflinePlan: Decodable {
    let action: String
    let target: String?
    let query: String?
    let message: String?
    let replyHindi: String?

    enum CodingKeys: String, CodingKey {
        case action, target, query, message
        case replyHindi = "reply_hindi"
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
    let replyHindi: String?

    enum CodingKeys: String, CodingKey {
        case action, app, x, y, text, direction
        case elementIndex = "element_index"
        case pressEnter = "press_enter"
        case replyHindi = "reply_hindi"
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
