import Foundation

enum ServerClientError: LocalizedError {
    case invalidURL
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "PC Server URL is invalid. Check Settings."
        case .badResponse(let msg):
            return msg
        }
    }
}

final class ServerClient {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: config)
    }

    private func makeURL(base: String, path: String) throws -> URL {
        let cleanBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(cleanBase)\(path)") else {
            throw ServerClientError.invalidURL
        }
        return url
    }

    func fetchStatus(baseURL: String) async throws -> ServerStatusResponse {
        let url = try makeURL(base: baseURL, path: "/api/status")
        let (data, response) = try await session.data(from: url)
        try validate(response: response, data: data)
        return try JSONDecoder().decode(ServerStatusResponse.self, from: data)
    }

    func sendCommand(baseURL: String, command: String) async throws -> CommandStartResponse {
        let url = try makeURL(base: baseURL, path: "/api/command")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["command": command])
        let (data, response) = try await session.data(for: req)
        try validate(response: response, data: data)
        return try JSONDecoder().decode(CommandStartResponse.self, from: data)
    }

    func sendVoice(baseURL: String, audioFileURL: URL, language: String = "hi") async throws -> VoiceStartResponse {
        let url = try makeURL(base: baseURL, path: "/api/voice")
        let boundary = "Boundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let audioData = try Data(contentsOf: audioFileURL)
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"language\"\r\n\r\n".data(using: .utf8)!)
        body.append("\(language)\r\n".data(using: .utf8)!)

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"audio\"; filename=\"voice.m4a\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/m4a\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        req.httpBody = body
        let (data, response) = try await session.data(for: req)
        try validate(response: response, data: data)
        return try JSONDecoder().decode(VoiceStartResponse.self, from: data)
    }

    func fetchTask(baseURL: String, taskId: String) async throws -> TaskStatusResponse {
        let url = try makeURL(base: baseURL, path: "/api/task/\(taskId)")
        let (data, response) = try await session.data(from: url)
        try validate(response: response, data: data)
        return try JSONDecoder().decode(TaskStatusResponse.self, from: data)
    }

    func confirmTask(baseURL: String, taskId: String, approved: Bool) async throws -> CommandStartResponse {
        let url = try makeURL(base: baseURL, path: "/api/confirm")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = ["task_id": taskId, "approved": approved]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await session.data(for: req)
        try validate(response: response, data: data)
        return try JSONDecoder().decode(CommandStartResponse.self, from: data)
    }

    func stopAgent(baseURL: String) async throws {
        let url = try makeURL(base: baseURL, path: "/api/stop")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let (data, response) = try await session.data(for: req)
        try validate(response: response, data: data)
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw ServerClientError.badResponse("Invalid HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw ServerClientError.badResponse("Server error (\(http.statusCode)): \(text)")
        }
    }
}
