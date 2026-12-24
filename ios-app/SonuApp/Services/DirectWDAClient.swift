import Foundation

struct DirectUIElement {
    let index: Int
    let kind: String
    let label: String
    let value: String
    let cx: Int
    let cy: Int

    func toLine() -> String {
        var parts: [String] = []
        if !label.isEmpty { parts.append("\"\(label)\"") }
        if !value.isEmpty && value != label { parts.append("val=\"\(value)\"") }
        let desc = parts.isEmpty ? "(unlabeled)" : parts.joined(separator: " ")
        return "[\(index)] \(kind) \(desc) @ (\(cx), \(cy))"
    }
}

final class DirectWDAClient {
    private let session: URLSession
    private var sessionId: String?

    private static let appBundles: [String: String] = [
        "whatsapp": "net.whatsapp.WhatsApp",
        "youtube": "com.google.ios.youtube",
        "safari": "com.apple.mobilesafari",
        "settings": "com.apple.Preferences",
        "camera": "com.apple.camera",
        "photos": "com.apple.mobileslideshow",
        "messages": "com.apple.MobileSMS",
        "phone": "com.apple.mobilephone",
        "maps": "com.apple.Maps",
        "clock": "com.apple.mobiletimer",
        "notes": "com.apple.mobilenotes",
        "spotify": "com.spotify.client",
        "instagram": "com.burbn.instagram",
    ]

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        self.session = URLSession(configuration: cfg)
    }

    func checkReachable(baseURL: String) async -> Bool {
        guard let url = makeURL(baseURL, "/status") else { return false }
        do {
            let (_, resp) = try await session.data(from: url)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    func ensureSession(baseURL: String) async throws -> String {
        if let sid = sessionId, let url = makeURL(baseURL, "/session/\(sid)/window/size") {
            if let (_, resp) = try? await session.data(from: url),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                return sid
            }
            sessionId = nil
        }
        guard let url = makeURL(baseURL, "/session") else {
            throw ServerClientError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["capabilities": [:]])
        let (data, _) = try await session.data(for: req)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let sid = (obj?["sessionId"] as? String) ?? ((obj?["value"] as? [String: Any])?["sessionId"] as? String)
        guard let sid else {
            throw ServerClientError.badResponse("WDA did not return a sessionId.")
        }
        sessionId = sid
        return sid
    }

    func getCompactScreen(baseURL: String) async throws -> (appName: String, elements: [DirectUIElement], summary: String) {
        _ = try await ensureSession(baseURL: baseURL)
        guard let url = makeURL(baseURL, "/source") else { throw ServerClientError.invalidURL }
        let (data, _) = try await session.data(from: url)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let xml = (obj?["value"] as? String) ?? ""
        let parsed = WDAXMLParser().parse(xml: xml)
        var lines = ["Active App: \(parsed.appName)", "Elements:"]
        lines.append(contentsOf: parsed.elements.map { $0.toLine() })
        return (parsed.appName, parsed.elements, lines.joined(separator: "\n"))
    }

    func tap(baseURL: String, x: Int, y: Int) async throws {
        let sid = try await ensureSession(baseURL: baseURL)
        guard let url = makeURL(baseURL, "/session/\(sid)/actions") else { return }
        let payload: [String: Any] = [
            "actions": [[
                "type": "pointer",
                "id": "finger1",
                "parameters": ["pointerType": "touch"],
                "actions": [
                    ["type": "pointerMove", "duration": 0, "x": x, "y": y],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pause", "duration": 80],
                    ["type": "pointerUp", "button": 0],
                ],
            ]]
        ]
        try await postJSON(url: url, payload: payload)
    }

    func scroll(baseURL: String, direction: String) async throws {
        let sid = try await ensureSession(baseURL: baseURL)
        guard let url = makeURL(baseURL, "/session/\(sid)/actions") else { return }
        let d = direction.lowercased()
        let x1: Int
        let y1: Int
        let x2: Int
        let y2: Int
        switch d {
        case "up":
            (x1, y1, x2, y2) = (195, 240, 195, 620)
        case "left":
            (x1, y1, x2, y2) = (320, 422, 70, 422)
        case "right":
            (x1, y1, x2, y2) = (70, 422, 320, 422)
        default:
            (x1, y1, x2, y2) = (195, 620, 195, 240)
        }
        let payload: [String: Any] = [
            "actions": [[
                "type": "pointer",
                "id": "finger1",
                "parameters": ["pointerType": "touch"],
                "actions": [
                    ["type": "pointerMove", "duration": 0, "x": x1, "y": y1],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pointerMove", "duration": 350, "x": x2, "y": y2],
                    ["type": "pointerUp", "button": 0],
                ],
            ]]
        ]
        try await postJSON(url: url, payload: payload)
    }

    func typeText(baseURL: String, text: String, pressEnter: Bool) async throws {
        let sid = try await ensureSession(baseURL: baseURL)
        guard let url = makeURL(baseURL, "/session/\(sid)/wda/keys") else { return }
        var chars = text.map { String($0) }
        if pressEnter { chars.append("\n") }
        try await postJSON(url: url, payload: ["value": chars])
    }

    func launchApp(baseURL: String, app: String) async throws {
        let sid = try await ensureSession(baseURL: baseURL)
        guard let url = makeURL(baseURL, "/session/\(sid)/wda/apps/launch") else { return }
        let key = app.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleId = Self.appBundles[key] ?? app
        try await postJSON(url: url, payload: ["bundleId": bundleId])
    }

    func pressHome(baseURL: String) async throws {
        _ = try await ensureSession(baseURL: baseURL)
        guard let url = makeURL(baseURL, "/wda/homescreen") else { return }
        try await postJSON(url: url, payload: [:])
    }

    private func makeURL(_ base: String, _ path: String) -> URL? {
        let clean = base.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(clean)\(path)")
    }

    private func postJSON(url: URL, payload: [String: Any]) async throws {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        _ = try await session.data(for: req)
    }
}

