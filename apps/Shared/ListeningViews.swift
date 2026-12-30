import DesignSystem
import Domain
import Library
import Playback
import SwiftUI

enum PersonalList: Hashable {
    case favorites, recent, playlist(UUID)
}

struct PlaylistDraft: Identifiable {
    let id = UUID()
    var existing: ListeningLibrary.Playlist?
    var firstSong: UUID?
}

struct PlaylistEditor: View {
    let app: AppState
    let draft: PlaylistDraft
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var name: String
    @State private var failed = false

    init(app: AppState, draft: PlaylistDraft) {
        self.app = app
        self.draft = draft
        _name = State(initialValue: draft.existing?.name ?? "")
    }

    private var valid: Bool { app.listening.acceptsName(name, excluding: draft.existing?.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            (draft.existing == nil ? Text("New Playlist") : Text("Rename Playlist"))
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            TextField("Playlist name", text: $name)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit(save)
            if !valid && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("A playlist with this name already exists.").foregroundStyle(TuneTheme.problem)
            }
            if failed { Text("Could not save changes to your lists.").foregroundStyle(TuneTheme.problem) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(24)
        .foregroundStyle(TuneTheme.primary)
        .tint(TuneTheme.accent)
        .onAppear { focused = true }
        #if os(macOS)
        .frame(width: 360)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    private func save() {
        guard valid else { return }
        let saved = app.editListening {
            if let existing = draft.existing { $0.rename(existing.id, to: name) }
            else { $0.create(name, firstSong: draft.firstSong) }
        }
        if saved { dismiss() } else { failed = true }
    }
}

struct FavoriteAction: View {
    let app: AppState
    let song: UUID

    var body: some View {
        let saved = app.listening.favorites.contains(song)
        let title: LocalizedStringKey = saved ? "Remove from Favorites" : "Add to Favorites"
        Button {
            app.editListening { $0.toggleFavorite(song) }
        } label: {
            Label(title, systemImage: saved ? "heart.fill" : "heart")
        }
        .disabled(!app.listeningAvailable)
        .help(Text(title))
    }
}

#if os(macOS)
struct PlayerMenuIcon: View {
    let title: LocalizedStringKey
    let symbol: String

    init(_ title: LocalizedStringKey, symbol: String) {
        self.title = title
        self.symbol = symbol
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .regular))
            .frame(width: 20, height: 20)
            .accessibilityLabel(title)
    }
}
#endif

struct AddToPlaylistMenu: View {
    let app: AppState
    let song: UUID
    @Binding var draft: PlaylistDraft?
    var inPlayer = false

    var body: some View {
        Menu {
            Button("New Playlist", systemImage: "plus") { draft = PlaylistDraft(firstSong: song) }
            if !app.listening.playlists.isEmpty { Divider() }
            ForEach(app.listening.playlists) { playlist in
                let included = playlist.songIDs.contains(song)
                Button {
                    app.editListening { $0.add([song], to: playlist.id) }
                } label: {
                    Label(playlist.name, systemImage: included ? "checkmark" : "music.note.list")
                }
                .disabled(included)
            }
        } label: {
            #if os(macOS)
            if inPlayer {
                PlayerMenuIcon("Add to Playlist", symbol: "text.badge.plus")
            } else {
                Label("Add to Playlist", systemImage: "text.badge.plus")
            }
            #else
            Label("Add to Playlist", systemImage: "text.badge.plus")
            #endif
        }
        .help("Add to Playlist")
        .disabled(!app.listeningAvailable)
    }
}

struct NowPlayingActions: View {
    let app: AppState
    @State private var draft: PlaylistDraft?

    var body: some View {
        if let song = app.player.current {
            FavoriteAction(app: app, song: song.id)
                .labelStyle(.iconOnly)
            AddToPlaylistMenu(app: app, song: song.id, draft: $draft, inPlayer: true)
                .labelStyle(.iconOnly)
                .sheet(item: $draft) { PlaylistEditor(app: app, draft: $0).environment(\.locale, AppLanguage.locale) }
            SleepTimerMenu(player: app.player)
        }
    }
}

private struct SleepTimerMenu: View {
    let player: Player

