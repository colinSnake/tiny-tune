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
