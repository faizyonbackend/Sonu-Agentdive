import Foundation
import UIKit
import Vision

enum OfflineActionExecutor {
    /// Extract Hindi & English text from a screenshot or photo completely offline on iPhone.
    static func recognizeText(from image: UIImage) async throws -> String {
        guard let cgImage = image.cgImage else { return "" }
        return try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["hi-IN", "en-US"]
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n")
        }.value
    }

    @MainActor
    static func execute(_ plan: OfflinePlan) async -> String {
        let action = plan.action.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let target = (plan.target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let query = (plan.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let message = (plan.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var urlToOpen: URL?

        switch action {
        case "whatsapp":
            let encoded = message.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            let digits = target.filter { $0.isNumber }
            if !digits.isEmpty {
                urlToOpen = URL(string: "whatsapp://send?phone=\(digits)&text=\(encoded)")
            } else {
                urlToOpen = URL(string: "whatsapp://send?text=\(encoded)")
            }

        case "call":
            let digits = target.filter { $0.isNumber || $0 == "+" }
            if !digits.isEmpty {
                urlToOpen = URL(string: "tel://\(digits)")
            }

        case "sms":
            let digits = target.filter { $0.isNumber || $0 == "+" }
            let encoded = message.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            urlToOpen = URL(string: "sms:\(digits)&body=\(encoded)")

        case "youtube":
            let q = (query.isEmpty ? target : query).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            urlToOpen = URL(string: "youtube://results?search_query=\(q)")

        case "maps":
            let q = (query.isEmpty ? target : query).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            urlToOpen = URL(string: "maps://?q=\(q)")

        case "safari":
            if target.hasPrefix("http://") || target.hasPrefix("https://") {
                urlToOpen = URL(string: target)
            } else {
                let q = (query.isEmpty ? target : query).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                urlToOpen = URL(string: "https://duckduckgo.com/?q=\(q)")
            }

        case "settings":
            urlToOpen = URL(string: UIApplication.openSettingsURLString)

        case "shortcut":
            let name = (target.isEmpty ? query : target).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if !name.isEmpty {
                urlToOpen = URL(string: "shortcuts://run-shortcut?name=\(name)")
            }

        default:
            return "Chat reply"
        }

        if let url = urlToOpen {
            let opened = await UIApplication.shared.open(url)
            if !opened && action == "youtube" {
                let q = (query.isEmpty ? target : query).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                if let webURL = URL(string: "https://m.youtube.com/results?search_query=\(q)") {
                    _ = await UIApplication.shared.open(webURL)
                }
            }
            return opened ? "Opened \(action)" : "Attempted \(action)"
        }
        return "No URL target"
    }
}
