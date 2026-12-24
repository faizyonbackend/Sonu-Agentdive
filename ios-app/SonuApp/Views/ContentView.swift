import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var vm = SonuViewModel()
    @State private var showSettings = false
    @State private var showGGUFPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?

    private let quickCommands = [
        "Open WhatsApp",
        "Open YouTube and play lofi beats",
        "Open Settings",
        "Tell me a short space fact",
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.06, green: 0.07, blue: 0.12), Color(red: 0.10, green: 0.12, blue: 0.22)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()

                VStack(spacing: 12) {
                    statusHeader

                    if vm.brainMode != .pcServer && !vm.localLLM.isModelDownloaded {
                        offlineModelSetupCard
                    }

                    replyCard

                    if vm.waitingConfirmation {
                        confirmationBanner
                    }

                    stepLogList

                    quickCommandChips

                    speechLanguageSwitcher

                    inputBar

                    micOrbButton
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .navigationTitle("Sonu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .foregroundStyle(.white)
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(vm: vm, localLLM: vm.localLLM)
            }
            .fileImporter(
                isPresented: $showGGUFPicker,
                allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data]
            ) { result in
                if case .success(let url) = result {
                    do {
                        try vm.localLLM.importLocalGGUF(from: url)
                    } catch {
                        vm.sonuReply = "GGUF import error: \(error.localizedDescription)"
                    }
                    Task { await vm.refreshStatus() }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        await vm.handlePickedScreenshot(image)
                    }
                    selectedPhotoItem = nil
                }
            }
            .task {
                await vm.startup()
            }
        }
    }

    private var offlineModelSetupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Offline AI Setup (One-Time)")
                .font(.subheadline.bold())
                .foregroundStyle(.cyan)

            Text(vm.localLLM.modelStatusText)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))

            if vm.localLLM.isDownloading {
                ProgressView(value: vm.localLLM.downloadProgress)
                    .tint(.cyan)
                Button("Cancel Download") {
                    vm.localLLM.cancelDownload()
                }
                .font(.caption)
                .foregroundStyle(.red)
            } else {
                HStack(spacing: 10) {
                    Button("Download \(vm.localLLM.selectedModel.sizeLabel) Fast AI") {
                        vm.localLLM.startDownload()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .font(.caption.bold())

                    Button("Import .gguf") {
                        showGGUFPicker = true
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .font(.caption)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
    }

    private var statusHeader: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(vm.serverConnected && vm.wdaConnected ? Color.green : Color.orange)
                .frame(width: 10, height: 10)

            Text(vm.statusMessage)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)

            Spacer()

            Button {
                Task { await vm.refreshStatus() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
                    .foregroundStyle(.cyan)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private var replyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sonu • \(vm.brainMode.title)")
                    .font(.caption.bold())
                    .foregroundStyle(.cyan)
                    .lineLimit(1)
                Spacer()
                if vm.isRunning {
                    ProgressView()
                        .tint(.cyan)
                        .scaleEffect(0.8)
                }
            }

            if vm.speech.isListening {
                Text(vm.speech.liveTranscript.isEmpty ? "Listening... speak now (auto-sends on pause)" : vm.speech.liveTranscript)
                    .font(.body)
                    .foregroundStyle(.yellow)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(vm.sonuReply)
                    .font(.body)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !vm.speech.lastError.isEmpty {
                Text(vm.speech.lastError)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
    }

    private var confirmationBanner: some View {
        HStack(spacing: 12) {
            Button("Confirm") {
                Task { await vm.respondConfirmation(approved: true) }
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)

            Button("Cancel") {
                Task { await vm.respondConfirmation(approved: false) }
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
    }

    private var stepLogList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(vm.steps) { step in
                    HStack(alignment: .top, spacing: 10) {
                        Text("#\(step.step)")
                            .font(.caption.monospacedDigit().bold())
                            .foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(step.action.uppercased()) • \(step.app ?? "")")
                                .font(.caption.bold())
                                .foregroundStyle(.white.opacity(0.9))
                            if let detail = step.detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.75))
                            }
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var quickCommandChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(quickCommands, id: \.self) { cmd in
                    Button(cmd) {
                        vm.commandInput = cmd
                        Task { await vm.runCommand(cmd) }
                    }
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.cyan.opacity(0.18), in: Capsule())
                    .foregroundStyle(.white)
                }
            }
        }
    }

    private var speechLanguageSwitcher: some View {
        HStack(spacing: 8) {
            Text("Voice:")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.7))

            Button("English (US)") {
                vm.speechMode = .englishUS
            }
            .font(.caption2.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(vm.speechMode == .englishUS ? Color.cyan : Color.white.opacity(0.1), in: Capsule())
            .foregroundStyle(vm.speechMode == .englishUS ? .black : .white)

            Button("English (India)") {
                vm.speechMode = .englishIN
            }
            .font(.caption2.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(vm.speechMode == .englishIN ? Color.cyan : Color.white.opacity(0.1), in: Capsule())
            .foregroundStyle(vm.speechMode == .englishIN ? .black : .white)

            Spacer()

            if vm.speech.isListening {
                ProgressView(value: vm.speech.audioLevel)
                    .frame(width: 60)
                    .tint(.green)
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                Image(systemName: "photo.on.rectangle")
                    .padding(10)
                    .background(.white.opacity(0.12), in: Circle())
                    .foregroundStyle(.cyan)
            }

            TextField("Type a command or question...", text: $vm.commandInput)
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.white)
                .submitLabel(.send)
                .onSubmit {
                    Task { await vm.runCommand(vm.commandInput) }
                }

            Button {
                Task { await vm.runCommand(vm.commandInput) }
            } label: {
                Image(systemName: "paperplane.fill")
                    .padding(11)
                    .background(.cyan, in: Circle())
                    .foregroundStyle(.black)
            }
            .disabled(vm.commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var micOrbButton: some View {
        HStack(spacing: 12) {
            Button {
                Task { await vm.toggleVoice() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: vm.speech.isListening ? "stop.circle.fill" : "mic.fill")
                        .font(.title2)
                    Text(vm.speech.isListening ? "Listening... (Tap to Send)" : "Speak to Sonu")
                        .font(.headline)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(
                    LinearGradient(
                        colors: vm.speech.isListening ? [.red, .orange] : [.cyan, .blue],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    in: RoundedRectangle(cornerRadius: 20)
                )
            }

            if vm.isRunning || vm.speech.isSpeaking {
                Button {
                    Task { await vm.stopNow() }
                } label: {
                    Text("Stop")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 15)
                        .background(.red, in: RoundedRectangle(cornerRadius: 20))
                }
            }
        }
    }
}
