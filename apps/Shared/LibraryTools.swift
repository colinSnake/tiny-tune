import DesignSystem
import Domain
import Library
#if os(iOS)
import Playback
#endif
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

extension ListeningLibrary.SmartList {
    @MainActor var displayName: String {
        switch self {
        case .added: AppLanguage.text("Recently Added")
        case .frequent: AppLanguage.text("Most Played")
        case .forgotten: AppLanguage.text("Not Played Recently")
        case .unplayed: AppLanguage.text("Never Played")
        }
    }

    var symbol: String {
        switch self {
        case .added: "calendar.badge.plus"
        case .frequent: "chart.bar.fill"
        case .forgotten: "clock.arrow.circlepath"
        case .unplayed: "music.quarternote.3"
        }
    }
}

struct ShufflePreferences: View {
    @Bindable var app: AppState

    var body: some View {
        Picker("Avoid Recent Songs", selection: $app.shuffleLimit) {
            ForEach([50, 100, 200], id: \.self) { Text("\($0) songs").tag($0) }
        }
        .pickerStyle(.menu)
        Toggle("Space Out Songs by the Same Artist", isOn: $app.varyArtists)
        Toggle("Prefer Songs Not Played in 30 Days", isOn: $app.preferForgotten)
    }
}

struct LanguagePicker: View {
    @Bindable private var language = AppLanguage.shared

    var body: some View {
        Picker("Language", selection: $language.selection) {
            Text(verbatim: "简体中文").tag(AppLanguage.Choice.simplifiedChinese)
            Text(verbatim: "English").tag(AppLanguage.Choice.english)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("interface-language")
    }
}

struct LibraryToolsMenu: View {
    let app: AppState
    let open: (Page) -> Void

