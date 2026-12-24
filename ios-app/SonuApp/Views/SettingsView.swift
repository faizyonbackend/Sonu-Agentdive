import SwiftUI

struct SettingsView: View {
    @ObservedObject var vm: SonuViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Sonu AI Brain Mode") {
                    Picker("Mode", selection: $vm.brainMode) {
                        ForEach(AgentBrainMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .onChange(of: vm.brainMode) { _, _ in
                        Task { await vm.refreshStatus() }
                    }
                }

                Section("On-Device Offline Model (iPhone 13 A15)") {
                    Picker("Model Size", selection: $vm.localLLM.selectedModel) {
                        ForEach(LocalModelOption.allCases) { opt in
                            Text(opt.title).tag(opt)
                        }
                    }
                    .onChange(of: vm.localLLM.selectedModel) { _, _ in
                        Task { await vm.refreshStatus() }
                    }

                    Text(vm.localLLM.modelStatusText)
                        .font(.caption)

                    if !vm.localLLM.isModelDownloaded && !vm.localLLM.isDownloading {
                        Button("Download \(vm.localLLM.selectedModel.title)") {
                            vm.localLLM.startDownload()
                        }
                    } else if vm.localLLM.isModelDownloaded {
                        Button("Delete Offline Model", role: .destructive) {
                            vm.localLLM.deleteModel()
                            Task { await vm.refreshStatus() }
                        }
                    }
                }

                if vm.brainMode == .onDeviceWDA {
                    Section("Direct WDA Skydive Endpoint") {
                        TextField("http://127.0.0.1:8100", text: $vm.wdaURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                if vm.brainMode == .pcServer {
                    Section("Optional Windows PC Server") {
                        TextField("http://192.168.1.100:8765", text: $vm.serverURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                Section("Voice Input & Output") {
                    Picker("Speech Engine", selection: $vm.speechMode) {
                        ForEach(SpeechInputMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    Toggle("Speak Sonu Replies", isOn: $vm.speakReplies)
                }

                Section("Status") {
                    Button("Refresh Status") {
                        Task { await vm.refreshStatus() }
                    }
                    Text(vm.statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Sonu Settings")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
