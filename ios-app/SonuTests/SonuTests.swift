import XCTest
import SonuLlama
@testable import Sonu

final class SonuTests: XCTestCase {
    func testEnglishIntentRouting() {
        let waOpen = IntentRouter.route(command: "Open WhatsApp")
        XCTAssertEqual(waOpen?.action, "whatsapp_open")

        let waMsg = IntentRouter.route(command: "Send WhatsApp to Rahul saying I am outside")
        XCTAssertEqual(waMsg?.action, "whatsapp")
        XCTAssertEqual(waMsg?.target, "Rahul")
        XCTAssertEqual(waMsg?.message, "I am outside")

        let yt = IntentRouter.route(command: "Open YouTube and play lofi beats")
        XCTAssertEqual(yt?.action, "youtube")
        XCTAssertEqual(yt?.query, "lofi beats")

        let callNum = IntentRouter.route(command: "Call 9876543210")
        XCTAssertEqual(callNum?.action, "call")
        XCTAssertEqual(callNum?.target, "9876543210")

        let callName = IntentRouter.route(command: "Call Mom")
        XCTAssertEqual(callName?.action, "call")
        XCTAssertEqual(callName?.target, "Mom")

        let sms = IntentRouter.route(command: "Text Alex saying Running 5 mins late")
        XCTAssertEqual(sms?.action, "sms")
        XCTAssertEqual(sms?.target, "Alex")
        XCTAssertEqual(sms?.message, "Running 5 mins late")

        let maps = IntentRouter.route(command: "Directions to India Gate")
        XCTAssertEqual(maps?.action, "maps")
        XCTAssertEqual(maps?.query, "India Gate")

        let search = IntentRouter.route(command: "Search for weather in Delhi")
        XCTAssertEqual(search?.action, "safari")
        XCTAssertEqual(search?.query, "weather in Delhi")

        let settings = IntentRouter.route(command: "Open Settings")
        XCTAssertEqual(settings?.action, "settings")

        let shortcut = IntentRouter.route(command: "Run shortcut Morning Routine")
        XCTAssertEqual(shortcut?.action, "shortcut")
        XCTAssertEqual(shortcut?.target, "Morning Routine")

        XCTAssertNil(IntentRouter.route(command: "Tell me a short space fact"))
        XCTAssertNil(IntentRouter.route(command: "What is the capital of India?"))
    }

    func testJSONExtractionHandlesFences() {
        let raw = """
        ```json
        {"action":"tap","element_index":2,"reply":"Tapping it now."}
        ```
        """
        let data = LocalLLMService.extractJSONData(from: raw)
        XCTAssertNotNil(data)
        let plan = try? JSONDecoder().decode(WDAPlan.self, from: data!)
        XCTAssertEqual(plan?.action, "tap")
        XCTAssertEqual(plan?.elementIndex, 2)
        XCTAssertEqual(plan?.reply, "Tapping it now.")
    }

    func testPersistDownloadedFileValidatesAndMovesSynchronously() throws {
        let tmpDir = FileManager.default.temporaryDirectory
        let badTemp = tmpDir.appendingPathComponent("bad_temp_\(UUID().uuidString).gguf")
        let dest = tmpDir.appendingPathComponent("dest_\(UUID().uuidString).gguf")
        defer {
            try? FileManager.default.removeItem(at: badTemp)
            try? FileManager.default.removeItem(at: dest)
        }

        try Data("<html>not a gguf</html>".utf8).write(to: badTemp)
        XCTAssertThrowsError(try LocalLLMService.persistDownloadedFile(from: badTemp, to: dest))

        let ciModel = URL(fileURLWithPath: "/tmp/sonu_ci_test.gguf")
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: ciModel.path),
            "CI test GGUF not present at /tmp/sonu_ci_test.gguf"
        )

        let goodTemp = tmpDir.appendingPathComponent("good_temp_\(UUID().uuidString).gguf")
        try FileManager.default.copyItem(at: ciModel, to: goodTemp)
        try LocalLLMService.persistDownloadedFile(from: goodTemp, to: dest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path))
    }

    func testRealMultiTurnGGUFInferenceOnSimulator() async throws {
        let testModelURL = URL(fileURLWithPath: "/tmp/sonu_ci_test.gguf")
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: testModelURL.path),
            "CI test GGUF not present at /tmp/sonu_ci_test.gguf"
        )

        let engine = try SonuLlamaEngine(modelURL: testModelURL, contextSize: 768, batchSize: 512)

        let turn1 = try await engine.generate(
            systemPrompt: "You are Sonu, a fast, concise personal assistant.",
            userPrompt: "Say hello in one short sentence.",
            maxNewTokens: 40,
            temperature: 0.2
        )
        XCTAssertFalse(turn1.isEmpty, "Turn 1 produced empty output")

        let turn2 = try await engine.generate(
            systemPrompt: "You are Sonu, a fast, concise personal assistant.",
            userPrompt: "What is 2 + 2? Answer briefly.",
            maxNewTokens: 30,
            temperature: 0.2
        )
        XCTAssertFalse(turn2.isEmpty, "Turn 2 failed / returned empty output")

        let turn3 = try await engine.generate(
            systemPrompt: "You are Sonu, a fast, concise personal assistant.",
            userPrompt: "Tell me one quick tip to stay productive.",
            maxNewTokens: 45,
            temperature: 0.2
        )
        XCTAssertFalse(turn3.isEmpty, "Turn 3 returned empty output")
    }
}
