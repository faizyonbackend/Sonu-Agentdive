import Foundation

/// Deterministic fast intent router for Hindi, Hinglish, and English iPhone tasks.
/// Returns nil only when the input is general chat/Q&A or an OCR question for the local LLM.
enum IntentRouter {
    static func route(command: String) -> OfflinePlan? {
        let raw = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let lower = raw.lowercased()

        // 1. Shortcuts: "shortcut <name> chalao / run shortcut <name>"
        if lower.contains("shortcut") || lower.contains("शॉर्टकट") {
            let name = stripKeywords(raw, words: ["run", "shortcut", "chalao", "kholo", "चलाओ", "खोलो", "शॉर्टकट"])
            if !name.isEmpty {
                return OfflinePlan(
                    action: "shortcut",
                    target: name,
                    query: nil,
                    message: nil,
                    replyHindi: "'\(name)' शॉर्टकट चला रहा हूँ।"
                )
            }
        }

        // 2. YouTube search / open
        if lower.contains("youtube") || lower.contains("यूट्यूब") {
            let cleaned = stripKeywords(
                raw,
                words: ["youtube", "यूट्यूब", "pe", "par", "me", "mein", "पर", "में", "kholo", "खोलो", "chalao", "चलाओ", "search", "karo", "करो", "play", "gaana", "गाना", "video", "वीडियो", "ka", "ki", "ke", "का", "की", "के", "open"]
            )
            if cleaned.isEmpty {
                return OfflinePlan(action: "youtube", target: nil, query: nil, message: nil, replyHindi: "YouTube खोल रहा हूँ।")
            }
            return OfflinePlan(action: "youtube", target: nil, query: cleaned, message: nil, replyHindi: "YouTube पर '\(cleaned)' चला रहा हूँ।")
        }

        // 3. WhatsApp message / open
        if lower.contains("whatsapp") || lower.contains("व्हाट्सऐप") || lower.contains("व्हाट्सएप") {
            let digits = extractPhoneDigits(from: raw)
            // Try to extract "<Name> ko whatsapp pe <Message> bhejo"
            let (contactName, msg) = extractContactAndMessage(from: raw, appWords: ["whatsapp", "व्हाट्सऐप", "व्हाट्सएप"])
            if msg.isEmpty && contactName.isEmpty && digits.isEmpty {
                return OfflinePlan(action: "whatsapp_open", target: nil, query: nil, message: nil, replyHindi: "WhatsApp खोल रहा हूँ।")
            }
            return OfflinePlan(
                action: "whatsapp",
                target: digits.isEmpty ? contactName : digits,
                query: nil,
                message: msg,
                replyHindi: contactName.isEmpty
                    ? "WhatsApp पर मैसेज तैयार कर रहा हूँ।"
                    : "\(contactName) के लिए WhatsApp खोल रहा हूँ।"
            )
        }

        // 4. Phone call: "call 98765...", "Mummy ko call karo", "फोन लगाओ"
        if containsAny(lower, ["call ", " call", "phone lagao", "call karo", "कॉल", "फोन लगाओ", "फ़ोन लगाओ"]) {
            let digits = extractPhoneDigits(from: raw)
            let name = stripKeywords(
                raw,
                words: ["call", "phone", "lagao", "karo", "ko", "par", "pe", "please", "sonu", "सोनू", "कॉल", "फोन", "फ़ोन", "लगाओ", "करो", "को", "पर"]
            )
            let target = digits.isEmpty ? name : digits
            if !target.isEmpty {
                return OfflinePlan(action: "call", target: target, query: nil, message: nil, replyHindi: "\(target) को कॉल कर रहा हूँ।")
            }
        }

        // 5. SMS: "sms bhejo", "text <name>"
        if containsAny(lower, ["sms", "एसएमएस", "text message"]) {
            let digits = extractPhoneDigits(from: raw)
            let (contactName, msg) = extractContactAndMessage(from: raw, appWords: ["sms", "एसएमएस", "text", "message"])
            return OfflinePlan(
                action: "sms",
                target: digits.isEmpty ? contactName : digits,
                query: nil,
                message: msg,
                replyHindi: "SMS तैयार कर रहा हूँ।"
            )
        }

        // 6. Maps / Directions
        if containsAny(lower, ["maps", "map ", "rasta", "directions", "मैप्स", "रास्ता", "नक्शा"]) {
            let place = stripKeywords(
                raw,
                words: ["maps", "map", "me", "mein", "pe", "par", "dikhao", "rasta", "batao", "ka", "ki", "directions", "to", "open", "मैप्स", "में", "पर", "दिखाओ", "रास्ता", "बताओ", "का", "नक्शा"]
            )
            return OfflinePlan(
                action: "maps",
                target: nil,
                query: place,
                message: nil,
                replyHindi: place.isEmpty ? "Maps खोल रहा हूँ।" : "Maps में '\(place)' दिखा रहा हूँ।"
            )
        }

        // 7. Google / Safari search
        if containsAny(lower, ["google", "safari", "गूगल", "सफारी", "search karo", "सर्च करो"]) {
            let q = stripKeywords(
                raw,
                words: ["google", "safari", "pe", "par", "me", "mein", "search", "karo", "kholo", "open", "गूगल", "सफारी", "पर", "में", "सर्च", "करो", "खोलो"]
            )
            return OfflinePlan(
                action: "safari",
                target: nil,
                query: q,
                message: nil,
                replyHindi: q.isEmpty ? "Safari खोल रहा हूँ।" : "'\(q)' सर्च कर रहा हूँ।"
            )
        }

        // 8. Direct App Launches
        let appMap: [(keywords: [String], action: String, label: String)] = [
            (["settings", "सेटिंग", "सेटिंग्स"], "settings", "Settings"),
            (["instagram", "इंस्टाग्राम", "insta"], "instagram", "Instagram"),
            (["spotify", "स्पॉटिफाई"], "spotify", "Spotify"),
            (["notes", "नोट्स"], "notes", "Notes"),
            (["calendar", "कैलेंडर"], "calendar", "Calendar"),
            (["photos", "फोटो", "गैलरी", "gallery"], "photos", "Photos"),
        ]
        let isOpenIntent = containsAny(lower, ["kholo", "open", "launch", "chalu", "खोलो", "चालू"])
        if isOpenIntent {
            for entry in appMap where containsAny(lower, entry.keywords) {
                return OfflinePlan(
                    action: entry.action,
                    target: nil,
                    query: nil,
                    message: nil,
                    replyHindi: "\(entry.label) खोल रहा हूँ।"
                )
            }
        }

        return nil
    }