    var body: some View {
        Menu {
            LanguagePicker()
            Menu("Shuffle Preferences", systemImage: "shuffle") { ShufflePreferences(app: app) }
            #if os(iOS)
            Button("Bluetooth Lyrics", systemImage: "wave.3.right") { open(.bluetoothLyrics) }
            #endif
            Divider()
            Menu("Smart Playlists", systemImage: "music.note.list") {
                ForEach(ListeningLibrary.SmartList.allCases, id: \.self) { kind in
                    Button(kind.displayName, systemImage: kind.symbol) { open(.personal(.smart(kind))) }
                        .disabled(!app.listeningAvailable && kind != .added)
                }
            }
            Button("Library Health", systemImage: "waveform.badge.magnifyingglass") { open(.health) }
            Button("Playlist Backup and Restore", systemImage: "square.and.arrow.up.on.square") { open(.backup) }
                .disabled(!app.listeningAvailable)
        } label: {
            Label("Library Tools", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .help("Library Tools")
        .accessibilityIdentifier("library-tools")
    }
}

#if os(iOS)
struct BluetoothLyricsSettings: View {
    @Bindable var app: AppState

    var body: some View {
        Form {
            Toggle("Bluetooth Lyrics", isOn: $app.bluetoothLyricsEnabled)
                .font(.body.weight(.medium))
                .accessibilityIdentifier("bluetooth-lyrics")
            if app.bluetoothLyricsEnabled {
                LabeledContent("Lyrics Field") {
                    Picker("Lyrics Field", selection: $app.bluetoothDisplay.usesTitle) {
                        Text("Artist Field").tag(false)
                        Text("Title Field").tag(true)
                    }.labelsHidden()
                }
                LabeledContent("Long Lines") {
                    Picker("Long Lines", selection: $app.bluetoothDisplay.length) {
                        Text("About 10 characters").tag(AppState.BluetoothDisplay.Length.short)
                        Text("About 14 characters").tag(AppState.BluetoothDisplay.Length.standard)
                        Text("Full Line").tag(AppState.BluetoothDisplay.Length.full)
                    }.labelsHidden()
                }
                if let track = app.player.current { bluetoothTiming(for: track.id) }
            }
        }
        .navigationTitle("Bluetooth Lyrics")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func bluetoothTiming(for id: UUID) -> some View {
        let delay = Binding<BluetoothLyricsDelay>(
            get: { app.bluetoothDisplay.delays[id] ?? .original },
            set: { app.bluetoothDisplay.delays[id] = $0 == .original ? nil : $0 }
        )
        let manual = Binding<Int>(
            get: {
                if case .milliseconds(let value) = delay.wrappedValue { return value }
                return 500
            },
            set: { delay.wrappedValue = .milliseconds($0) }
        )
        LabeledContent("Timing for This Song") {
            Picker("Timing for This Song", selection: delay) {
                Text("Original Timing").tag(BluetoothLyricsDelay.original)
                Text("Automatic Compensation").tag(BluetoothLyricsDelay.automatic)
                Text("Manual Delay").tag(BluetoothLyricsDelay.milliseconds(manual.wrappedValue))
            }.labelsHidden()
        }
        if case .milliseconds = delay.wrappedValue {
            Stepper(value: manual, in: 100...3000, step: 100) {
                Text("Delay by \(manual.wrappedValue) ms").monospacedDigit()
            }
        }
    }
}
#endif

private extension LibraryHealth.Issue {
    @MainActor var title: String {
        switch self {
        case .duplicate: AppLanguage.text("Possible Duplicates")
        case .missing: AppLanguage.text("Missing Files")
        case .unplayable: AppLanguage.text("Damaged or Unsupported")
        case .offline: AppLanguage.text("Temporarily Unavailable")
        case .durationChanged: AppLanguage.text("Duration Changed")
        case .noLyrics: AppLanguage.text("Missing Lyrics")
        case .invalidLyrics: AppLanguage.text("Lyrics Issues")
        case .noArtwork: AppLanguage.text("Missing Artwork")
        case .metadata: AppLanguage.text("Review Tags")
        }
    }

    var hint: LocalizedStringKey {
        switch self {
        case .duplicate: "These songs have the same title and artist and differ in length by at most one second. Listen first to check for live or alternate recordings."
        case .missing, .unplayable, .offline: "Check the drive, files and access permissions, then rescan in Music Sources."
        case .durationChanged: "The file duration differs from the library by more than 0.5 seconds. Check the file and rescan. This check leaves the library unchanged."
        case .noLyrics, .invalidLyrics: "Use the lyrics menu in Now Playing to import or reload lyrics. Issues include unreadable lyrics and timestamps past the end of the song."
        case .noArtwork: "No embedded artwork was found for this song."
        case .metadata: "The artist may be missing or the name may be garbled. Use the song menu to edit display names."
        }
    }
}

struct HealthView: View {
    let app: AppState
    let showSources: () -> Void
    @State private var request: UUID?
    @State private var checked = 0
    @State private var result: LibraryHealth?
    @State private var issue = LibraryHealth.Issue.duplicate
    @State private var selected: Track?
    @State private var removal: Track?

    var body: some View {
        CatalogScroll {
            VStack(alignment: .leading, spacing: 12) {
                Text("Library Health").font(.title2.bold())
                Text("Check audio, lyrics, artwork and tags without changing or deleting the original files.")
                    .font(.subheadline).foregroundStyle(TuneTheme.secondary)
                if request != nil {
                    ProgressView(value: Double(checked), total: Double(max(1, app.snapshot.tracks.count)))
                    HStack {
                        Text("Checked \(checked) of \(app.snapshot.tracks.count)").monospacedDigit()
                        Spacer()
                        Button("Cancel Check") { request = nil }
                    }
                } else {
                    Button(result == nil ? LocalizedStringKey("Start Check") : "Check Again") {
                        result = nil
                        checked = 0
                        request = UUID()
                    }.buttonStyle(.borderedProminent).disabled(!app.canImport)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding().tuneCard()
            if let result {
                let rows = result.issues[issue] ?? []
                Picker("Results", selection: $issue) {
                    ForEach(LibraryHealth.Issue.allCases, id: \.self) { kind in
                        Text("\(kind.title) · \(result.issues[kind]?.count ?? 0)").tag(kind)
                    }
                }.pickerStyle(.menu)
                Text(issue.hint).font(.subheadline).foregroundStyle(TuneTheme.secondary)
                if [.missing, .offline, .unplayable, .durationChanged].contains(issue) {
                    Button("View Music Sources", action: showSources)
                }
                if rows.isEmpty {
                    Text("No issues in this category.").foregroundStyle(TuneTheme.secondary).padding()
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { track in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(track.metadata.title).font(.body.weight(.medium))
                                    Text("\(track.displayArtist) · \(timeLabel(result.durations[track.id] ?? track.duration))")
                                    if issue == .durationChanged { Text("Indexed duration: \(timeLabel(track.duration))") }
                                    Text(app.trackLocation(track)).lineLimit(3).textSelection(.enabled)
                                }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                                if app.tracksByID[track.id] != nil && ![.unplayable, .offline].contains(issue) {
                                    Button { app.play(track, in: [track]) } label: {
                                        Image(systemName: "play.circle").font(.title2).frame(width: 44, height: 44)
                                    }.accessibilityLabel("Play")
                                    Menu {
                                        Button("Edit Display Names") { selected = track }
                                        Button("Play Next") { app.enqueue(track, at: .next) }
                                            .disabled(!app.player.hasContext || !app.player.canEnqueue(track.id))
                                        if issue == .duplicate {
                                            Divider()
                                            Button("Remove from Library", role: .destructive) { removal = track }
                                                .disabled(!app.canImport)
                                        }
                                    } label: { Image(systemName: "ellipsis.circle") }
                                    .fixedSize().accessibilityLabel("Song Actions")
                                }
                            }.padding(12)
                            Divider()
                        }
                    }.tuneCard()
                }
            }
        }
        .sheet(item: $selected) { TrackDisplayEditor(app: app, track: $0).environment(\.locale, AppLanguage.locale) }
        .alert("Remove this song from the library?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { song in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                if app.tracksByID[song.id] == song { app.remove(song) }
            }
        } message: { song in
            Text("\(app.trackLocation(song))\nThe original file will stay. This removes the song from favorites and playlists and deletes its imported lyrics copy.")
        }
        .onChange(of: app.index.revision) { request = nil; result = nil; removal = nil }
        .task(id: request) {
            guard let id = request else { return }
            let catalog = app.snapshot, lyrics = app.importedLyrics
            let work = Task.detached(priority: .utility) {
                try await LibraryHealth.inspect(catalog, lyrics: lyrics) { count in
                    Task { @MainActor in
                        if request == id { checked = max(checked, count) }
                    }
                }
            }
            let report = await withTaskCancellationHandler {
                try? await work.value
            } onCancel: { work.cancel() }
            guard request == id, !Task.isCancelled else { return }
            result = report
            request = nil
            issue = LibraryHealth.Issue.allCases.first { report?.issues[$0]?.isEmpty == false } ?? .duplicate
        }
    }
}

struct PlaylistTransferView: View {
    let app: AppState
    @State private var choosing = false
    @State private var busy = false
    @State private var exportURL: URL?
    @State private var preview: PlaylistBackup.Preview?
    @State private var message: LocalizedStringKey?

