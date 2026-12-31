import AppKit
import CoreText
import DesignSystem
import Domain
import Playback
import SwiftUI

enum FloatingLyricsFont {
    static let systemChoice = "system"
    static let candyChoice = "candy"
    @MainActor static let candyPostScriptName = NSFont(name: "SSRuanTangTi", size: NSFont.systemFontSize)?.fontName

    static func registerBundledFont() {
        guard let fontURL = Bundle.main.url(forResource: "上首软糖体", withExtension: "ttf") else { return }
        _ = CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, nil)
    }
}

struct FloatingLyricsDisplayStyle {
    static let verseSpacing: CGFloat = 4

    let fontSize: CGFloat
    let color: Color
    let fontName: String?
    let showsNext: Bool
    var previewFontSize: CGFloat { max(12, fontSize * 0.72) }

    func font(size: CGFloat) -> Font {
        guard let fontName else { return .system(size: size, weight: .semibold) }
        return .custom(fontName, size: size).weight(.semibold)
    }

    var verseHeightGuide: some View {
        // Measure Latin glyphs and 字 with the selected font, including CJK fallback.
        let sample = "Ag\u{5B57}"
        return VStack(spacing: Self.verseSpacing) {
            Text(verbatim: "\(sample)\n\(sample)\n\(sample)")
            if showsNext {
                Text(verbatim: sample)
                    .font(font(size: previewFontSize))
                    .lineLimit(1)
            }
        }
        .font(font(size: fontSize))
        .fixedSize(horizontal: false, vertical: true)
        .hidden()
        .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    @Entry var floatingLyricsStyle: FloatingLyricsDisplayStyle?
}

struct FloatingLyricsWindow: View {
    let app: AppState
    @AppStorage("macos.floatingLyrics.fontSize") private var fontSize = 30.0
    @AppStorage("macos.floatingLyrics.color") private var colorHex = "1DD7A0"
    @AppStorage("macos.floatingLyrics.font") private var fontChoice = FloatingLyricsFont.systemChoice
    @AppStorage("macos.floatingLyrics.showsNext") private var showsNext = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var isHovered = false
    @State private var showsAppearance = false
    @State private var customColorHex = "1DD7A0"
    @State private var justOpened = true

    private let colorPalette = ["1DD7A0", "168D6D", "2F80ED", "865DFF", "EF476F", "F08C32", "222222"]

    private var showsControls: Bool { justOpened || isHovered || showsAppearance || voiceOver }

    private var displayStyle: FloatingLyricsDisplayStyle {
        FloatingLyricsDisplayStyle(
            fontSize: fontSize, color: color(for: colorHex),
            fontName: fontChoice == FloatingLyricsFont.candyChoice ? FloatingLyricsFont.candyPostScriptName : nil,
            showsNext: showsNext)
    }