    private static func containsAny(_ text: String, _ terms: [String]) -> Bool {
        terms.contains { text.contains($0) }
    }

    private static func extractPhoneDigits(from text: String) -> String {
        let allowed = text.filter { $0.isNumber || $0 == "+" }
        let digitCount = allowed.filter { $0.isNumber }.count
        return digitCount >= 7 ? allowed : ""
    }

    private static func stripKeywords(_ text: String, words: [String]) -> String {
        let removeSet = Set(words.map { $0.lowercased() })
        let parts = text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "।" })
            .map(String.init)
            .filter { !removeSet.contains($0.lowercased()) }
        return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractContactAndMessage(from text: String, appWords: [String]) -> (String, String) {
        // Common pattern: "<Name> ko <app> pe <message> bhejo"
        let lower = text.lowercased()
        var contact = ""
        if let koRange = lower.range(of: " ko ") ?? lower.range(of: " को ") {
            let prefix = String(text[..<koRange.lowerBound])
            contact = stripKeywords(prefix, words: appWords + ["sonu", "सोनू", "please"])
        }
        let dropWords = appWords + [
            "ko", "pe", "par", "me", "mein", "bhejo", "send", "message", "msg", "karo", "kholo", "open",
            "को", "पर", "में", "भेजो", "मैसेज", "करो", "खोलो", "कि", "ki"
        ]
        var message = stripKeywords(text, words: dropWords)
        if !contact.isEmpty && message.lowercased().hasPrefix(contact.lowercased()) {
            message = String(message.dropFirst(contact.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (contact, message)
    }
}
