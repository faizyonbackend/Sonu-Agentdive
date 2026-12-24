import XCTest
import SonuLlama
@testable import Sonu

final class SonuTests: XCTestCase {
    func testHindiAndHinglishIntentRouting() {
        let waOpen = IntentRouter.route(command: "WhatsApp kholo")
        XCTAssertEqual(waOpen?.action, "whatsapp_open")

        let waMsg = IntentRouter.route(command: "Rahul ko WhatsApp pe hello bhejo")
        XCTAssertEqual(waMsg?.action, "whatsapp")
        XCTAssertEqual(waMsg?.target, "Rahul")
        XCTAssertEqual(waMsg?.message, "hello")

        let yt = IntentRouter.route(command: "YouTube pe Arijit Singh chalao")
        XCTAssertEqual(yt?.action, "youtube")
        XCTAssertEqual(yt?.query, "Arijit Singh")

        let callNum = IntentRouter.route(command: "9876543210 pe call karo")
        XCTAssertEqual(callNum?.action, "call")
        XCTAssertEqual(callNum?.target, "9876543210")

        let callName = IntentRouter.route(command: "Mummy ko call karo")
        XCTAssertEqual(callName?.action, "call")
        XCTAssertEqual(callName?.target, "Mummy")

        let maps = IntentRouter.route(command: "Maps me India Gate dikhao")
        XCTAssertEqual(maps?.action, "maps")
        XCTAssertEqual(maps?.query, "India Gate")

        let settings = IntentRouter.route(command: "Settings kholo")
        XCTAssertEqual(settings?.action, "settings")

        let spotify = IntentRouter.route(command: "Spotify kholo")
        XCTAssertEqual(spotify?.action, "spotify")

        // General knowledge / chat must fall through to the local LLM (return nil)
        XCTAssertNil(IntentRouter.route(command: "Mujhe ek acchi Hindi kavita sunao"))
        XCTAssertNil(IntentRouter.route(command: "Bharat ki rajdhani kya hai"))
    }

    func testJSONExtractionHandlesFences() {
        let raw = """
        ```json
        {"action":"tap","element_index":2,"reply_hindi":"टैप कर रहा हूँ।"}
        ```
        """
        let data = LocalLLMService.extractJSONData(from: raw)
        XCTAssertNotNil(data)
    }

    func testRealMultiTurnGGUFInferenceOnSimulator() async throws {
        let testModelURL = URL(fileURLWithPath: "/tmp/sonu_ci_test.gguf")
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: testModelURL.path),
            "CI test GGUF not present at /tmp/sonu_ci_test.gguf"
        )

        let engine = try SonuLlamaEngine(modelURL: testModelURL, contextSize: 1024, batchSize: 512)

        let turn1 = try await engine.generate(
            systemPrompt: "You are Sonu, a concise helpful assistant.",
            userPrompt: "Say hello in one short sentence.",
            maxNewTokens: 40,
            temperature: 0.2
        )
        XCTAssertFalse(turn1.isEmpty, "Turn 1 produced empty output")

        // Turn 2 verifies KV cache is cleanly reset between turns (regression test for old LLM.swift bug)
        let turn2 = try await engine.generate(
            systemPrompt: "You are Sonu, a concise helpful assistant.",
            userPrompt: "What is 2 + 2? Answer briefly.",
            maxNewTokens: 30,
            temperature: 0.2
        )
        XCTAssertFalse(turn2.isEmpty, "Turn 2 failed / returned empty output")

        let turn3 = try await engine.generate(
            systemPrompt: "You are Sonu, a helpful assistant.",
            userPrompt: "Reply politely to: Namaste Sonu",
            maxNewTokens: 40,
            temperature: 0.2
        )
        XCTAssertFalse(turn3.isEmpty, "Turn 3 returned empty output")
    }
}
