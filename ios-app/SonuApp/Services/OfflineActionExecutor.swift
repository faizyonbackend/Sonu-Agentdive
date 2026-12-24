import Contacts
import Foundation
import UIKit
import Vision

enum OfflineActionExecutor {
    /// Extract text from a screenshot or photo completely offline on iPhone.
    static func recognizeText(from image: UIImage) async throws -> String {
        guard let cgImage = image.cgImage else { return "" }
        return try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["en-US"]
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n")
        }.value
    }

    static func lookupPhoneNumber(for name: String) async -> String? {
        let query = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let digits = query.filter { $0.isNumber || $0 == "+" }
        if digits.filter({ $0.isNumber }).count >= 7 {
            return digits
        }

        let store = CNContactStore()
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .notDetermined {
            let granted = (try? await store.requestAccess(for: .contacts)) ?? false
            if !granted { return nil }
        } else if status != .authorized {
            return nil
        }

        return await Task.detached(priority: .userInitiated) {
            let keys: [CNKeyDescriptor] = [
                CNContactGivenNameKey as CNKeyDescriptor,
                CNContactFamilyNameKey as CNKeyDescriptor,
                CNContactNicknameKey as CNKeyDescriptor,
                CNContactPhoneNumbersKey as CNKeyDescriptor,
            ]
            let predicate = CNContact.predicateForContacts(matchingName: query)
            guard let contacts = try? store.unifiedContacts(matching: predicate, keysToFetch: keys),
                  let first = contacts.first,
                  let phone = first.phoneNumbers.first?.value.stringValue else {
                return nil
            }
            let clean = phone.filter { $0.isNumber || $0 == "+" }
            return clean.isEmpty ? nil : clean
        }.value
    }

    @MainActor
    static func execute(_ plan: OfflinePlan) async -> String {
        let action = plan.action.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTarget = (plan.target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let query = (plan.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let message = (plan.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var urlToOpen: URL?

        switch action {
        case "whatsapp_open":
            urlToOpen = URL(string: "whatsapp://")

        case "whatsapp":
            let encoded = message.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            let phone = await lookupPhoneNumber(for: rawTarget) ?? ""
            let digits = phone.filter { $0.isNumber }
            if !digits.isEmpty {
                urlToOpen = URL(string: "whatsapp://send?phone=\(digits)&text=\(encoded)")
            } else {
                urlToOpen = URL(string: "whatsapp://send?text=\(encoded)")
            }

        case "call":
            if let phone = await lookupPhoneNumber(for: rawTarget) {
                urlToOpen = URL(string: "tel://\(phone)")
            } else {
                return "Contact '\(rawTarget)' not found (check Contacts permission)"
            }

        case "facetime":
            if let phone = await lookupPhoneNumber(for: rawTarget) {
                urlToOpen = URL(string: "facetime://\(phone)")
            } else {
                return "Contact '\(rawTarget)' not found for FaceTime"
            }

        case "facetime_app":
            urlToOpen = URL(string: "facetime://")

        case "sms":
            let phone = await lookupPhoneNumber(for: rawTarget) ?? ""
            let encoded = message.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            urlToOpen = URL(string: "sms:\(phone)&body=\(encoded)")

        case "messages":
            urlToOpen = URL(string: "sms:")

        case "mail":
            urlToOpen = rawTarget.isEmpty ? URL(string: "mailto:") : URL(string: "mailto:\(rawTarget)")

        case "youtube":
            let q = (query.isEmpty ? rawTarget : query)
            if q.isEmpty {
                urlToOpen = URL(string: "youtube://")
            } else {
                let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                urlToOpen = URL(string: "youtube://results?search_query=\(encoded)")
            }

        case "maps":
            let q = (query.isEmpty ? rawTarget : query).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            urlToOpen = q.isEmpty ? URL(string: "maps://") : URL(string: "maps://?q=\(q)")

        case "safari":
            if rawTarget.hasPrefix("http://") || rawTarget.hasPrefix("https://") {
                urlToOpen = URL(string: rawTarget)
            } else {
                let q = (query.isEmpty ? rawTarget : query).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                urlToOpen = q.isEmpty ? URL(string: "https://www.google.com") : URL(string: "https://www.google.com/search?q=\(q)")
            }

        case "settings":
            urlToOpen = URL(string: UIApplication.openSettingsURLString)

        case "instagram":
            urlToOpen = URL(string: "instagram://")

        case "spotify":
            urlToOpen = URL(string: "spotify://")

        case "notes":
            urlToOpen = URL(string: "mobilenotes://")

        case "calendar":
            urlToOpen = URL(string: "calshow://")

        case "photos":
            urlToOpen = URL(string: "photos-redirect://")

        case "shortcuts_app":
            urlToOpen = URL(string: "shortcuts://")

        case "shortcut":
            let name = (rawTarget.isEmpty ? query : rawTarget).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if !name.isEmpty {
                urlToOpen = URL(string: "shortcuts://run-shortcut?name=\(name)")
            }

        default:
            return "AI Reply"
        }

        guard let url = urlToOpen else {
            return "No target URL for \(action)"
        }

        let opened = await UIApplication.shared.open(url)
        if !opened && action == "youtube" {
            let q = (query.isEmpty ? rawTarget : query).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if let webURL = URL(string: "https://m.youtube.com/results?search_query=\(q)") {
                let webOpened = await UIApplication.shared.open(webURL)
                return webOpened ? "Opened YouTube in Safari" : "Could not open YouTube"
            }
        }
        return opened ? "Executed \(action)" : "App not installed or unavailable (\(action))"
    }
}