    var body: some View {
        CatalogScroll {
            Text("Playlist Backup and Restore").font(.title2.bold())
            VStack(alignment: .leading, spacing: 12) {
                Label("Export Favorites and Playlists", systemImage: "square.and.arrow.up").font(.headline)
                Text("The JSON file includes titles, artists, albums, durations and local IDs. It excludes audio, file paths, lyrics and listening history.")
                    .font(.subheadline).foregroundStyle(TuneTheme.secondary)
                Button("Create Backup") { export() }.buttonStyle(.borderedProminent)
                if let exportURL {
                    ShareLink(item: exportURL) { Label("Save or Share Backup", systemImage: "square.and.arrow.up") }
                    #if os(macOS)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([exportURL]) }
                    #endif
                    Text("Save this temporary file to another location.").font(.caption)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding().tuneCard()
            VStack(alignment: .leading, spacing: 12) {
                Label("Restore on This Device", systemImage: "square.and.arrow.down").font(.headline)
                Text("Import your music first, then choose a backup. Only matching songs will be added. Playlists with the same name will merge without reordering existing songs.")
                    .font(.subheadline).foregroundStyle(TuneTheme.secondary)
                Button("Choose Backup…") { choosing = true }
                if let preview {
                    let additions = preview.additions(to: app.listening)
                    Divider()
                    Text("Matched: \(preview.matched) · Not found: \(preview.unmatched) · Ambiguous: \(preview.ambiguous)")
                    Text("New favorites: \(additions.favorites) · New playlists: \(additions.playlists) · Songs added to playlists: \(additions.entries)")
                    ForEach(Array(preview.names.prefix(8).enumerated()), id: \.offset) { _, name in
                        Text(name).font(.caption)
                    }
                    HStack {
                        Button("Cancel") { self.preview = nil }
                        Button("Confirm Merge") {
                            if app.editListening({ preview.merge(into: &$0) }) {
                                self.preview = nil
                                message = "Merged on this device."
                            }
                        }.buttonStyle(.borderedProminent)
                            .disabled(!app.canImport || additions == (0, 0, 0))
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding().tuneCard()
            if busy { ProgressView() }
            if let message { Text(message).foregroundStyle(TuneTheme.secondary) }
        }
        .disabled(busy || !app.listeningAvailable)
        .onChange(of: app.index.revision) { preview = nil }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.json]) { selection in
            guard case let .success(url) = selection else { return }
            let catalog = app.snapshot, revision = app.index.revision
            busy = true
            message = nil
            preview = nil
            Task {
                defer { busy = false }
                do {
                    let plan = try await Task.detached(priority: .userInitiated) {
                        try PlaylistBackup.preview(file: url, catalog: catalog)
                    }.value
                    if revision == app.index.revision { preview = plan }
                    else { message = "The library changed. Choose the backup again." }
                } catch { message = "Cannot read this backup. Choose a valid JSON backup created by Tinytune." }
            }
        }
    }

    private func export() {
        let catalog = app.snapshot, lists = app.listening
        busy = true
        message = nil
        exportURL = nil
        Task {
            defer { busy = false }
            do {
                exportURL = try await Task.detached(priority: .userInitiated) {
                    let bytes = try PlaylistBackup(library: lists, catalog: catalog).data()
                    let folder = FileManager.default.temporaryDirectory.appending(path: "TinytunePlaylistExport", directoryHint: .isDirectory)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let file = folder.appending(component: "听页歌单.json")
                    try bytes.write(to: file, options: .atomic)
                    return file
                }.value
            } catch { message = "Could not create the backup. Check available storage and playlist size." }
        }
    }
}
