import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// True-Black OLED Settings screen for Stream Cache, SponsorBlock, PowerMonitor, Wrapped Receipt, and JSON Backup.
struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext

    let audioEngine: AudioEngineManager
    var accentColor: Color = OLEDTheme.accentDefault

    @AppStorage("sponsorBlockEnabled") private var sponsorBlockEnabled: Bool = true
    @AppStorage("customProxyURL") private var customProxyURL: String = ""

    @State private var powerMonitor = PowerMonitor.shared
    @State private var cacheSizeBytes: Int64 = 0
    @State private var isPurging = false
    @State private var showWrappedReceipt = false
    @State private var showBackupExporter = false
    @State private var showBackupImporter = false
    @State private var backupDocument = OLEDLibraryBackupDocument()
    @State private var statusMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Stream Cache")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("500 MB LRU budget (evicts to 425 MB)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(OLEDTheme.formatBytes(cacheSizeBytes))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(accentColor)
                    }

                    Button(role: .destructive) {
                        Task { await purgeCache() }
                    } label: {
                        HStack {
                            if isPurging {
                                ProgressView().tint(.red)
                            }
                            Text(isPurging ? "Purging Cache..." : "Purge Stream Cache")
                        }
                    }
                    .disabled(isPurging)
                } header: {
                    Text("Storage")
                }
                .listRowBackground(OLEDTheme.surfaceCard)

                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("120Hz Visual & FFT Gate")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(powerMonitor.isLowPowerMode ? "iOS Low Power Mode active" : "ProMotion LTPO scaling active")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(powerMonitor.isVisualRenderingActive ? "Active" : "Paused")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(powerMonitor.isVisualRenderingActive ? Color(hex: "#34D399") : .secondary)
                    }

                    Toggle(isOn: Binding(
                        get: { powerMonitor.lowPowerVisualsOverride },
                        set: { powerMonitor.setLowPowerVisualsOverride($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Low Power Visuals Override")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("Keep visualizer and ambient mesh active during Low Power Mode.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(accentColor)
                } header: {
                    Text("Power & Display")
                }
                .listRowBackground(OLEDTheme.surfaceCard)

                Section {
                    Toggle(isOn: $sponsorBlockEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("SponsorBlock Auto-Skip")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("Automatically skips sponsor, intro, outro, and non-music segments.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(accentColor)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Custom Invidious / Piped Proxy URL")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        TextField("https://invidious.example.com", text: $customProxyURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .foregroundStyle(.white)
                        Text("Optional fallback if direct InnerTube IOS/TV clients are blocked.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Audio Sources")
                }
                .listRowBackground(OLEDTheme.surfaceCard)

                Section {
                    Button {
                        HapticsManager.shared.selectionTick()
                        showWrappedReceipt = true
                    } label: {
                        Label("View 1320×2868 OLED Wrapped Receipt", systemImage: "receipt")
                            .foregroundStyle(accentColor)
                    }

                    Button {
                        Task { await prepareBackupExport() }
                    } label: {
                        Label("Export Library JSON Backup", systemImage: "square.and.arrow.up")
                            .foregroundStyle(.white)
                    }

                    Button {
                        HapticsManager.shared.selectionTick()
                        showBackupImporter = true
                    } label: {
                        Label("Import Library JSON Backup", systemImage: "square.and.arrow.down")
                            .foregroundStyle(.white)
                    }
                } header: {
                    Text("Wrapped & Sideloadly Backup")
                } footer: {
                    Text("Export your tracks, playlists, listening history, and EQ presets as JSON before weekly 7-day Sideloadly re-signs.")
                }
                .listRowBackground(OLEDTheme.surfaceCard)

                Section {
                    HStack {
                        Text("Audio Pipeline")
                            .foregroundStyle(.white)
                        Spacer()
                        Text("itag 140 AAC · AVAudioEngine")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Target Display")
                            .foregroundStyle(.white)
                        Spacer()
                        Text("True-Black #000000 OLED")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Engine")
                }
                .listRowBackground(OLEDTheme.surfaceCard)

                if let statusMessage {
                    Section {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(accentColor)
                    }
                    .listRowBackground(OLEDTheme.surfaceCard)
                }

                Section {
                    Color.clear.frame(height: OLEDTheme.bottomDockClearance)
                }
                .listRowBackground(OLEDTheme.canvas)
            }
            .scrollContentBackground(.hidden)
            .background(OLEDTheme.canvas.ignoresSafeArea())
            .navigationTitle("Settings")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(OLEDTheme.canvas, for: .navigationBar)
            .task {
                await refreshCacheSize()
            }
            .sheet(isPresented: $showWrappedReceipt) {
                WrappedReceiptSheet(accentColor: accentColor)
                    .presentationBackground(OLEDTheme.canvas)
            }
            .fileExporter(
                isPresented: $showBackupExporter,
                document: backupDocument,
                contentType: .json,
                defaultFilename: "Spotiphone-Backup"
            ) { result in
                switch result {
                case .success:
                    HapticsManager.shared.swipeQueueConfirm()
                    statusMessage = "Library backup exported successfully."
                case .failure(let error):
                    statusMessage = error.localizedDescription
                }
            }
            .fileImporter(
                isPresented: $showBackupImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                handleBackupImport(result)
            }
        }
    }

    private func refreshCacheSize() async {
        cacheSizeBytes = await StreamCacheManager.shared.currentCacheSizeBytes()
    }

    private func purgeCache() async {
        isPurging = true
        defer { isPurging = false }

        do {
            try await StreamCacheManager.shared.purgeAllCache()
            await refreshCacheSize()
            HapticsManager.shared.swipeQueueConfirm()
            statusMessage = "Stream cache purged."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func prepareBackupExport() async {
        let backup = LibraryBackupManager.buildBackup(from: modelContext, audioEngine: audioEngine)
        do {
            let data = try await LibraryBackupManager.shared.encodeBackup(backup)
            backupDocument = OLEDLibraryBackupDocument(data: data)
            showBackupExporter = true
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func handleBackupImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                do {
                    let backup = try await LibraryBackupManager.shared.decodeBackup(from: url)
                    let summary = try LibraryBackupManager.restoreBackup(
                        backup,
                        into: modelContext,
                        audioEngine: audioEngine
                    )
                    HapticsManager.shared.swipeQueueConfirm()
                    statusMessage = "Restored \(summary.tracksImported) tracks, \(summary.playlistsImported) playlists, \(summary.historyEventsImported) history events."
                } catch {
                    statusMessage = error.localizedDescription
                }
            }
        case .failure(let error):
            statusMessage = error.localizedDescription
        }
    }
}
