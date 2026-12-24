import Foundation

/// Fast deterministic router for English (and basic Hinglish) iPhone actions.
/// Returns nil for open-ended chat, Q&A, or OCR questions so the local LLM handles them.
enum IntentRouter {
    static func route(command: String) -> OfflinePlan? {
        let raw = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let lower = raw.lowercased()

        // 1. Apple Shortcuts: "run shortcut <name>" / "shortcut <name>"
        if lower.contains("shortcut") && !lower.hasPrefix("open shortcuts") {
            let name = stripLeading(raw, prefixes: ["run shortcut", "open shortcut", "start shortcut", "shortcut"])
            if !name.isEmpty {
                return OfflinePlan(action: "shortcut", target: name, reply: "Running shortcut \(name).")
            }
        }

        // 2. YouTube: "open youtube and play X", "play X on youtube", "search youtube for X"
        if lower.contains("youtube") {
            let q = cleanYouTubeQuery(raw)
            if q.isEmpty {
                return OfflinePlan(action: "youtube", reply: "Opening YouTube.")
            }
            return OfflinePlan(action: "youtube", query: q, reply: "Playing \(q) on YouTube.")
        }

        // 3. WhatsApp: "open whatsapp", "send whatsapp to Rahul saying hello", "message Mom on whatsapp hi"
        if lower.contains("whatsapp") {
            let cleanAppCheck = stripKeywords(raw, words: ["open", "launch", "start", "whatsapp", "please", "sonu"])
            if cleanAppCheck.isEmpty {
                return OfflinePlan(action: "whatsapp_open", reply: "Opening WhatsApp.")
            }
            let digits = extractPhoneDigits(from: raw)
            let (contact, msg) = extractWhatsAppOrSMS(from: raw, appWord: "whatsapp")
            if contact.isEmpty && msg.isEmpty && digits.isEmpty {
                return OfflinePlan(action: "whatsapp_open", reply: "Opening WhatsApp.")
            }
            let target = digits.isEmpty ? contact : digits
            let replyText = target.isEmpty ? "Opening WhatsApp message." : "Preparing WhatsApp for \(target)."
            return OfflinePlan(action: "whatsapp", target: target, message: msg, reply: replyText)
        }

        // 4. FaceTime: "facetime Mom"
        if lower.hasPrefix("facetime ") || lower.contains("facetime with ") {
            let target = stripKeywords(raw, words: ["facetime", "with", "call", "please", "sonu"])
            if !target.isEmpty {
                return OfflinePlan(action: "facetime", target: target, reply: "Starting FaceTime with \(target).")
            }
        }

        // 5. Phone Call: "call Mom", "call 9876543210", "dial 1234567"
        if lower.hasPrefix("call ") || lower.hasPrefix("dial ") || lower.contains(" call ") {
            let digits = extractPhoneDigits(from: raw)
            let target = digits.isEmpty
                ? stripKeywords(raw, words: ["call", "dial", "phone", "please", "sonu", "to", "for", "me"])
                : digits
            if !target.isEmpty {
                return OfflinePlan(action: "call", target: target, reply: "Calling \(target).")
            }
        }

        // 6. SMS / Text Message: "send sms to Mom saying hi", "text Rahul I am here"
        if lower.hasPrefix("text ") || lower.contains("sms") || lower.contains("send a text") || lower.contains("text message") {
            let digits = extractPhoneDigits(from: raw)
            let (contact, msg) = extractWhatsAppOrSMS(from: raw, appWord: "sms")
            let target = digits.isEmpty ? contact : digits
            return OfflinePlan(action: "sms", target: target, message: msg, reply: "Opening Messages.")
        }

        // 7. Email: "open mail", "send email to ..."
        if lower == "open mail" || lower == "open email" || lower.contains("send email") || lower.contains("send an email") {
            let email = extractEmail(from: raw)
            return OfflinePlan(action: "mail", target: email, reply: "Opening Mail.")
        }

        // 8. Maps / Directions: "directions to India Gate", "navigate to Airport", "show Delhi on maps"
        if lower.contains("maps") || lower.hasPrefix("directions to ") || lower.hasPrefix("navigate to ") || lower.contains("directions to ") {
            let place = stripKeywords(
                raw,
                words: ["open", "google", "apple", "maps", "map", "directions", "navigate", "route", "to", "show", "on", "in", "find", "me", "please", "sonu"]
            )
            return OfflinePlan(
                action: "maps",
                query: place,
                reply: place.isEmpty ? "Opening Maps." : "Showing directions to \(place)."
            )
        }

        // 9. Web / Google Search: "search for X", "google X", "open safari"
        if lower.hasPrefix("search ") || lower.hasPrefix("google ") || lower.contains("search on google") || lower == "open safari" {
            let q = stripKeywords(raw, words: ["open", "safari", "google", "search", "for", "on", "about", "please", "sonu"])
            return OfflinePlan(
                action: "safari",
                query: q,
                reply: q.isEmpty ? "Opening Safari." : "Searching for \(q)."
            )
        }

        // 10. Direct App Launches
        let openPrefixes = ["open ", "launch ", "start "]
        if let matchedPrefix = openPrefixes.first(where: { lower.hasPrefix($0) }) {
            let appTarget = String(raw.dropFirst(matchedPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            let appLower = appTarget.lowercased()
            let appMap: [(key: String, action: String, label: String)] = [
                ("settings", "settings", "Settings"),
                ("instagram", "instagram", "Instagram"),
                ("spotify", "spotify", "Spotify"),
                ("notes", "notes", "Notes"),
                ("calendar", "calendar", "Calendar"),
                ("photos", "photos", "Photos"),
                ("messages", "messages", "Messages"),
                ("shortcuts", "shortcuts_app", "Shortcuts"),
                ("maps", "maps", "Maps"),
                ("safari", "safari", "Safari"),
                ("facetime", "facetime_app", "FaceTime"),
            ]
            for entry in appMap where appLower.contains(entry.key) {
                return OfflinePlan(action: entry.action, reply: "Opening \(entry.label).")
            }
            // Domain URL e.g. "open wikipedia.org"
            if appLower.contains(".") && !appLower.contains(" ") {
                let urlStr = appLower.hasPrefix("http") ? appTarget : "https://\(appTarget)"
                return OfflinePlan(action: "safari", target: urlStr, reply: "Opening \(appTarget).")
            }
        }

        return nil
    }

    private static func cleanYouTubeQuery(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            "open youtube and play ",
            "open youtube and search for ",
            "open youtube and search ",
            "search youtube for ",
            "play on youtube ",
            "open youtube ",
        ]
        let lower = s.lowercased()
        for p in patterns where lower.hasPrefix(p) {
            s = String(s.dropFirst(p.count))
            break
        }
        return stripKeywords(s, words: ["open", "youtube", "on", "and", "play", "search", "for", "video", "song", "please", "sonu"])
    }

    private static func extractWhatsAppOrSMS(from raw: String, appWord: String) -> (contact: String, message: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip leading phrases
        let leadDrop = ["send a \(appWord) message to ", "send \(appWord) message to ", "send \(appWord) to ", "send a text to ", "send text to ", "send sms to ", "text ", "message ", "\(appWord) "]
        for p in leadDrop {
            if text.lowercased().hasPrefix(p) {
                text = String(text.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        // Remove trailing "on whatsapp" / "on sms"
        text = text.replacingOccurrences(of: " on whatsapp", with: "", options: .caseInsensitive)
        text = text.replacingOccurrences(of: " on sms", with: "", options: .caseInsensitive)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if text.lowercased() == "open" || text.lowercased() == appWord || text.isEmpty {
            return ("", "")
        }

        // Look for delimiter between recipient and message: "saying ", "that ", ":"
        for sep in [" saying ", " that ", ": "] {
            if let range = text.range(of: sep, options: .caseInsensitive) {
                let name = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let msg = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (name, msg)
            }
        }

        // Otherwise first token is contact name, remainder is message (or just contact)
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            return (parts[0], parts[1])
        }
        return (text, "")
    }

    private static func stripLeading(_ raw: String, prefixes: [String]) -> String {
        let lower = raw.lowercased()
        for p in prefixes where lower.hasPrefix(p) {
            return String(raw.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return stripKeywords(raw, words: prefixes)
    }

    private static func extractPhoneDigits(from text: String) -> String {
        let allowed = text.filter { $0.isNumber || $0 == "+" }
        return allowed.filter { $0.isNumber }.count >= 7 ? allowed : ""
    }

    private static func extractEmail(from text: String) -> String {
        text.split(separator: " ").map(String.init).first { $0.contains("@") && $0.contains(".") } ?? ""
    }

    private static func stripKeywords(_ text: String, words: [String]) -> String {
        let removeSet = Set(words.map { $0.lowercased() })
        return text.split(whereSeparator: { $0.isWhitespace || $0 == "," })
            .map(String.init)
            .filter { !removeSet.contains($0.lowercased()) }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