    var body: some View {
        Menu {
            if player.sleepTimer != nil {
                timerStatus
                Divider()
            }
            ForEach([15, 30, 45, 60], id: \.self) { minutes in
                Button("\(minutes) minutes") {
                    player.setSleepTimer(.deadline(Date().addingTimeInterval(Double(minutes * 60))))
                }
            }
            Button("Stop after this song", systemImage: "music.note") { player.setSleepTimer(.trackEnd) }
                .disabled(player.phase == .ended || player.phase == .loading)
            if player.sleepTimer != nil {
                Divider()
                Button("Cancel Sleep Timer", systemImage: "xmark") { player.setSleepTimer(nil) }
            }
        } label: {
            HStack(spacing: 4) {
                #if os(macOS)
                PlayerMenuIcon("Sleep Timer", symbol: player.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill")
                if case .deadline(let date) = player.sleepTimer {
                    Text(date, style: .timer).font(.caption.monospacedDigit()).fixedSize()
                }
                #else
                Image(systemName: player.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill")
                #endif
            }
        }
        .accessibilityLabel("Sleep Timer")
        .accessibilityValue(timerStatus)
        .help(timerStatus)
    }

    private var timerStatus: Text {
        switch player.sleepTimer {
        case .deadline(let date): Text(date, style: .timer)
        case .trackEnd: Text("Stop after this song")
        case nil: Text("Sleep Timer")
        }
    }
}

struct PersonalLibrary: View {
    let app: AppState
    @State private var draft: PlaylistDraft?
    @State private var deleting: ListeningLibrary.Playlist?

    var body: some View {
        CatalogScroll {
            #if os(iOS)
            VStack(spacing: 0) {
                link(.favorites, name: "Favorites", symbol: "heart.fill", count: app.listening.favorites.count)
                Divider().padding(.leading, 62)
                link(.recent, name: "Recently Played", symbol: "clock.arrow.circlepath", count: app.listening.recent.count)
            }.tuneCard()
            bluetoothLyricsToggle
            #endif
            HStack {
                Text("My Playlists").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { draft = PlaylistDraft() } label: {
                    Label("New Playlist", systemImage: "plus")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain).foregroundStyle(TuneTheme.accent)
                .disabled(!app.listeningAvailable)
            }
            if app.listening.playlists.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "music.note.list").font(.largeTitle).foregroundStyle(TuneTheme.accent)
                    Text("Create a playlist to collect songs for any occasion.")
                        .font(.subheadline).multilineTextAlignment(.center).foregroundStyle(TuneTheme.secondary)
                }
                .frame(maxWidth: .infinity).padding(28).tuneCard()
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(app.listening.playlists) { list in
                        HStack(spacing: 8) {
                            NavigationLink(value: Page.personal(.playlist(list.id))) {
                                HStack(spacing: 12) {
                                    ArtworkTile(artwork: list.songIDs.lazy.compactMap { app.tracksByID[$0]?.artwork }.first,
                                                size: 44)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(list.name).font(.body.weight(.medium))
                                        Text("\(list.songIDs.count) songs").font(.subheadline).foregroundStyle(TuneTheme.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu { playlistActions(list) }
                            Menu { playlistActions(list) } label: {
                                Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
                            }
                            #if os(macOS)
                            .menuStyle(.borderlessButton)
                            #endif
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .accessibilityLabel("Playlist Options")
                        }
                        .padding(.horizontal, 14)
                        if list.id != app.listening.playlists.last?.id { Divider().padding(.leading, 70) }
                    }
                }.tuneCard()
            }
        }
        .foregroundStyle(TuneTheme.primary)
        .sheet(item: $draft) { PlaylistEditor(app: app, draft: $0).environment(\.locale, AppLanguage.locale) }
        .alert("Delete Playlist?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { list in
            Button("Cancel", role: .cancel) {}
            Button("Delete Playlist", role: .destructive) { app.editListening { $0.delete(list.id) } }
        } message: { list in Text("“\(list.name)” will be deleted. Your songs will stay in the library.") }
    }

    @ViewBuilder private func playlistActions(_ list: ListeningLibrary.Playlist) -> some View {
        Button("Rename Playlist", systemImage: "pencil") { draft = PlaylistDraft(existing: list) }
        Button("Delete Playlist", systemImage: "trash", role: .destructive) { deleting = list }
    }

    #if os(iOS)
    private var bluetoothLyricsToggle: some View {
        @Bindable var app = app
        return VStack(alignment: .leading, spacing: 8) {
            Toggle("Bluetooth Lyrics", isOn: $app.bluetoothLyricsEnabled)
                .font(.body.weight(.medium))
                .accessibilityIdentifier("bluetooth-lyrics")
            if app.bluetoothLyricsEnabled {
                Divider()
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
        .padding(14)
        .tuneCard()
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

    private func link(_ list: PersonalList, name: LocalizedStringKey, symbol: String, count: Int) -> some View {
        NavigationLink(value: Page.personal(list)) {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(TuneTheme.accent)
                    .frame(width: 36, height: 36).background(TuneTheme.subtle, in: .rect(cornerRadius: 10))
                Text(name).font(.body.weight(.medium))
                Spacer()
                Text(count, format: .number).monospacedDigit().foregroundStyle(TuneTheme.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(TuneTheme.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    #endif
}

struct PersonalSongs: View {
    let app: AppState
    let list: PersonalList
    let showSources: () -> Void
    @State private var adding = false
    @State private var clearing = false

    private var playlist: ListeningLibrary.Playlist? {
        guard case .playlist(let id) = list else { return nil }
        return app.listening.playlist(id)
    }

    private var name: String {
        switch list {
        case .favorites: String(localized: "Favorites", bundle: AppLanguage.bundle, locale: AppLanguage.locale)
        case .recent: String(localized: "Recently Played", bundle: AppLanguage.bundle, locale: AppLanguage.locale)
        case .playlist: playlist?.name ?? ""
        }
    }

    private var songIDs: [UUID] {
        switch list {
        case .favorites: app.listening.favorites
        case .recent: app.listening.recent
        case .playlist: playlist?.songIDs ?? []
        }
    }

    var body: some View {
        let ids = songIDs
        let tracks = ids.compactMap { app.tracksByID[$0] }
        CatalogScroll {
            #if os(macOS)
            Text(name).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            #endif
            HStack {
                Text("\(tracks.count) songs").foregroundStyle(TuneTheme.secondary).font(.subheadline.monospacedDigit())
                Spacer()
                if list == .recent && !ids.isEmpty {
                    Button("Clear History") { clearing = true }
                } else if playlist != nil {
                    Button("Add Songs", systemImage: "plus") { adding = true }
                }
            }
            if tracks.count < ids.count || tracks.contains(where: { app.unavailable.contains($0.rootID) }) {
                SourceBanner(showSources: showSources)
            }
            if !tracks.isEmpty {
                Button { app.playAll(tracks) } label: { Label("Play All", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
                    .disabled(!tracks.contains { !app.unavailable.contains($0.rootID) })
                SongRows(app: app, tracks: tracks, playCollection: tracks, showSources: showSources, playlistID: playlist?.id)
            } else if ids.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: list == .favorites ? "heart" : list == .recent ? "clock" : "music.note.list")
                        .font(.largeTitle).foregroundStyle(TuneTheme.accent)
                    Text(emptyHint).multilineTextAlignment(.center).foregroundStyle(TuneTheme.secondary)
                }.frame(maxWidth: .infinity).padding(28).tuneCard()
            }
        }
        .foregroundStyle(TuneTheme.primary)
        .navigationTitle(name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(isPresented: $adding) {
            if let playlist { SongPicker(app: app, playlist: playlist).environment(\.locale, AppLanguage.locale) }
        }
        .alert("Clear Listening History?", isPresented: $clearing) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { app.editListening { $0.clearRecent() } }
        } message: { Text("This only clears Recently Played on this device.") }
    }

    private var emptyHint: LocalizedStringKey {
        switch list {
        case .favorites: "Tap the heart in Now Playing to save a song."
        case .recent: "Songs you play will appear here."
        case .playlist: "Use Add Songs to choose music from your library."
        }
    }
}

private struct SongPicker: View {
    let app: AppState
    let playlist: ListeningLibrary.Playlist
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<UUID> = []
    @State private var query = ""
    @State private var failed = false

    private struct Request: Equatable {
        let query: LibraryIndex.Query
        let revision: UUID
        let excluded: [UUID]
    }

    @State private var resolved: (request: Request, songs: [Track], hasAvailable: Bool)?

    var body: some View {
        let index = app.index
        let request = Request(query: .init(query), revision: index.revision, excluded: playlist.songIDs)
        let ready = resolved?.request == request
        let results = ready ? resolved?.songs ?? [] : []
        NavigationStack {
            List(results) { song in
                Button {
                    if !selection.insert(song.id).inserted { selection.remove(song.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selection.contains(song.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundStyle(TuneTheme.accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.metadata.title)
                            Text(song.displayArtist).font(.caption).foregroundStyle(TuneTheme.secondary)
                        }
                        Spacer()
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection.contains(song.id) ? .isSelected : [])
            }
            .overlay {
                if !ready { ProgressView("Searching…") }
                else if resolved?.hasAvailable == false { ContentUnavailableView("No more songs to add", systemImage: "music.note") }
                else if results.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .navigationTitle(String(localized: "Add Songs", bundle: AppLanguage.bundle, locale: AppLanguage.locale))
            .searchable(text: $query, prompt: "Title, artist or album")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add \(selection.count) songs") {
                        let ids = index.catalogTracks.compactMap { selection.contains($0.id) ? $0.id : nil }
                        if app.editListening({ $0.add(ids, to: playlist.id) }) { dismiss() }
                        else { failed = true }
                    }.disabled(selection.isEmpty || !ready)
                }
            }
            .alert("Could not save changes to your lists.", isPresented: $failed) { Button("OK") {} }
        }
        .tint(TuneTheme.accent)
        .task(id: request) {
            guard !ready else { return }
            if !request.query.isEmpty, resolved?.request.query != request.query {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            let worker = Task.detached(priority: .userInitiated) {
                try index.playlistCandidates(matching: request.query, excluding: request.excluded)
            }
            let result = await withTaskCancellationHandler {
                try? await worker.value
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let result, app.index.revision == request.revision,
                  LibraryIndex.Query(query) == request.query else { return }
            resolved = (request, result.songs, result.hasAvailable)
        }
        #if os(macOS)
        .frame(width: 500, height: 460)
        #endif
    }
}