    private func color(for hex: String) -> Color {
        let rgb = UInt32(hex, radix: 16) ?? 0x1DD7A0
        return Color(red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    var body: some View {
        let style = displayStyle
        VStack(spacing: 0) {
            controls
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)
                .accessibilityHidden(!showsControls)
            ZStack {
                style.verseHeightGuide
                if app.player.current != nil {
                    LyricsPanel(app: app)
                        .environment(\.floatingLyricsStyle, style)
                } else {
                    Text("Ready to Play")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay { LyricsDragArea() }
                }
            }
            .font(style.font(size: style.fontSize))
            .multilineTextAlignment(.center)
            .foregroundStyle(style.color)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .frame(minWidth: 480)
        .background {
            if showsControls {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.regularMaterial)
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.14)) }
            }
        }
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: showsControls)
        .background {
            FloatingWindowConfiguration { isHovered = $0 }
                .accessibilityHidden(true)
        }
        .ignoresSafeArea(.container, edges: .top)
        .task {
            justOpened = true
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { justOpened = false }
        }
    }

    private var controls: some View {
        let player = app.player
        return HStack(spacing: 6) {
            control("Previous Track", symbol: "backward.end.fill", action: player.previous)
                .disabled(player.current == nil)
            control(player.phase == .playing ? "Pause" : "Play",
                    symbol: player.phase == .playing ? "pause.fill" : "play.fill", action: player.toggle)
                .disabled(player.current == nil || player.phase == .loading)
            control("Next Track", symbol: "forward.end.fill", action: player.next)
                .disabled(!player.canGoNext)

            Text(player.current?.metadata.title ?? "")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .overlay { LyricsDragArea() }

            control("Reload Lyrics", symbol: "arrow.clockwise", action: app.reloadLyrics)
                .disabled(player.current == nil)
                .accessibilityIdentifier("floating-reload")
            control("Lyrics Appearance", symbol: "gearshape") {
                customColorHex = colorHex
                showsAppearance.toggle()
            }
            .accessibilityIdentifier("floating-appearance")
            .popover(isPresented: $showsAppearance) { appearance.environment(\.locale, AppLanguage.locale) }
            control("Close", symbol: "xmark") { dismiss() }
                .accessibilityIdentifier("floating-close")
        }
        .padding(.horizontal, 10)
        .padding(.top, 5)
    }

    private func control(_ label: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }

    private var appearance: some View {
        let lyricsColor = displayStyle.color
        return VStack(alignment: .leading, spacing: 12) {
            if FloatingLyricsFont.candyPostScriptName != nil {
                Label("Lyrics Font", systemImage: "textformat")
                    .font(.subheadline.weight(.semibold))
                Picker("Lyrics Font", selection: $fontChoice) {
                    Text("System Font").tag(FloatingLyricsFont.systemChoice)
                    Text("Shangshou Ruantang").tag(FloatingLyricsFont.candyChoice)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Divider()
            }

            HStack {
                Label("Font Size", systemImage: "textformat.size")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(Int(fontSize)) pt")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    fontSize = max(16, fontSize - 1)
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 24, height: 24)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Decrease Font Size"))
                .disabled(fontSize <= 16)

                Slider(value: $fontSize, in: 16...56, step: 1)
                    .tint(lyricsColor)
                    .accessibilityLabel(Text("Font Size"))

                Button {
                    fontSize = min(56, fontSize + 1)
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 24, height: 24)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Increase Font Size"))
                .disabled(fontSize >= 56)
            }

            Text("Aa")
                .font(displayStyle.font(size: fontSize))
                .foregroundStyle(lyricsColor)
                .frame(maxWidth: .infinity, minHeight: 72)
                .accessibilityHidden(true)

            Divider()

            HStack {
                Label("Lyrics Color", systemImage: "paintpalette")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Circle()
                    .fill(lyricsColor)
                    .frame(width: 18, height: 18)
                    .overlay(Circle().stroke(Color.black.opacity(0.14), lineWidth: 1))
            }

            HStack(spacing: 6) {
                ForEach(colorPalette, id: \.self) { hex in
                    Button {
                        selectColor(hex)
                    } label: {
                        Circle()
                            .fill(color(for: hex))
                            .frame(width: 22, height: 22)
                            .padding(3)
                            .overlay {
                                Circle().stroke(colorHex == hex ? Color.accentColor : .clear, lineWidth: 2)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: hex))
                    .accessibilityAddTraits(colorHex == hex ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)

            HStack(spacing: 8) {
                Text("HEX")
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("RRGGBB", text: $customColorHex)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 88)
                    .onChange(of: customColorHex) { _, value in
                        applyCustomColor(value)
                    }
                    .onSubmit { applyCustomColor(customColorHex, restoreInvalid: true) }
                    .accessibilityLabel(Text("Lyrics Color"))
            }

            Divider()
            Toggle("Show Next Line", isOn: $showsNext)
                .accessibilityIdentifier("floating-next-toggle")
            Button("Reset Appearance") {
                fontChoice = FloatingLyricsFont.systemChoice
                fontSize = 30
                selectColor("1DD7A0")
                showsNext = false
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(15)
        .frame(width: 286)
    }

    private func selectColor(_ hex: String) {
        colorHex = hex
        customColorHex = hex
    }

    private func applyCustomColor(_ value: String, restoreInvalid: Bool = false) {
        var hex = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            if restoreInvalid { customColorHex = colorHex }
            return
        }
        selectColor(hex.uppercased())
    }
}

struct FloatingLyricsContent: View {
    let content: LyricsContent
    let track: Track
    let player: Player
    let style: FloatingLyricsDisplayStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch content {
        case .loading:
            status("Loading lyrics")
        case .missing:
            status("No lyrics for this song")
        case .failed:
            status("Could not read lyrics")
        case .loaded(let lyrics):
            let document = lyrics.document
            if document.cues.isEmpty {
                TuneScrollView {
                    Text(document.plainText)
                        .font(style.font(size: style.fontSize))
                        .lineSpacing(6)
                        .frame(maxWidth: .infinity)
                        .overlay { LyricsDragArea() }
                        .accessibilityIdentifier("floating-plain-lyrics")
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                timed(FloatingLyricFrame(document: document, position: player.position, showsNext: style.showsNext))
            }
        }
    }

    private func status(_ message: LocalizedStringKey) -> some View {
        Text(message)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { LyricsDragArea() }
            .accessibilityIdentifier("floating-lyrics-status")
    }

    @ViewBuilder private func timed(_ frame: FloatingLyricFrame) -> some View {
        if frame.current == nil && !frame.showsTitle && frame.next == nil {
            Color.clear.overlay { LyricsDragArea() }
        } else {
            // Keep the chosen size even when a longer line wraps or has a translation.
            ViewThatFits(in: .vertical) {
                verse(frame)
                TuneScrollView { verse(frame) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(frame.current)
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: frame.current)
        }
    }

    private func verse(_ frame: FloatingLyricFrame) -> some View {
        VStack(spacing: FloatingLyricsDisplayStyle.verseSpacing) {
            if let current = frame.current {
                Text(current)
                    .accessibilityIdentifier("floating-current-lyric")
            } else if frame.showsTitle {
                Label(track.metadata.title, systemImage: "music.note")
                    .accessibilityIdentifier("floating-track-title")
            }
            if let next = frame.next {
                let standalone = frame.current == nil && !frame.showsTitle
                Text(next)
                    .font(style.font(size: standalone ? style.fontSize : style.previewFontSize))
                    .opacity(0.8)
                    .lineLimit(standalone ? nil : 1)
                    .accessibilityIdentifier("floating-next-lyric")
            }
        }
        .font(style.font(size: style.fontSize))
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        // Keep the drag view inside the scroll view so wheel events reach it.
        .overlay { LyricsDragArea() }
    }
}

/// Restrict dragging to the lyric and title regions. AppKit handles the drag and screen edges.
private struct LyricsDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
}

private struct FloatingWindowConfiguration: NSViewRepresentable {
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> WindowMarker {
        let view = WindowMarker()
        // The overlay should also respond when another app has keyboard focus.
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
                                            owner: view, userInfo: nil))
        return view
    }

    func updateNSView(_ view: WindowMarker, context: Context) { view.onHover = onHover }

    final class WindowMarker: NSView {
        var onHover: ((Bool) -> Void)?
        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            for name in [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification, NSWindow.willCloseNotification] {
                center.removeObserver(self, name: name, object: nil)
                if window != nil {
                    center.addObserver(self, selector: #selector(libraryWindowChanged), name: name, object: nil)
                }
            }
            guard let window else { return }
            window.level = .floating
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.isMovableByWindowBackground = true
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.standardWindowButton(.closeButton)?.isHidden = true
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true
            window.setFrameAutosaveName("FloatingLyricsWindow")
        }

        @objc private func libraryWindowChanged(_ notification: Notification) {
            guard let window, let host = notification.object as? NSWindow,
                  host.identifier?.rawValue == "library" else { return }
            switch notification.name {
            case NSWindow.willCloseNotification:
                window.close()
            case NSWindow.willBeginSheetNotification:
                // Don't cover the file picker, lyric preview or deletion confirmation.
                window.level = .normal
                if window.isVisible { window.order(.below, relativeTo: host.windowNumber) }
            case NSWindow.didEndSheetNotification:
                window.level = .floating
            default:
                break
            }
        }
    }
}
