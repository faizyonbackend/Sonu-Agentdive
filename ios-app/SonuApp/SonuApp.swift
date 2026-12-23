import AppIntents
import SwiftUI

@main
struct SonuApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct AskSonuIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Sonu"
    static var description = IntentDescription("Open Sonu and run a Hindi or English command.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Command")
    var command: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let mode = UserDefaults.standard.string(forKey: "sonu_brain_mode") ?? AgentBrainMode.onDeviceOffline.rawValue
        if mode == AgentBrainMode.pcServer.rawValue {
            let serverURL = UserDefaults.standard.string(forKey: "sonu_server_url") ?? "http://192.168.1.100:8765"
            let client = ServerClient()
            let started = try await client.sendCommand(baseURL: serverURL, command: command)
            for _ in 0..<25 {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                let state = try await client.fetchTask(baseURL: serverURL, taskId: started.taskId)
                if state.status != "running" {
                    let reply = state.replyHindi.isEmpty ? "काम पूरा हो गया।" : state.replyHindi
                    return .result(dialog: IntentDialog(stringLiteral: reply))
                }
            }
        }
        return .result(dialog: IntentDialog(stringLiteral: "सोनू तैयार है: \(command)"))
    }
}

struct SonuShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskSonuIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Tell \(.applicationName) to help",
            ],
            shortTitle: "Ask Sonu",
            systemImageName: "waveform.circle.fill"
        )
    }
}
