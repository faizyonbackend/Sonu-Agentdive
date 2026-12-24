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
                    colors: [Color(red: 0.04, green: 0.05, blue: 0.10), Color(red: 0.08, green: 0.10, blue: 0.20)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()

                VStack(spacing: 12) {
                    statusHeader

                    if vm.brainMode != .pcServer && !vm.localLLM.isModelDownloaded {
                        offlineModelSetupCard
                    }

                    skydiveOrbSection

                    replyCard

                    if vm.waitingConfirmation {
                        confirmationBanner
                    }

                    if !vm.steps.isEmpty {
                        stepLogList
                    }

                    Spacer(minLength: 0)

                    quickCommandChips

                    inputBar
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .navigationTitle("Sonu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await vm.toggleLiveMode() }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(vm.isLiveMode ? Color.green : Color.gray)
                                .frame(width: 8, height: 8)
                            Text(vm.isLiveMode ? "Live ON" : "Live OFF")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.12), in: Capsule())
                    }
                }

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

    private var skydiveOrbSection: some View {
        VStack(spacing: 10) {
            Button {
                Task { await vm.onOrbTapped() }
            } label: {
                ZStack {
                    // Outer reactive glow ring
                    Circle()
                        .stroke(
                            AngularGradient(
                                colors: orbColors,
                                center: .center
                            ),
                            lineWidth: vm.speech.isListening ? 6 : 3
                        )
                        .frame(width: 126, height: 126)
                        .scaleEffect(1.0 + CGFloat(vm.speech.audioLevel) * 0.25)
                        .opacity(0.85)
                        .animation(.easeOut(duration: 0.12), value: vm.speech.audioLevel)

                    // Inner glowing orb
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: orbColors,
                                center: .center,
                                startRadius: 8,
                                endRadius: 60
                            )
                        )
                        .frame(width: 104, height: 104)
                        .shadow(color: orbGlowColor.opacity(0.65), radius: vm.speech.isListening ? 24 : 12)

                    Image(systemName: orbIconName)
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)

            Text(orbStateLabel)
                .font(.caption.bold())
                .foregroundStyle(orbGlowColor)
        }
        .padding(.vertical, 6)
    }

    private var orbColors: [Color] {
        if vm.speech.isListening {
            return [.green, .cyan, .teal, .green]
        } else if vm.isRunning {
            return [.orange, .yellow, .cyan, .orange]
        } else if vm.speech.isSpeaking {
            return [.purple, .indigo, .cyan, .purple]
        }
        return [.cyan, .blue, .indigo, .cyan]
    }

    private var orbGlowColor: Color {
        if vm.speech.isListening { return .green }
        if vm.isRunning { return .orange }
        if vm.speech.isSpeaking { return .purple }
        return .cyan
    }

    private var orbIconName: String {
        if vm.speech.isListening { return "waveform" }
        if vm.isRunning { return "sparkles" }
        if vm.speech.isSpeaking { return "speaker.wave.2.fill" }
        return "mic.fill"
    }

    private var orbStateLabel: String {
        if vm.speech.isListening { return "Listening... (tap orb to send)" }
        if vm.isRunning { return "Executing..." }
        if vm.speech.isSpeaking { return "Speaking... (tap orb to interrupt)" }
        return vm.isLiveMode ? "Live Hands-Free Active" : "Tap Orb to Speak"
    }

    private var offlineModelSetupCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Offline AI Setup (One-Time)")
                .font(.caption.bold())
                .foregroundStyle(.cyan)

            Text(vm.localLLM.modelStatusText)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.85))

            if vm.localLLM.isDownloading {
                ProgressView(value: vm.localLLM.downloadProgress)
                    .tint(.cyan)
                Button("Cancel Download") {
                    vm.localLLM.cancelDownload()
                }
                .font(.caption2)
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
                .frame(width: 9, height: 9)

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
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Sonu • \(vm.brainMode.title)")
                    .font(.caption2.bold())
                    .foregroundStyle(.cyan)
                    .lineLimit(1)
                Spacer()
                if vm.isRunning || vm.speech.isSpeaking {
                    Button("Stop") {
                        Task { await vm.stopNow() }
                    }
                    .font(.caption2.bold())
                    .foregroundStyle(.red)
                }
            }

            if vm.speech.isListening {
                Text(vm.speech.liveTranscript.isEmpty ? "Speak now..." : vm.speech.liveTranscript)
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
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(vm.steps) { step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("#\(step.step)")
                            .font(.caption2.monospacedDigit().bold())
                            .foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(step.action.uppercased()) • \(step.app ?? "")")
                                .font(.caption2.bold())
                                .foregroundStyle(.white.opacity(0.9))
                            if let detail = step.detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.75))
                            }
                        }
                        Spacer()
                    }
                    .padding(8)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .frame(maxHeight: 140)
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
}