private final class WDAXMLParser: NSObject, XMLParserDelegate {
    private var appName = "SpringBoard"
    private var elements: [DirectUIElement] = []
    private let interactive: Set<String> = [
        "Button", "TextField", "SecureTextField", "SearchField", "TextView",
        "Switch", "Cell", "Link", "Tab", "MenuItem", "Key", "StaticText", "Heading",
    ]

    func parse(xml: String) -> (appName: String, elements: [DirectUIElement]) {
        guard let data = xml.data(using: .utf8) else { return ("Unknown", []) }
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return (appName, elements)
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let kind = elementName.replacingOccurrences(of: "XCUIElementType", with: "")
        if kind == "Application" {
            appName = attributeDict["name"] ?? attributeDict["label"] ?? appName
            return
        }
        guard elements.count < 28 else { return }
        guard attributeDict["visible"] != "false" else { return }
        guard interactive.contains(kind) else { return }
        if kind == "StaticText" && elements.count >= 18 { return }

        let x = Int(Double(attributeDict["x"] ?? "0") ?? 0)
        let y = Int(Double(attributeDict["y"] ?? "0") ?? 0)
        let w = Int(Double(attributeDict["width"] ?? "0") ?? 0)
        let h = Int(Double(attributeDict["height"] ?? "0") ?? 0)
        guard w > 0, h > 0 else { return }

        let cx = x + w / 2
        let cy = y + h / 2
        guard cx >= 0, cy >= 0, cx <= 390, cy <= 844 else { return }

        let label = (attributeDict["label"] ?? attributeDict["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (attributeDict["value"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if label.isEmpty && value.isEmpty && !["TextField", "SearchField", "SecureTextField"].contains(kind) {
            return
        }

        elements.append(
            DirectUIElement(
                index: elements.count,
                kind: kind,
                label: String(label.prefix(50)),
                value: String(value.prefix(35)),
                cx: cx,
                cy: cy
            )
        )
    }
}
