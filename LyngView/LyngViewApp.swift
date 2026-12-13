import SwiftUI
import UIKit

private struct PlaybackProgressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
    }
}

private struct InformationScrollMetrics: Equatable {
    let contentHeight: CGFloat
    let offset: CGFloat
    let maximumOffset: CGFloat
    let restorationAnchorOffset: CGFloat
    let appearance: Int
}

private struct InformationScrollMetricsKey: PreferenceKey {
    static var defaultValue: InformationScrollMetrics? { nil }
    static func reduce(value: inout InformationScrollMetrics?, nextValue: () -> InformationScrollMetrics?) {
        if let next = nextValue() { value = next }
    }
}


private struct ScrollCues: View {
    let above: Bool
    let below: Bool

    var body: some View {
        VStack(spacing: 0) {
            if above { Image(systemName: "chevron.up").frame(height: 24).accessibilityHidden(true) }
            Spacer(minLength: 0)
            if below { Image(systemName: "chevron.down").frame(height: 24).accessibilityHidden(true) }
        }
        .font(.system(size: 23, weight: .semibold))
        .foregroundStyle(.white.opacity(0.82))
        .allowsHitTesting(false)
    }
}

private func connectionLabel(_ title: String, symbol: String = "exclamationmark.circle") -> some View {
    Label(title, systemImage: symbol)
        .accessibilityRepresentation { Text(verbatim: title) }
}

private enum DiagnosticFocus: Hashable { case reading, reconnect, refresh, back }

private struct DiagnosticReader<Content: View>: View {
    @FocusState.Binding var focus: DiagnosticFocus?
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scroll = ScrollRange()

    private struct ScrollRange: Equatable {
        var offset: CGFloat = 0
        var maximum: CGFloat = 0
        var step: CGFloat = 0
        var above: Bool { offset > 1 }
        var below: Bool { offset < maximum - 1 }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content
                    .onGeometryChange(for: ScrollRange.self) { geometry in
                        guard let viewport = geometry.bounds(of: .scrollView) else { return ScrollRange() }
                        return ScrollRange(offset: viewport.minY,
                                           maximum: max(0, geometry.size.height - viewport.height),
                                           step: max(1, viewport.height - 96))
                    } action: { scroll = $0 }
                    .id("diagnosticContent")
            }
            .mask {
                VStack(spacing: 0) {
                    if scroll.above {
                        LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                            .frame(height: 36)
                    }
                    Color.white
                    if scroll.below {
                        LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 36)
                    }
                }
            }
            .padding(24)
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: .reading)
            .overlay { ScrollCues(above: scroll.above, below: scroll.below) }
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(focus == .reading ? .white.opacity(0.55) : .clear, lineWidth: 2)
            }
            .onMoveCommand { direction in
                if direction == .down && !scroll.below { focus = .back; return }
                guard (direction == .down && scroll.below) || (direction == .up && scroll.above) else { return }
                focus = .reading
                let target = scroll.offset + (direction == .down ? scroll.step : -scroll.step)
                // Align the same fraction of the content and viewport for an exact page offset.
                let anchor = UnitPoint(x: 0.5, y: min(1, max(0, target / scroll.maximum)))
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    proxy.scrollTo("diagnosticContent", anchor: anchor)
                }
            }
        }
    }
}

private struct PresetNamePreview: View {
    let title: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var offset: CGFloat = 0

    private static let font = UIFont.systemFont(ofSize: 32)
    static let height = ceil(font.lineHeight) * 3

    var body: some View {
        Text(verbatim: title)
            .font(Font(Self.font))
            .foregroundStyle(.white.opacity(contrast == .increased ? 1 : 0.78))
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { text in
                    Color.clear.task(id: text.size) {
                        offset = 0
                        let lines = (text.size.height / Self.font.lineHeight).rounded()
                        guard lines > 3 else { return }
                        let lineHeight = text.size.height / lines
                        do {
                            try await Task.sleep(for: .seconds(1.5))
                            while true {
                                for line in 1...Int(lines - 3) {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                                        offset = CGFloat(line) * lineHeight
                                    }
                                    try await Task.sleep(for: .seconds(3))
                                }
                                offset = 0
                                try await Task.sleep(for: .seconds(4))
                            }
                        } catch { return }
                    }
                }
            }
            .offset(y: -offset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.height, alignment: .top)
            .clipped()
    }
}

private struct PresetOverflowKey: PreferenceKey {
    static let defaultValue: Set<Int> = []
    static func reduce(value: inout Set<Int>, nextValue: () -> Set<Int>) {
        value.formUnion(nextValue())
    }
}

private struct PresetTile: View {
    let preset: SavedPreset
    let presets: [SavedPreset]
    let active: Bool
    let pending: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 24) {
            Text(verbatim: String(format: "%02d", preset.id))
                .font(.system(size: 46, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.65))
                .frame(minWidth: 60, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                let font = UIFont.systemFont(ofSize: 32, weight: .semibold)
                let height = ceil(font.lineHeight) * 3
                ViewThatFits(in: .vertical) {
                    Text(verbatim: preset.title).fixedSize(horizontal: false, vertical: true)
                    GeometryReader { area in
                        let label = PresetPanelOpening.compactTitle(for: preset, among: presets) { candidate in
                            let size = CGSize(width: area.size.width, height: .greatestFiniteMagnitude)
                            return (candidate as NSString).boundingRect(
                                with: size, options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil
                            ).height <= height
                        }
                        Text(verbatim: label)
                            .lineLimit(3).truncationMode(.tail)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }
                    .preference(key: PresetOverflowKey.self, value: [preset.id])
                }
                .font(Font(font))
                .frame(maxWidth: .infinity, maxHeight: height, alignment: .leading)
                if pending {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(L10n.text("Switching preset"))
                    }
                    .font(.system(size: 26))
                } else if active {
                    Label(L10n.text("Playing source"), systemImage: "speaker.wave.2.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(.mint)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: PresetGrid.tileHeight)
        .background(Color.white.opacity(0.07))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(focused ? Color.white : .clear, lineWidth: contrast == .increased ? 7 : 5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .ignore)
    }
}

// Keep all 20 slots eligible for focus, with one stable identity even across row changes.
private struct PresetGrid: Layout {
    private let spacing: CGFloat = 32
    static let tileHeight: CGFloat = 180
    static let inset: CGFloat = 24
    var pageHeight: CGFloat { Self.tileHeight * 3 + spacing * 2 + Self.inset * 2 }
    private static let fade: CGFloat = 28

    struct Edges: Equatable {
        var topRow: Int?
        var bottomRow: Int?
    }

    // Report only changes of edge row, not every frame of a focus scroll.
    func edges(in grid: GeometryProxy, rows: Int) -> Edges {
        guard rows > 0, let viewport = grid.bounds(of: .scrollView) else { return Edges() }
        let pitch = (grid.size.height + spacing) / CGFloat(rows)
        let clearance = Self.fade + spacing / 2
        return Edges(
            topRow: viewport.minY > 0 ? Int((viewport.minY + clearance) / pitch) : nil,
            bottomRow: viewport.maxY < grid.size.height ? Int((viewport.maxY - clearance) / pitch) : nil
        )
    }

    static func mask(edges: Edges, focusedRow: Int?) -> some View {
        VStack(spacing: 0) {
            if let top = edges.topRow, top != focusedRow {
                LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                    .frame(height: fade)
            }
            Color.white
            if let bottom = edges.bottomRow, bottom != focusedRow {
                LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: fade)
            }
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let tile = subviews.first else { return .zero }
        let width = proposal.width ?? tile.sizeThatFits(.unspecified).width * 2 + spacing
        let height = tile.sizeThatFits(.init(width: max(0, width - spacing) / 2, height: nil)).height
        let rows = CGFloat((subviews.count + 1) / 2)
        return CGSize(width: width, height: rows * height + (rows - 1) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let width = max(0, bounds.width - spacing) / 2
        let stride = (bounds.height + spacing) / CGFloat((subviews.count + 1) / 2)
        for (index, tile) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index % 2) * (width + spacing)
            let y = bounds.minY + CGFloat(index / 2) * stride
            tile.place(at: CGPoint(x: x, y: y), proposal: .init(width: width, height: stride - spacing))
        }
    }
}

private struct PresetSheet: View {
    @ObservedObject var store: PlaybackStore
    @Binding var showingPresets: Bool
    @Binding var presetPanel: PresetPanelOpening
    let host: String
    @Environment(\.resetFocus) private var resetFocus
    @State private var pendingPresetID: Int?
    @State private var awaitingPresetFocus = true
    @State private var lastPresetID: Int?
    @State private var overflowingPresets = Set<Int>()
    @State private var edges = PresetGrid.Edges()
    @FocusState private var presetFocus: PresetPanelOpening.Focus?
    @Namespace private var presetFocusScope

    private var focusedRow: Int? {
        guard case let .preset(id) = presetFocus else { return nil }
        return store.presets.firstIndex(where: { $0.id == id }).map { $0 / 2 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            let activeID = store.presets.first(where: { $0.matchesSource(in: store.playback) })?.id
            HStack(spacing: 32) {
                Text(L10n.text("Saved presets")).font(.title)
                if store.presetSubscriptionActive, store.hasSavedPresets == true {
                    Text(L10n.format("%@ of %@ saved", String(store.presets.count), String(AmplifierAPI.presetCapacity)))
                        .font(.system(size: 28).monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 380)
            }
            if !store.connected {
                Text(L10n.text("Not connected to the amplifier.")).foregroundStyle(.orange)
            } else if store.presetError != nil {
                Text(L10n.text("Could not read the preset list. Try refreshing."))
                    .font(.system(size: 30)).foregroundStyle(.orange)
            } else if !store.presetSubscriptionActive || store.hasSavedPresets == nil {
                ProgressView(L10n.text("Loading presets"))
            } else if store.presets.isEmpty {
                Text(L10n.text("No saved presets on the amplifier."))
            }
            if store.connected, presetPanel.activationFailed, let message = store.commandMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if store.connected && store.presetSubscriptionActive {
                ScrollViewReader { proxy in
                    let grid = PresetGrid()
                    let rows = (store.presets.count + 1) / 2
                    ScrollView {
                        grid {
                            ForEach(store.presets) { preset in
                                presetButton(preset, active: activeID == preset.id)
                                    .onMoveCommand { moveInGrid($0, from: preset.id) }
                            }
                        }
                        .onGeometryChange(for: PresetGrid.Edges.self) { geometry in
                            grid.edges(in: geometry, rows: rows)
                        } action: { edges = $0 }
                        .padding(PresetGrid.inset)
                    }
                    .frame(maxHeight: grid.pageHeight)
                    .onChange(of: focusedRow) { _, row in
                        guard let row, row == edges.topRow || row == edges.bottomRow,
                              case let .preset(id) = presetFocus else { return }
                        proxy.scrollTo(id, anchor: .center)
                    }
                    .mask { PresetGrid.mask(edges: edges, focusedRow: focusedRow) }
                    .overlay { ScrollCues(above: edges.topRow != nil, below: edges.bottomRow != nil) }
                    .onPreferenceChange(PresetOverflowKey.self) { overflowingPresets = $0 }
                    .onChange(of: store.presets.map(\.id)) { _, ids in
                        let target = PresetPanelOpening.focusAfterPresetsChange(
                            presetFocus, connected: store.connected, presetIDs: ids)
                        if case let .preset(id) = target { proxy.scrollTo(id, anchor: .center) }
                        if target != presetFocus { presetFocus = target }
                    }
                }
            }
            HStack {
                if store.connected {
                    Button(L10n.text("Refresh")) { Task { await store.loadPresets() } }
                        .disabled(!store.presetSubscriptionActive || store.loadingPresets || store.sending)
                        .focused($presetFocus, equals: .refresh)
                        .prefersDefaultFocus(store.presets.isEmpty, in: presetFocusScope)
                }
                Button(L10n.text("Close")) { showingPresets = false }
                    .focused($presetFocus, equals: .close)
                    .prefersDefaultFocus(!store.connected, in: presetFocusScope)
                if !store.presets.isEmpty {
                    Color.clear.frame(height: overflowingPresets.isEmpty ? 68 : PresetNamePreview.height)
                        .overlay(alignment: .leading) {
                            if case .preset(let id) = presetFocus, overflowingPresets.contains(id),
                               let item = store.presets.first(where: { $0.id == id }) {
                                PresetNamePreview(title: item.title).id(item.title).id(id)
                            }
                        }
                        .padding(.leading, 32)
                        .accessibilityHidden(true)
                }
            }
            .onMoveCommand { direction in
                guard direction == .up, store.connected, !store.loadingPresets, !store.sending else { return }
                if let lastPresetID, store.presets.contains(where: { $0.id == lastPresetID }) {
                    presetFocus = .preset(lastPresetID)
                } else if let first = store.presets.first {
                    presetFocus = .preset(first.id)
                }
            }
        }
        .padding(.horizontal, 64)
        .padding(.vertical, store.presets.count > 4 ? 32 : 64)
        .frame(minWidth: 1100, idealWidth: 1500, maxWidth: 1600)
        .onDisappear {
            presetPanel.close()
            pendingPresetID = nil
            awaitingPresetFocus = false
        }
        .onChange(of: presetFocus) { previous, focus in
            // Native Up can land in the longer left column before the footer handles the press.
            if case .preset(let id) = focus {
                if previous == .refresh || previous == .close,
                   let lastPresetID, id != lastPresetID, store.presets.contains(where: { $0.id == lastPresetID }) {
                    presetFocus = .preset(lastPresetID)
                    return
                }
                lastPresetID = id
            }
            // Redirect the sheet's first native focus only, never a later player update.
            guard awaitingPresetFocus, case .preset = focus else { return }
            awaitingPresetFocus = false
            if let active = store.presets.first(where: { $0.matchesSource(in: store.playback) }) {
                presetFocus = .preset(active.id)
            }
        }
        .onChange(of: store.connected) { _, connected in
            presetFocus = PresetPanelOpening.focusAfterConnectionChange(presetFocus, connected: connected)
        }
        .focusScope(presetFocusScope)
        .onExitCommand { showingPresets = false }
        .task(id: "\(host)|\(store.connected)|\(store.presetSubscriptionActive)") {
            let panelID = presetPanel.id
            if store.connected {
                guard store.presetSubscriptionActive else { return }
                await store.loadPresets(refresh: false)
            }
            guard !Task.isCancelled, presetPanel.isCurrent(panelID, presented: showingPresets) else { return }
            if store.presets.isEmpty || !store.connected {
                awaitingPresetFocus = false
                presetFocus = store.connected ? .refresh : .close
            } else if awaitingPresetFocus {
                resetFocus(in: presetFocusScope)
            }
            // Only slots 0–9 have live notifications. Read the full page while browsing,
            // without disabling the grid or resetting focus on each refresh.
            while store.connected && store.presetSubscriptionActive {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard !Task.isCancelled, presetPanel.isCurrent(panelID, presented: showingPresets) else { return }
                await store.refreshVisiblePresets()
            }
        }
    }

    private func moveInGrid(_ direction: MoveCommandDirection, from id: Int) {
        let presets = store.presets
        guard let index = presets.firstIndex(where: { $0.id == id }) else { return }
        switch direction {
        case .down: presetFocus = PresetPanelOpening.down(from: index, in: presets)
        case .up where index >= 2: presetFocus = .preset(presets[index - 2].id)
        case .left where !index.isMultiple(of: 2): presetFocus = .preset(presets[index - 1].id)
        case .right where index.isMultiple(of: 2) && index + 1 < presets.count:
            presetFocus = .preset(presets[index + 1].id)
        default: break
        }
    }

    private func presetButton(_ preset: SavedPreset, active: Bool) -> some View {
        Button {
            let panelID = presetPanel.beginActivation()
            pendingPresetID = preset.id
            Task {
                let result = await store.playPreset(preset)
                #if DEBUG && targetEnvironment(simulator)
                var releasedHold = false
                if result == .confirmed, ProcessInfo.processInfo.arguments.contains("-qaPresetHold"),
                   let url = URL(string: "http://127.0.0.1:8080/__test/hold-confirmed"),
                   let (_, response) = try? await URLSession.shared.data(from: url),
                   (response as? HTTPURLResponse)?.statusCode == 200 {
                    releasedHold = true
                }
                #endif
                let completion = presetPanel.completeActivation(
                    panelID, presented: showingPresets, confirmed: result == .confirmed,
                    connected: store.connected, firstID: store.presets.first?.id)
                if completion != .stale { pendingPresetID = nil }
                switch completion {
                case .stale: break
                case .dismiss: showingPresets = false
                case .failed(let focus): presetFocus = focus
                }
                #if DEBUG && targetEnvironment(simulator)
                if releasedHold, let acknowledgement = URL(string: "http://127.0.0.1:8080/__test/ack-confirmed?current=\(completion != .stale)") {
                    _ = try? await URLSession.shared.data(from: acknowledgement)
                }
                #endif
            }
        } label: {
            PresetTile(preset: preset, presets: store.presets, active: active,
                       pending: pendingPresetID == preset.id)
        }
        .buttonStyle(.card)
        .focused($presetFocus, equals: .preset(preset.id))
        .prefersDefaultFocus(active, in: presetFocusScope)
        .disabled(!store.connected || store.sending || store.loadingPresets)
        .opacity(store.connected && (!store.sending || pendingPresetID == preset.id) && !store.loadingPresets ? 1 : 0.45)
        .accessibilityLabel("\(preset.id) • \(preset.title)")
        .accessibilityValue(pendingPresetID == preset.id ? L10n.text("Switching preset") :
            (active ? L10n.text("Playing source") : ""))
    }
}

@main
struct LyngViewApp: App {
    @StateObject private var localization = LocalizationSettings()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            NowPlayingView()
                .environmentObject(localization)
                .environment(\.locale, localization.context.interfaceLocale)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { localization.refresh() }
        }
    }
}

struct NowPlayingView: View {
    @EnvironmentObject private var localization: LocalizationSettings
    @StateObject private var store = PlaybackStore()
    @AppStorage("amplifierHost") private var savedHost = "tdai2210.local"
    private var host: String {
        get { NetworkMetrics.measurementHost ?? savedHost }
        nonmutating set { if NetworkMetrics.measurementHost == nil { savedHost = newValue } }
    }
    @AppStorage("playbackLayout") private var storedLayout = PlaybackLayout.artwork.rawValue
    @AppStorage("listeningDetails") private var listeningDetails: ListeningDetails = .hifi
    @AppStorage("eveningMode") private var eveningMode = false
    @Environment(\.colorSchemeContrast) private var contrast
    private var softenText: Bool { eveningMode && contrast != .increased }
    @AppStorage("oledProtection") private var oledProtection = true
    @State private var lastInteraction = ContinuousClock.now
    @State private var dimLevel = 0.0
    @State private var drift = CGSize.zero
    @State private var volumeChange: ContinuousClock.Instant?
    @State private var connectionRevision = 0
    @State private var showingConnection = false
    @State private var showingPresets = false
    @State private var presetPanel = PresetPanelOpening()
    private var showingMore: Bool { !morePath.isEmpty }
    private enum MorePage: Hashable { case information, settings, modes, appearance, diagnostics, connection, address }
    private enum ConnectionAction: Hashable { case diagnostics, address, reconnect }
    @FocusState private var connectionFocus: ConnectionAction?
    @State private var returningFromAddress = false
    private enum InformationFocus: Hashable { case reading, settings, close }
    private enum InformationScrollTarget: Hashable { case page(Int), restoredPosition }
    @State private var morePath: [MorePage] = []
    @State private var informationReturnFocus: InformationFocus = .reading
    @State private var informationOffset: CGFloat = 0
    @State private var informationMaximumOffset: CGFloat = 0
    @State private var savedInformationOffset: CGFloat = 0
    @State private var informationAppearance = 0
    @State private var requiredInformationAppearance = 0
    @State private var informationScrollMetrics: InformationScrollMetrics?
    @State private var restoringInformationScroll = false
    @FocusState private var informationFocus: InformationFocus?
    @Namespace private var informationFocusScope
    @State private var lastSettingsPage: MorePage = .appearance
    @FocusState private var settingsFocus: MorePage?
    @Namespace private var settingsFocusScope
    @FocusState private var diagnosticFocus: DiagnosticFocus?
    @FocusState private var layoutFocus: PlaybackLayout?
    @FocusState private var detailsFocus: ListeningDetails?
    private typealias MainFocus = ListeningRemote.Focus
    @State private var activity = ListeningRemote()
    @State private var pendingMainFocus: MainFocus?
    /// How focus last entered progress; `native` carries the uptime of the focus-engine move.
    private enum SeekEntry: Equatable { case none, requested, native(at: TimeInterval) }
    @State private var seekEntry = SeekEntry.none
    private var seekDraft: SeekTarget? { activity.draft?.target }
    @Namespace private var listeningFocusScope
    @Environment(\.resetFocus) private var resetFocus
    @FocusState private var mainFocus: MainFocus?
    @State private var appliedConnectedFocus = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var listeningSurface: some View {
        let _ = localization.context
        return NavigationStack(path: $morePath) {
            CachedArtwork(url: store.artworkURL(host: host),
                          transaction: Transaction(animation: reduceMotion ? nil : .easeInOut(duration: 0.6))) { image, brightness in
                let presentation = listening
                let hasArtwork = image != nil && !externalInput && !emptyStop
                GeometryReader { _ in
                    ZStack {
                        ListeningBackground(layout: layout, image: hasArtwork ? image : nil, evening: eveningMode, brightness: brightness)
                            .overlay(Color.black.opacity(presentation.isHistorical ? 0.3 : 0).ignoresSafeArea())
                        ListeningLayout(layout: layout, dense: presentation.hasLongIdentity, hasImage: hasArtwork,
                                        header: playbackHeader(presentation),
                                        artwork: artwork(image: image, brightness: brightness, historical: presentation.isHistorical),
                                        metadata: { metadata(presentation, hasArtwork: hasArtwork, width: $0) },
                                        progress: playbackProgress,
                                        transport: playbackTransport, feedback: feedback)
                            .coordinateSpace(name: "listeningContent")
                            .padding(.horizontal, 36)
                            .padding(.vertical, 24)
                            .offset(drift)
                            .overlay(alignment: .bottomTrailing) {
                                if !hasPresentedPanel && !volumeInHeader {
                                    volumeHUD.padding(.trailing, 36).padding(.bottom, activity.isQuiet ? 76 : 24)
                                }
                            }
                        // The native sheet already dims the player. Keep its header and timeline subdued.
                        Color.black.opacity(showingPresets ? 0.55 : (contrast == .increased ? 0 : dimLevel))
                            .ignoresSafeArea().allowsHitTesting(false)
                        if activity.isQuiet {
                            Button { _ = receiveRemote(.select) } label: {
                                Color.clear.contentShape(Rectangle())
                            }
                            .buttonStyle(PlaybackProgressButtonStyle())
                            .focusEffectDisabled()
                            .focused($mainFocus, equals: .quietReceiver)
                            .accessibilityLabel(L10n.text("Show controls"))
                            .onMoveCommand { _ in _ = receiveRemote(.reveal) }
                            .onAppear { mainFocus = .quietReceiver }
                            .transition(.identity)
                        }
                    }
                }
                .navigationDestination(for: MorePage.self) { page in
                    moreDetails(page: page, image: image)
                        .onExitCommand { closeMorePage() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: activity.isQuiet)
        .overlay(alignment: .bottomTrailing) {
            if showingMore && !showingPresets && !showingConnection {
                volumeHUD.padding(.trailing, 36).padding(.bottom, 24)
            }
        }
        .onChange(of: volumeReading) { old, new in
            guard let old, let new else { volumeChange = nil; return }
            if (old.decibels != nil && new.decibels != nil && old.decibels != new.decibels)
                || (old.muted != nil && new.muted != nil && old.muted != new.muted) {
                volumeChange = .now
            }
        }
        .task(id: volumeChange) {
            guard let change = volumeChange else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if volumeChange == change { volumeChange = nil }
        }
        .task(id: oledProtection && !hasPresentedPanel && scenePhase == .active ? lastInteraction : nil) {
            dimLevel = 0
            drift = .zero
            guard oledProtection, !hasPresentedPanel, scenePhase == .active else { return }
            let start = ContinuousClock.now
            do {
                try await Task.sleep(until: start.advanced(by: .seconds(180)), clock: .continuous)
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 2)) { dimLevel = 0.2 }
                try await Task.sleep(until: start.advanced(by: .seconds(600)), clock: .continuous)
                while !Task.isCancelled {
                    for x: CGFloat in [8, -8] {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 2)) {
                            dimLevel = 0.4
                            drift = reduceMotion ? .zero : CGSize(width: x, height: -x)
                        }
                        try await Task.sleep(for: .seconds(180))
                    }
                }
            } catch { return }
        }
    }

    private var focusedSurface: some View {
        listeningSurface
        .focusScope(listeningFocusScope)
        .defaultFocus($mainFocus, activity.isQuiet ? .quietReceiver : resolvedMainFocus)
        .onChange(of: unavailableMainFocus) { _, unavailable in
            if unavailable { requestMainFocus(resolvedMainFocus) }
        }
        .onChange(of: store.connected) { _, connected in
            pendingMainFocus = nil
            if !connected {
                appliedConnectedFocus = false
                if !hasPresentedPanel { mainFocus = .connection }
            }
            applyInitialFocusIfNeeded()
        }
        .onChange(of: preferredMainFocus) { _, _ in applyInitialFocusIfNeeded() }
        .task(id: "\(host)|\(scenePhase == .active)|\(connectionRevision)") {
            if scenePhase == .active { await store.observe(host: host) }
        }
        .onChange(of: showingPresets, initial: true) { _, visible in
            store.setPresetPanelVisible(visible)
        }
        .onChange(of: scenePhase == .active && !hasPresentedPanel && store.isPlaying, initial: true) { _, keepAwake in
            UIApplication.shared.isIdleTimerDisabled = keepAwake
        }
        .onChange(of: scenePhase) { _, phase in
            pendingMainFocus = nil
            updateActivity()
            if phase != .active { store.stopObserving() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            store.stopObserving()
        }
        .onAppear { updateActivity() }
        .task(id: activity.inactivityDeadline) {
            guard let deadline = activity.inactivityDeadline else { return }
            while true {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 { break }
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            updateActivity()
        }
        .onChange(of: quietEligible) { _, _ in updateActivity() }
        .onChange(of: activity.isQuiet) { _, quiet in
            if quiet { pendingMainFocus = nil; mainFocus = .quietReceiver }
        }
    }

    var body: some View {
        focusedSurface
        .onMoveCommand { direction in
            guard !hasPresentedPanel else { return }
            // The engine may enter progress ~10 ms before this handler sees the same press; a mark older than 100 ms belongs to no press.
            var enteredNatively = false
            if case .native(let at) = seekEntry { enteredNatively = ProcessInfo.processInfo.systemUptime - at < 0.1 }
            if enteredNatively { seekEntry = .none }
            let move: ListeningRemote.Direction
            switch direction {
            case .left: move = .left
            case .right: move = .right
            case .up: move = .up
            case .down: move = .down
            @unknown default: return
            }
            _ = receiveRemote(.move(move, enteredProgress: enteredNatively))
        }
        .onPlayPauseCommand {
            if scenePhase == .active && !hasPresentedPanel {
                _ = receiveRemote(.playPause)
            }
        }
        .onChange(of: store.playback?.playId) { _, _ in activity.cancelSeek() }
        .onChange(of: store.isPlaying) { _, _ in activity.cancelSeek() }
        .onChange(of: storedLayout) { _, _ in
            pendingMainFocus = nil
            activity.cancelSeek()
            if !hasPresentedPanel { mainFocus = preferredMainFocus }
        }
        .onChange(of: mainFocus) { old, focused in
            activity.focusChanged(to: focused, remember: pendingMainFocus == nil)
            if focused == .seek, seekEntry != .requested, old?.canEnterProgress == true {
                seekEntry = .native(at: ProcessInfo.processInfo.systemUptime)
            } else {
                seekEntry = .none
            }
        }
        .onChange(of: store.playback?.canSeek) { _, available in
            if available != true { activity.cancelSeek() }
        }
        .sheet(isPresented: $showingConnection, onDismiss: { mainFocus = store.connected ? preferredMainFocus : .configureConnection }) {
            ConnectionView(host: host, close: { showingConnection = false }) { value in
                store.stopObserving(nextHost: value)
                host = value
                connectionRevision += 1
            }
            .overlay(alignment: .bottomTrailing) { volumeHUD.padding(32) }
        }
        .sheet(isPresented: $showingPresets, onDismiss: { mainFocus = store.connected ? .presets : .connection }) {
            PresetSheet(store: store, showingPresets: $showingPresets, presetPanel: $presetPanel, host: host)
                .overlay(alignment: .topTrailing) { volumeHUD.padding(32) }
        }
        .onChange(of: morePath) { oldPath, path in
            store.dismissSuccessfulCommandFeedback()
            if path.isEmpty && !oldPath.isEmpty {
                appliedConnectedFocus = store.connected
                mainFocus = oldPath.first == .settings ? .settings : .more
            }
        }
        .onChange(of: hasPresentedPanel) { _, presented in
            pendingMainFocus = nil
            if presented { store.dismissSuccessfulCommandFeedback() }
            if !presented && store.connected && mainFocus != .more && mainFocus != .settings {
                applyInitialFocusIfNeeded()
            }
        }
    }

    private var hasPresentedPanel: Bool {
        showingConnection || showingPresets || showingMore
    }

    private var layout: PlaybackLayout {
        PlaybackLayout(rawValue: storedLayout) ?? .artwork
    }

    private var externalInput: Bool { store.connected && store.controlStreaming == false }
    private var emptyStop: Bool {
        store.connected && !externalInput && store.playback?.state == "stopped"
            && store.playback?.title == nil && store.radioPreset == nil
    }

    private struct VolumeReading: Equatable {
        let decibels: Double?
        let muted: Bool?
    }

    private var volumeReading: VolumeReading? {
        guard store.connected, let status = store.amplifierStatus else { return nil }
        return VolumeReading(decibels: status.volumeDB, muted: status.muted)
    }

    private var volumeInHeader: Bool {
        guard volumeChange != nil else { return false }
        if feedbackVisible || mainFocus == .seek || seekDraft != nil { return true }
        return !activity.isQuiet && store.playback?.duration != nil && store.timing.position != nil && transportControls == nil
    }

    private func volumeLabel(muted: Bool?, level: String?) -> String {
        guard let muted else { return level ?? "" }
        let state = L10n.text(muted ? "Muted" : "Unmuted")
        return level.map { state + ", " + $0 } ?? state
    }

    @ViewBuilder private var volumeHUD: some View {
        if volumeChange != nil, let reading = volumeReading, reading.decibels != nil || reading.muted != nil {
            let level = volumeText
            HStack(spacing: 18) {
                if let muted = reading.muted {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(muted ? Color.orange : .white)
                }
                if let level {
                    Text(level).font(.system(size: 52, weight: .semibold).monospacedDigit())
                }
            }
            .foregroundStyle(.white)
            .opacity(softenText ? 0.88 : 1)
            .padding(.horizontal, 28).frame(height: 84)
            .background(.black.opacity(0.92), in: Capsule())
            .fixedSize()
            .accessibilityRepresentation {
                Text(verbatim: volumeLabel(muted: reading.muted, level: level))
            }
            .allowsHitTesting(false)
        }
    }

    private var volumeText: String? {
        guard store.connected, let volume = store.amplifierStatus?.volumeDB else { return nil }
        return localization.context.number(volume, fractionDigits: 1) + " dB"
    }

    private var profile: String {
        guard let status = store.amplifierStatus else { return "" }
        return [status.roomPerfect.map { "RoomPerfect " + $0 }, status.voicing]
            .compactMap { $0 }.joined(separator: "  ·  ")
    }

    private var statusNotice: String? {
        guard store.connected else { return nil }
        guard let status = store.amplifierStatus else {
            return store.amplifierError == nil ? nil : L10n.text("Amplifier status unavailable")
        }
        return status.hasListeningStatus ? nil : L10n.text("Partial amplifier status")
    }

    private var showsFormat: Bool { !activity.isQuiet || listeningDetails == .hifi }

    private func amplifierNotice(_ message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange.opacity(softenText ? 0.78 : 0.9))
                .opacity(activity.isQuiet && contrast != .increased ? 0.78 : 1)
            Text(message).lineLimit(1).minimumScaleFactor(0.93)
                .foregroundStyle(.white.opacity(softenText ? 0.76 : 0.82))
        }
        .font(.system(size: 28))
        .accessibilityRepresentation { Text(verbatim: message) }
    }

    private func playbackHeader(_ presentation: ListeningPresentation) -> some View {
        HStack(spacing: 32) {
            if store.connected, !externalInput,
               let source = store.amplifierStatus?.inputName ?? presentation.stationName ?? presentation.serviceName {
                let name = Text(source)
                    .font(.system(size: 32, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.white.opacity(softenText ? 0.78 : 1))
                if !profile.isEmpty {
                    let sound = Text(profile).font(.system(size: 26))
                        .foregroundStyle(.white.opacity(0.72)).lineLimit(1).truncationMode(.middle)
                        .hiddenDuringListening(!showsFormat)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 32) { name; sound }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 6) { name; sound }
                    }
                } else {
                    name
                }
            }
            if let statusNotice {
                amplifierNotice(statusNotice)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) { headerActions }.fixedSize()
                .hiddenDuringListening(activity.isQuiet)
            let headerHUD = volumeInHeader && !hasPresentedPanel
            let reading = volumeReading
            let level = volumeText
            HStack(spacing: 32) {
                if reading?.muted != nil || level != nil {
                    Label(L10n.text("Muted"), systemImage: "speaker.slash.fill")
                        .font(.system(size: 32, weight: .semibold)).foregroundStyle(.orange)
                        .fixedSize()
                        .hiddenDuringListening(reading?.muted != true)
                }
                if let level {
                    // Measure the full three-digit range with the same regional separator and font.
                    ZStack(alignment: .trailing) {
                        Text(localization.context.number(-102, fractionDigits: 1) + " dB").hidden()
                        Text(level)
                    }
                    .font(.system(size: 36, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(softenText ? 0.88 : 1))
                    .fixedSize()
                }
            }
            .accessibilityRepresentation {
                if volumeChange == nil, reading?.muted != nil || level != nil {
                    Text(verbatim: volumeLabel(muted: reading?.muted, level: level))
                }
            }
            .hiddenDuringListening(headerHUD)
            .overlay(alignment: .trailing) {
                if headerHUD { volumeHUD }
            }
        }
        .frame(height: 116)
    }

    @ViewBuilder private var headerActions: some View {
        headerAction(L10n.text("Presets"), symbol: "square.grid.2x2.fill", focus: .presets,
                     disabled: !store.connected || store.sending) {
            presetPanel.open()
            showingPresets = true
        }
        headerAction(L10n.text("Information"), symbol: "info.circle", focus: .more) {
            informationOffset = 0
            informationMaximumOffset = 0
            savedInformationOffset = 0
            informationReturnFocus = .reading
            requiredInformationAppearance = informationAppearance + 1
            restoringInformationScroll = true
            morePath = [.information]
        }
        headerAction(L10n.text("Settings"), symbol: "gearshape", focus: .settings) {
            morePath = [.settings]
        }
    }

    private func headerAction(_ title: String, symbol: String, focus: MainFocus,
                              disabled: Bool = false, action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Button { if receiveRemote(.select) { action() } } label: {
                Image(systemName: symbol).font(.system(size: 26, weight: .medium))
                    .opacity(softenText && mainFocus != focus ? 0.78 : 1)
                    .frame(width: 48, height: 40)
            }
            .modifier(ListeningControlStyle())
            .accessibilityLabel(title)
            .focused($mainFocus, equals: focus)
            .disabled(disabled)
            Text(title).font(.system(size: 24)).lineLimit(1).foregroundStyle(.white)
                .opacity(mainFocus == focus ? 1 : 0)
                .accessibilityHidden(true)
        }
        .frame(width: 148)
    }

    private var transportControls: ListeningRemote.Controls? {
        guard !externalInput else { return nil }
        let controls = remoteControls
        return controls.primary || controls.previous || controls.next ? controls : nil
    }

    @ViewBuilder
    private var playbackTransport: some View {
        if let transportControls {
            transportButtons(transportControls).hiddenDuringListening(activity.isQuiet)
        }
    }

    private func transportButtons(_ controls: ListeningRemote.Controls) -> some View {
        HStack(spacing: layout == .typography ? 28 : 40) {
            if controls.previous {
                control(store.radioPreset == nil ? L10n.text("Previous") : L10n.text("Previous station"), symbol: "backward.end.fill", action: .previous)
            }
            if controls.primary {
                control(store.primaryAction == .stop ? L10n.text("Stop") : (store.primaryAction == .resume ? L10n.text("Resume") : L10n.text("Pause")),
                        symbol: store.primaryAction == .stop ? "stop.fill" : (store.primaryAction == .resume ? "play.fill" : "pause.fill"),
                        action: store.primaryAction)
            }
            if controls.next {
                control(store.radioPreset == nil ? L10n.text("Next") : L10n.text("Next station"), symbol: "forward.end.fill", action: .next)
            }
        }
    }

    private var quietEligible: Bool {
        ListeningRemote.canQuiet(active: scenePhase == .active, connected: store.connected,
                                 playing: store.isPlaying, externalInput: externalInput && statusNotice == nil,
                                 blocked: store.error != nil || store.commandNeedsAttention || hasPresentedPanel || store.sending || seekDraft != nil)
    }

    private func updateActivity() {
        let eligible = quietEligible
        if activity.isQuiet && !eligible { receiveRemote(.reveal) }
        activity.update(eligible: eligible, now: ProcessInfo.processInfo.systemUptime)
    }

    private var remoteControls: ListeningRemote.Controls {
        guard store.connected else { return .init(connected: false) }
        var controls = ListeningRemote.Controls(connected: true, sending: store.sending,
                                                primary: store.isAvailable(store.primaryAction),
                                                previous: store.isAvailable(.previous), next: store.isAvailable(.next))
        let now = ContinuousClock.now
        if !store.sending, let playback = store.playback, playback.canSeek,
           let id = playback.playId, let duration = playback.duration,
           let position = store.timing.displayedPosition(at: now) {
            controls.progress = .init(playID: id, position: position, duration: duration,
                                      playing: store.isPlaying, stale: store.positionIsStale(at: now))
        }
        return controls
    }

    /// Gate every actionable entry point as well as the quiet-state receiver.
    /// Invisible native buttons must never turn the revealing Select into a write.
    @discardableResult
    private func receiveRemote(_ input: ListeningRemote.Input) -> Bool {
        lastInteraction = .now
        pendingMainFocus = nil
        let decision = activity.receive(input, from: mainFocus, controls: remoteControls,
                                        now: ProcessInfo.processInfo.systemUptime)
        switch decision {
        case .activate: return true
        case .focus(let target): requestMainFocus(target)
        case .seek(let draft):
            Task { await store.seek(to: draft.target, playID: draft.playID) }
        case .playPause(let target):
            if let target { requestMainFocus(target) }
            Task { await store.playPause() }
        case .none, .navigateBack: break
        }
        return false
    }

    private func requestMainFocus(_ target: MainFocus) {
        pendingMainFocus = target
        seekEntry = target == .seek ? .requested : .none
        activity.focusChanged(to: target)
        mainFocus = target
        Task { @MainActor in
            await Task.yield()
            guard pendingMainFocus == target, scenePhase == .active,
                  !hasPresentedPanel, !activity.isQuiet else { return }
            guard remoteControls.contains(target) else {
                pendingMainFocus = nil
                mainFocus = preferredMainFocus
                return
            }
            mainFocus = target
            resetFocus(in: listeningFocusScope)
        }
    }

    // A reveal pins its target until the next interaction. Never pin a removed button.
    private var resolvedMainFocus: MainFocus {
        let controls = remoteControls
        if let pendingMainFocus, controls.contains(pendingMainFocus) { return pendingMainFocus }
        if let mainFocus, controls.contains(mainFocus) { return mainFocus }
        return controls.preferred
    }

    private var unavailableMainFocus: Bool {
        guard scenePhase == .active, !hasPresentedPanel, !activity.isQuiet, !store.sending else { return false }
        let controls = remoteControls
        if let pendingMainFocus, !controls.contains(pendingMainFocus) { return true }
        return mainFocus.map { !controls.contains($0) } ?? (pendingMainFocus == nil)
    }

    private var preferredMainFocus: MainFocus {
        ListeningRemote.Controls(connected: store.connected, sending: store.sending,
                                 primary: store.isAvailable(store.primaryAction)).preferred
    }

    private func applyInitialFocusIfNeeded() {
        guard store.connected, !appliedConnectedFocus,
              !hasPresentedPanel else { return }
        appliedConnectedFocus = true
        mainFocus = preferredMainFocus
    }

    private var listening: ListeningPresentation {
        ListeningPresentation(playback: store.playback, connected: store.connected,
                              stationTitle: store.connected ? store.radioPreset?.title : store.lastKnownStationTitle,
                              inputName: store.connected ? store.amplifierStatus?.inputName : store.lastKnownInputName,
                              lastKnownPlayback: store.lastKnownPlayback, localization: localization.context)
    }

    private var stoppedHint: String {
        switch store.hasSavedPresets {
        case .some(true): return L10n.text("Choose a preset or start playback at the source.")
        case .some(false): return L10n.text("Start playback in the source app.")
        case nil: return L10n.text("Start playback in the source app or check Presets.")
        }
    }

    @ViewBuilder private func metadata(_ listening: ListeningPresentation, hasArtwork: Bool, width: CGFloat) -> some View {
        if emptyStop {
            VStack(spacing: 20) {
                Text(L10n.text("Playback stopped"))
                    .font(.system(size: 56, weight: .semibold))
                    .foregroundStyle(.white.opacity(softenText ? 0.90 : 1))
                Text(stoppedHint)
                    .font(.system(size: 32)).foregroundStyle(.secondary).lineLimit(2)
            }
            .multilineTextAlignment(.center)
        } else if layout == .cinematic, store.connected, !externalInput {
            let title = CinematicTitle(listening, width: width, centered: !hasArtwork)
            let remaining = 6 - title.lines - (listening.sourceFormatItems.isEmpty ? 0 : 1)
            let hasArtist = listening.secondaryArtist != nil
            let album = listening.albumIsOnlyIdentity || (hasArtist && title.lines == 4)
                ? nil : listening.displayAlbum
            ViewThatFits(in: .vertical) {
                if hasArtist, title.lines == 4 || remaining >= (album == nil ? 2 : 3) {
                    recordingMetadata(listening, hasArtwork: hasArtwork, width: width, artistLines: 2, album: album, title: title)
                }
                if let album {
                    recordingMetadata(listening, hasArtwork: hasArtwork, width: width, artistLines: 1, album: album, title: title)
                }
                recordingMetadata(listening, hasArtwork: hasArtwork, width: width, artistLines: 1, album: nil, title: title)
            }
        } else {
            recordingMetadata(listening, hasArtwork: hasArtwork, width: width, artistLines: listening.artistLines,
                              album: listening.listeningAlbum)
        }
    }

    private struct CinematicTitle {
        let text: String
        let lines: Int
        let size: CGFloat

        init(_ listening: ListeningPresentation, width: CGFloat, centered: Bool) {
            let original = listening.title
            let preferred = NowPlayingView.titleSize(listening, layout: .cinematic, centered: centered)
            let minimum: CGFloat = listening.hasLongIdentity ? 44 : 48
            let bounds = CGSize(width: max(width, 1), height: .greatestFiniteMagnitude)
            func rows(_ candidate: String, at size: CGFloat) -> Int {
                let font = UIFont.systemFont(ofSize: size, weight: .semibold)
                let rect = (candidate as NSString).boundingRect(
                    with: bounds, options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil)
                return max(1, Int((rect.height / font.lineHeight).rounded()))
            }
            let count = rows(original, at: preferred)
            if count <= 4 {
                text = original
                size = preferred
                lines = count
            } else {
                size = minimum
                text = fittedTitle(original, keepEnding: true) { rows($0, at: minimum) <= 4 }
                lines = min(4, rows(text, at: minimum))
            }
        }
    }

    nonisolated private static func titleSize(_ listening: ListeningPresentation, layout: PlaybackLayout, centered: Bool) -> CGFloat {
        if listening.hasLongIdentity { return layout == .typography ? 56 : 52 }
        if listening.albumIsOnlyIdentity { return 52 }
        if listening.missingTrackTitle && listening.artist != nil { return 60 }
        if centered { return listening.isLive ? 84 : 76 }
        if layout == .typography { return 80 }
        return layout == .cinematic ? 72 : 64
    }

    private func recordingMetadata(_ listening: ListeningPresentation, hasArtwork: Bool, width: CGFloat,
                                   artistLines: Int, album: String?, title: CinematicTitle? = nil) -> some View {
        let dense = listening.hasLongIdentity
        let centered = !hasArtwork
        let denseTypography = dense && layout == .typography
        let cinematic = layout == .cinematic
        let extendedTitle = !listening.isHistorical && denseTypography && listening.title.count > 100
        let minimumTitleSize: CGFloat
        if !dense { minimumTitleSize = 48 }
        else if denseTypography { minimumTitleSize = 46 }
        else { minimumTitleSize = cinematic ? 44 : 38 }
        let titleSize = title?.size ?? Self.titleSize(listening, layout: layout, centered: centered)
        let fullTitle = externalInput ? (store.amplifierStatus?.inputName ?? L10n.text("External input")) : listening.title
        let historical = listening.isHistorical && contrast != .increased
        let hideAlbum = activity.isQuiet && listeningDetails == .minimal
        let liveLabel = liveStationLabel(listening)
        return VStack(alignment: centered ? .center : .leading, spacing: dense ? 10 : 16) {
            if listening.isHistorical {
                connectionLabel(L10n.text("Connection to the amplifier lost"))
                    .font(.system(size: 36, weight: .semibold)).foregroundStyle(.orange)
                Text(L10n.text("Showing last-known playback.")).font(.system(size: 28)).foregroundStyle(.secondary)
            } else if centered && listening.isLive {
                Image(systemName: listening.artworkSymbol)
                    .font(.system(size: 60)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(liveLabel).font(.system(size: 28, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1).truncationMode(.middle)
            } else if listening.isLive {
                Label(liveLabel, systemImage: "dot.radiowaves.left.and.right").lineLimit(1)
                    .truncationMode(.middle)
                    .font(.system(size: 28, weight: .medium)).foregroundStyle(.white.opacity(0.8))
            } else if externalInput {
                Image(systemName: "hifispeaker")
                    .font(.system(size: 44)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            if listening.isStopped {
                Label(L10n.text("Playback stopped"), systemImage: "stop.fill")
                    .font(.callout).foregroundStyle(.white.opacity(0.85))
            } else if !externalInput && (store.playback?.state == "paused" || store.canResume)
                        && (!listening.missingTrackTitle || listening.artist != nil || listening.album != nil) {
                Label(L10n.text("Paused"), systemImage: "pause.fill")
                    .font(.callout).foregroundStyle(.white.opacity(0.85))
            }
            Text(verbatim: title?.text ?? fullTitle)
                .accessibilityLabel(fullTitle)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(.white.opacity(historical ? 0.70 : (softenText ? 0.90 : 1)))
                .lineLimit(title?.lines ?? (extendedTitle ? 4 : listening.titleLines))
                .truncationMode(title == nil ? .middle : .tail)
                .minimumScaleFactor(minimumTitleSize / titleSize)
                .fixedSize(horizontal: false, vertical: true)
            if externalInput {
                let signal = store.amplifierStatus.flatMap { ListeningPresentation.inputFormat($0, localization: localization.context) }
                Text(signal ?? "").font(.system(size: 42)).lineLimit(1)
                    .frame(height: 52).accessibilityHidden(signal == nil)
                Text(profile).font(.system(size: 32)).foregroundStyle(.secondary)
            } else if store.connected || listening.isHistorical {
                if let artist = listening.secondaryArtist {
                    let size: CGFloat = denseTypography ? 32 : (dense ? 35 : 42)
                    let scale: CGFloat = denseTypography ? 0.94 : 0.82
                    let font = UIFont.systemFont(ofSize: size * scale)
                    let label = fittedArtist(artist) { candidate in
                        let bounds = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
                        return (candidate as NSString).boundingRect(
                            with: bounds, options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil
                        ).height <= ceil(font.lineHeight) * CGFloat(artistLines)
                    }
                    Text(verbatim: label).font(.system(size: size))
                        .accessibilityLabel(artist)
                        .lineLimit(artistLines)
                        .minimumScaleFactor(scale)
                        .layoutPriority(1)
                        .foregroundStyle(.white.opacity(historical ? 0.65 : (softenText ? 0.84 : 1)))
                        .padding(.top, dense ? 10 : 0)
                }
                if let album {
                    Text(listening.missingTrackTitle ? L10n.text("Album") + ": " + album : album)
                        .font(.system(size: dense ? 28 : 32))
                        .foregroundStyle(.white.opacity(historical ? 0.60 : (softenText ? 0.68 : 0.75)))
                        .lineLimit(1).minimumScaleFactor(0.86)
                        .hiddenDuringListening(hideAlbum)
                }
                if listening.missingTrackTitle && !listening.isHistorical && listening.artist == nil && listening.album == nil {
                    Text(L10n.text("The source did not provide a track title."))
                        .font(.system(size: 28)).foregroundStyle(.secondary)
                }
                if !listening.sourceFormatItems.isEmpty {
                    Text(listening.sourceFormatItems.joined(separator: "  ·  "))
                        .font(.system(size: 28)).lineLimit(1).foregroundStyle(.white.opacity(softenText ? 0.65 : 0.72))
                        .accessibilityLabel(L10n.text("Reported source format") + ": " + listening.sourceFormatItems.joined(separator: ", "))
                        .hiddenDuringListening(!showsFormat)
                }
            }
            if !store.connected {
                if !listening.isHistorical {
                    Text(L10n.text("Not connected to the amplifier.")).font(.callout).foregroundStyle(.orange)
                }
                HStack(spacing: 28) {
                    Button { store.retryConnection(); connectionRevision += 1 } label: {
                        Label(L10n.text("Reconnect"), systemImage: "arrow.clockwise")
                    }
                    .focused($mainFocus, equals: .connection)
                    Button { showingConnection = true } label: {
                        Label(L10n.text("Connection"), systemImage: "network")
                    }
                    .focused($mainFocus, equals: .configureConnection)
                }
                .modifier(ListeningControlStyle())
                .padding(.top, listening.isHistorical ? 32 - (dense ? 10 : 16) : 0)
            }
        }
        .multilineTextAlignment(centered ? .center : .leading)
        .frame(maxWidth: hasArtwork ? nil : .infinity, alignment: centered ? .center : .leading)
    }

    private func liveStationLabel(_ presentation: ListeningPresentation) -> String {
        let live = L10n.text("Live")
        guard let input = store.amplifierStatus?.inputName, let station = presentation.stationName,
              input.caseInsensitiveCompare(station) != .orderedSame else { return live }
        return station + " · " + live
    }

    private var feedbackVisible: Bool {
        store.sending || (store.connected && (store.error != nil || store.commandMessage != nil))
    }

    @ViewBuilder
    private var feedback: some View {
        if store.sending {
            ProgressView(L10n.text("Sending command…")).font(.caption)
        } else if store.connected, let error = store.error {
            let summary = error.count > 72 || error.contains(where: \.isNewline)
                ? L10n.text("Playback error. See Diagnostics for details.") : error
            Label(summary, systemImage: "exclamationmark.triangle")
                .font(.system(size: 28, weight: .medium)).foregroundStyle(.orange)
                .accessibilityHint(summary == error ? "" : error)
                .padding(.top, 12)
        } else if let message = store.commandMessage, store.connected {
            Text(message).font(.caption).foregroundStyle(.white.opacity(0.85))
        }
    }

    private func informationScreen(image: Image?) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            informationReadingArea(image: image)
                .frame(maxHeight: informationScrollMetrics?.contentHeight ?? .infinity)
            HStack(spacing: 32) {
                Button(L10n.text("Settings")) {
                    informationReturnFocus = .settings
                    savedInformationOffset = informationOffset
                    requiredInformationAppearance = informationAppearance + 1
                    restoringInformationScroll = true
                    lastSettingsPage = .appearance
                    morePath.append(.settings)
                }
                .focused($informationFocus, equals: .settings)
                Button(L10n.text("Close")) { closeMorePage() }
                    .focused($informationFocus, equals: .close)
            }
            .focusSection()
            .onMoveCommand { direction in
                restoringInformationScroll = false
                if direction == .up { informationFocus = .reading }
            }
        }
        .padding(64)
        .focusScope(informationFocusScope)
        .defaultFocus($informationFocus, informationReturnFocus)
        .task {
            await Task.yield()
            guard !Task.isCancelled, morePath.last == .information else { return }
            informationFocus = informationReturnFocus
            resetFocus(in: informationFocusScope)
        }
    }

    private func informationReadingArea(image: Image?) -> some View {
        GeometryReader { viewport in
            let lineHeight = ceil(UIFont.systemFont(ofSize: 44, weight: .semibold).lineHeight)
            let moreAbove = informationOffset > 1
            let moreBelow = informationOffset < informationMaximumOffset - 1
            let cueHeight: CGFloat = 56
            let fadeHeight: CGFloat = 48
            let readableHeight = viewport.size.height - cueHeight - fadeHeight
            // A signal section hidden below the fade must start below the top fade on the next page.
            let firstSignalRow: CGFloat = 154
            let step = max(1, floor((readableHeight - firstSignalRow - lineHeight) / lineHeight)) * lineHeight
            let visibleBottom = moreBelow ? viewport.size.height - cueHeight : viewport.size.height
            ScrollViewReader { proxy in
                ScrollView {
                    let listening = self.listening
                    let sections = listening.informationSections
                    let status = store.connected ? store.amplifierStatus : nil
                    let service = informationValue(listening.serviceName ?? status?.inputName)
                    let source = sourceDescription(in: listening, service: service)
                    let sourceItems = externalInput ? [] : listening.signalSummary.compactMap(informationValue)
                    let inputFormat = informationValue(status.flatMap { ListeningPresentation.inputFormat($0, localization: localization.context) })
                    let inputItems = [inputFormat, informationValue(status?.inputName)].compactMap { $0 }
                    let amplifierItems = [
                        informationValue(status?.model),
                        informationValue(status?.roomPerfect).map { "RoomPerfect " + $0 },
                        informationValue(status?.voicing).map { L10n.text("Voicing") + ": " + $0 },
                        volumeText.map { $0 + (status?.muted == true ? " · " + L10n.text("Muted") : "") }
                    ].compactMap { $0 }
                    let singleCard = [sourceItems, inputItems, amplifierItems].filter { !$0.isEmpty }.count == 1
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(spacing: 32) {
                            Text(L10n.text("Information"))
                                .font(.title)
                                .accessibilityAddTraits(.isHeader)
                            if let statusNotice {
                                Spacer()
                                amplifierNotice(statusNotice)
                            }
                        }
                        .visualEffect { content, geometry in
                            // A short final scroll can leave half the heading under the upper cue.
                            let top = geometry.frame(in: .scrollView).minY
                            return content.opacity(moreAbove && top < 24 ? 0 : 1)
                        }
                        if !store.connected {
                            connectionLabel(L10n.text(listening.isHistorical ? "Connection lost — last-known playback" : "Not connected to the amplifier."))
                                .font(.callout).foregroundStyle(.orange)
                        }
                        HStack(alignment: .center, spacing: 32) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.08))
                                if let image, !externalInput {
                                    image.resizable().scaledToFit().opacity(listening.isHistorical ? 0.7 : 1)
                                } else {
                                    Image(systemName: externalInput ? "hifispeaker" : listening.artworkSymbol)
                                        .font(.system(size: 54)).foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 180, height: 180)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .visualEffect { content, geometry in
                                let frame = geometry.frame(in: .scrollView)
                                let visible = min(frame.maxY, visibleBottom) - max(frame.minY, 0)
                                let fraction = visible / frame.height
                                return content.opacity(min(1, max(0, (fraction - 0.5) * 4)))
                            }
                            .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(externalInput ? (informationValue(status?.inputName) ?? L10n.text("External input")) : listening.title)
                                    .informationLines(size: 44, weight: .semibold)
                                if !externalInput, let artist = informationValue(listening.secondaryArtist) {
                                    Text(artist).informationLines(size: 32)
                                }
                                if !externalInput, let album = informationValue(listening.secondaryAlbum) {
                                    Text(listening.missingTrackTitle ? L10n.text("Album") + ": " + album : album)
                                        .informationLines(size: 30).foregroundStyle(.white.opacity(0.82))
                                }
                                if !externalInput && listening.missingTrackTitle && !listening.isHistorical {
                                    Text(L10n.text("The source did not provide a track title."))
                                        .font(.system(size: 28)).foregroundStyle(.white.opacity(0.8))
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if !externalInput {
                                VStack(alignment: .trailing, spacing: 8) {
                                    if let service { Text(service).font(.system(size: 30, weight: .medium)) }
                                    if let source {
                                        Text(verbatim: source.text).font(.system(size: 28))
                                            .lineLimit(3).foregroundStyle(.white.opacity(0.80))
                                            .accessibilityHidden(source.needsDetail)
                                    }
                                }
                                .frame(maxWidth: Self.sourceColumnWidth, alignment: .trailing)
                            }
                        }
                        if !sourceItems.isEmpty || !inputItems.isEmpty || !amplifierItems.isEmpty {
                            VStack(alignment: .leading, spacing: 18) {
                                Text(L10n.text("Signal path")).font(.title3.weight(.semibold))
                                    .accessibilityAddTraits(.isHeader)
                                HStack(alignment: .top, spacing: 24) {
                                    if !sourceItems.isEmpty {
                                        informationSignalCard("Source format", items: sourceItems, horizontal: singleCard)
                                    }
                                    if !inputItems.isEmpty {
                                        informationSignalCard("Amplifier input", items: inputItems, horizontal: singleCard)
                                    }
                                    if !amplifierItems.isEmpty {
                                        informationSignalCard("Amplifier", items: amplifierItems, horizontal: singleCard)
                                    }
                                }
                            }
                            .visualEffect { content, geometry in
                                let top = geometry.frame(in: .scrollView).minY
                                // Keep the heading with the first line of signal data above the fade.
                                let firstRow = min(geometry.size.height, firstSignalRow)
                                return content.opacity(moreBelow && top + firstRow > readableHeight ? 0 : 1)
                            }
                        }
                        if !sourceItems.isEmpty {
                            Text(L10n.text("Player-reported parameters, not the amplifier output format."))
                                .font(.system(size: 27)).foregroundStyle(.white.opacity(0.80))
                        }
                        if !externalInput, let format = sections.first(where: { $0.id == .sourceFormat }) {
                            let extra = format.rows.filter { row in
                                switch row.key {
                                case "Codec":
                                    guard let codec = informationValue(row.value) else { return false }
                                    return !sourceItems.contains { $0.caseInsensitiveCompare(codec) == .orderedSame }
                                case "MIME type": return true
                                case "Reported bit depth": return !listening.sourceFormatItems.contains(row.value)
                                default: return false
                                }
                            }
                            if extra.count == 1, let row = extra.first {
                                informationSignalCard(row.key, items: [row.value], horizontal: true)
                            } else if !extra.isEmpty {
                                Text(L10n.text("Technical details")).font(.title3.weight(.semibold))
                                    .accessibilityAddTraits(.isHeader)
                                HStack(alignment: .top, spacing: 24) {
                                    ForEach(extra) { row in
                                        informationSignalCard(row.key, items: [row.value], horizontal: false)
                                    }
                                }
                            }
                        }
                        if let source, source.needsDetail {
                            informationSignalCard("Source", items: [source.text], horizontal: false)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
                    .background(alignment: .topLeading) {
                        GeometryReader { content in
                            let overflow = max(0, content.size.height - viewport.size.height)
                            let lastPage = Int(ceil(overflow / step))
                            // Non-focusable anchors let a single reading focus scroll through
                            // even a value that is taller than the viewport.
                            ZStack(alignment: .topLeading) {
                                VStack(spacing: 0) {
                                    ForEach(0...lastPage, id: \.self) { page in
                                        Color.clear.frame(width: 1, height: step)
                                            .id(InformationScrollTarget.page(page))
                                    }
                                }
                                VStack(spacing: 0) {
                                    Color.clear.frame(width: 1, height: savedInformationOffset)
                                    Color.clear.frame(width: 1, height: 1)
                                        .background {
                                            GeometryReader { anchor in
                                                let contentTop = content.frame(in: .named("informationReading")).minY
                                                let anchorTop = anchor.frame(in: .named("informationReading")).minY
                                                Color.clear.preference(
                                                    key: InformationScrollMetricsKey.self,
                                                    value: content.size.height > 0 && viewport.size.height > 0
                                                        ? InformationScrollMetrics(
                                                            contentHeight: content.size.height,
                                                            offset: max(0, -contentTop),
                                                            maximumOffset: overflow,
                                                            restorationAnchorOffset: anchorTop - contentTop,
                                                            appearance: informationAppearance)
                                                        : nil
                                                )
                                            }
                                        }
                                        .id(InformationScrollTarget.restoredPosition)
                                }
                            }
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                        }
                    }
                }
                .coordinateSpace(.named("informationReading"))
                .mask {
                    VStack(spacing: 0) {
                        if moreAbove {
                            Color.clear.frame(height: 24)
                            LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                                .frame(height: lineHeight - 24)
                        }
                        Color.white
                        if moreBelow {
                            LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: fadeHeight)
                            Color.clear.frame(height: cueHeight)
                        }
                    }
                }
                .focusable()
                .focusEffectDisabled()
                .focused($informationFocus, equals: .reading)
                .background(.white.opacity(informationFocus == .reading ? 0.07 : 0.03),
                            in: RoundedRectangle(cornerRadius: 18))
                .overlay {
                    ScrollCues(above: moreAbove, below: moreBelow)
                        .padding(.bottom, (cueHeight - 24) / 2)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(informationFocus == .reading ? .white.opacity(0.68) : .clear,
                                      lineWidth: 2)
                }
                .accessibilityElement(children: .contain)
                .onMoveCommand { direction in
                    restoringInformationScroll = false
                    switch direction {
                    case .down:
                        if moreBelow {
                            informationFocus = .reading
                            let lastPage = Int(ceil(informationMaximumOffset / step))
                            let nextPage = min(lastPage, Int(floor((informationOffset + 0.5) / step)) + 1)
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                proxy.scrollTo(InformationScrollTarget.page(nextPage), anchor: .top)
                            }
                        } else {
                            informationFocus = .settings
                        }
                    case .up where informationOffset > 1:
                        informationFocus = .reading
                        let previousPage = max(0, Int(ceil((informationOffset - 0.5) / step)) - 1)
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            proxy.scrollTo(InformationScrollTarget.page(previousPage), anchor: .top)
                        }
                    default: break
                    }
                }
                .onAppear { informationAppearance += 1 }
                .onPreferenceChange(InformationScrollMetricsKey.self) { metrics in
                    guard let metrics else { return }
                    informationScrollMetrics = metrics
                    informationMaximumOffset = metrics.maximumOffset
                    if restoringInformationScroll {
                        restoreInformationScroll(using: proxy, metrics: metrics)
                    } else {
                        informationOffset = min(metrics.offset, metrics.maximumOffset)
                    }
                }
                .onChange(of: informationFocus) { _, _ in
                    if let metrics = informationScrollMetrics {
                        restoreInformationScroll(using: proxy, metrics: metrics)
                    }
                }
            }
        }
    }

    private func restoreInformationScroll(using proxy: ScrollViewProxy, metrics: InformationScrollMetrics) {
        guard restoringInformationScroll, morePath.last == .information,
              informationFocus == informationReturnFocus,
              metrics.appearance == informationAppearance,
              metrics.appearance >= requiredInformationAppearance,
              abs(metrics.restorationAnchorOffset - savedInformationOffset) < 1 else { return }
        let target = min(savedInformationOffset, metrics.maximumOffset)
        if abs(metrics.offset - target) >= 1 {
            proxy.scrollTo(InformationScrollTarget.restoredPosition, anchor: .top)
        } else {
            informationOffset = min(metrics.offset, metrics.maximumOffset)
        }
    }

    private static let sourceColumnWidth: CGFloat = 350

    private func sourceDescription(in listening: ListeningPresentation, service: String?) -> (text: String, needsDetail: Bool)? {
        guard !externalInput,
              let row = listening.informationSections.first(where: { $0.id == .source })?.rows.first(where: { $0.key == "Source" }),
              let text = informationValue(row.value), text != service, text != listening.album, text != listening.title else { return nil }
        let font = UIFont.systemFont(ofSize: 28)
        let bounds = CGSize(width: Self.sourceColumnWidth, height: .greatestFiniteMagnitude)
        let height = (text as NSString).boundingRect(
            with: bounds, options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil
        ).height
        return (text, height > 3 * ceil(font.lineHeight))
    }

    private func informationValue(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !["unknown", "null", "n/a"].contains(value.lowercased()),
              !value.lowercased().hasPrefix("audio/") else { return nil }
        switch value.lowercased() {
        case "free lossless audio codec (flac)": return "FLAC"
        case "apple lossless audio codec (alac)": return "ALAC"
        case "advanced audio coding (aac)": return "AAC"
        case "mpeg layer-3 (mp3)", "mpeg audio layer 3": return "MP3"
        default: return value
        }
    }

    private func informationSignalCard(_ title: String, items: [String], horizontal: Bool) -> some View {
        let arrangement = horizontal ? AnyLayout(HStackLayout(spacing: 40)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        return arrangement {
            Text(L10n.text(title)).font(.system(size: 27, weight: .semibold))
                .foregroundStyle(.white.opacity(0.82)).accessibilityAddTraits(.isHeader)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Text(verbatim: item).font(.system(size: 30, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }

    private var playModeAvailable: Bool {
        store.connected && !store.sending && store.playMode != nil
            && (store.playback?.controls?.playMode?.values.contains(true) ?? false)
    }

    private var settingsReturnFocus: MorePage {
        lastSettingsPage == .modes && !playModeAvailable ? .appearance : lastSettingsPage
    }

    private func settingsMenu(image: Image?) -> some View {
        HStack(alignment: .top, spacing: 80) {
            VStack(alignment: .leading, spacing: 20) {
                Text(L10n.text("Settings")).font(.title)
                Text(L10n.text("Playback")).font(.caption).foregroundStyle(.secondary)
                settingsButton(L10n.text("Playback appearance"), page: .appearance)
                settingsButton(L10n.text("Playback mode"), page: .modes).disabled(!playModeAvailable)
                Text(L10n.text("Amplifier")).font(.caption).foregroundStyle(.secondary).padding(.top, 12)
                settingsButton(L10n.text("Connection"), page: .connection)
                settingsButton(L10n.text("Diagnostics"), page: .diagnostics)
                Button(L10n.text("Back")) { closeMorePage() }.padding(.top, 12)
            }.frame(maxWidth: 900, alignment: .leading)
            VStack(alignment: .leading, spacing: 24) {
                if (settingsFocus ?? settingsReturnFocus) == .appearance {
                    settingsLayoutPreview(layout, image: image).aspectRatio(16 / 9, contentMode: .fit).accessibilityHidden(true)
                }
                Text(settingsDescriptionTitle).font(.title3.weight(.semibold))
                Text(settingsDescription).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .topLeading).padding(.top, 100)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: settingsFocus)
        }
        .padding(.horizontal, 96).padding(.vertical, 64)
        .focusScope(settingsFocusScope)
        .defaultFocus($settingsFocus, settingsReturnFocus)
        .task {
            await Task.yield()
            guard !Task.isCancelled, morePath.last == .settings else { return }
            settingsFocus = settingsReturnFocus
            resetFocus(in: settingsFocusScope)
        }
    }

    private func settingsButton(_ title: String, page: MorePage) -> some View {
        Button { lastSettingsPage = page; morePath.append(page) } label: {
            HStack(spacing: 20) {
                Text(title)
                Spacer(minLength: 20)
                Text(settingsValue(for: page)).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption)
            }.frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        }
        .accessibilityLabel(title).accessibilityValue(settingsValue(for: page))
        .focused($settingsFocus, equals: page)
    }

    private func settingsValue(for page: MorePage) -> String {
        switch page {
        case .appearance: return settingsLayoutTitle(layout)
        case .modes: return store.connected ? (store.playMode?.label ?? L10n.text("unavailable")) : L10n.text("unavailable")
        case .connection: return connectionHealth.title
        case .diagnostics: return store.amplifierStatus?.model ?? L10n.text("unavailable")
        default: return ""
        }
    }

    private var settingsDescriptionTitle: String {
        switch settingsFocus ?? settingsReturnFocus {
        case .appearance: return L10n.text("Playback appearance")
        case .modes: return L10n.text("Playback mode")
        case .connection: return L10n.text("Connection")
        case .diagnostics: return L10n.text("Diagnostics")
        default: return L10n.text("Settings")
        }
    }

    private var settingsDescription: String {
        switch settingsFocus ?? settingsReturnFocus {
        case .appearance: return L10n.text("Choose the playback layout and display protection.")
        case .modes: return L10n.text("Adjust shuffle and repeat for the current source.")
        case .connection: return L10n.text("Configure the amplifier connection.")
        case .diagnostics: return L10n.text("View device and connection status.")
        default: return ""
        }
    }

    private func settingsLayoutTitle(_ option: PlaybackLayout) -> String {
        switch option {
        case .artwork: return L10n.text("Artwork and metadata")
        case .cinematic: return L10n.text("Full-screen artwork")
        case .typography: return L10n.text("Typography first")
        }
    }

    private func settingsLayoutPreview(_ option: PlaybackLayout, image: Image?) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .bottomLeading) {
                Color(red: 0.06, green: 0.07, blue: 0.09)
                if option == .cinematic, let image {
                    image.resizable().scaledToFill().frame(width: size.width, height: size.height)
                        .blur(radius: size.width * 0.012, opaque: true).clipped().overlay(.black.opacity(0.65))
                }
                HStack(spacing: size.width * 0.045) {
                    if option != .typography {
                        let side = size.width * (option == .cinematic ? 0.21 : 0.30)
                        settingsPreviewArtwork(image).frame(width: side, height: side)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: listening.title).font(.system(size: max(12, size.width * 0.045), weight: .semibold)).lineLimit(1)
                        if let artist = listening.secondaryArtist {
                            Text(verbatim: artist).font(.system(size: max(10, size.width * 0.035))).lineLimit(1)
                        }
                        if let album = listening.listeningAlbum {
                            Text(verbatim: album).font(.system(size: max(9, size.width * 0.03))).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if option == .typography {
                        settingsPreviewArtwork(image).frame(width: size.width * 0.24, height: size.width * 0.24)
                    }
                }.padding(size.width * 0.06)
                    .padding(.bottom, option == .cinematic ? size.width * 0.036 : 0)
            }.frame(width: size.width, height: size.height)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.2)))
        }
    }

    private func settingsPreviewArtwork(_ image: Image?) -> some View {
        ZStack {
            Color.white.opacity(0.1)
            if let image { image.resizable().scaledToFill() }
            else { Image(systemName: listening.artworkSymbol).font(.title3).foregroundStyle(.white.opacity(0.6)) }
        }.clipped().clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func settingsMode(shuffle: Bool, repeatMode: Int) -> PlayMode {
        switch (shuffle, repeatMode) {
        case (false, 0): return .normal
        case (true, 0): return .shuffle
        case (false, 1): return .repeatOne
        case (true, 1): return .shuffleRepeatOne
        case (false, _): return .repeatAll
        case (true, _): return .shuffleRepeatAll
        }
    }

    private func settingsModeAvailable(_ mode: PlayMode) -> Bool {
        store.connected && !store.sending && (store.playback.map { mode.isAvailable(in: $0) } ?? false)
    }

    private func settingsChangeMode(_ mode: PlayMode) {
        guard store.playMode != mode else { return }
        Task { await store.changePlayMode(mode) }
    }

    private func closeMorePage() {
        if !morePath.isEmpty { morePath.removeLast() }
    }

    @ViewBuilder
    private func moreDetails(page: MorePage, image: Image?) -> some View {
        switch page {
        case .information: informationScreen(image: image)
        case .settings: settingsMenu(image: image)
        case .appearance:
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.text("Playback appearance")).font(.system(size: 52, weight: .semibold))
                HStack(alignment: .top, spacing: 32) {
                    ForEach(PlaybackLayout.allCases) { option in
                        Button { storedLayout = option.rawValue } label: {
                            VStack(alignment: .leading, spacing: 14) {
                                settingsLayoutPreview(option, image: image)
                                    .aspectRatio(16 / 9, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                HStack {
                                    Text(settingsLayoutTitle(option)).font(.system(size: 30, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                                    Spacer()
                                    if layout == option { Image(systemName: "checkmark.circle.fill") }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .focused($layoutFocus, equals: option)
                        .accessibilityLabel(settingsLayoutTitle(option))
                        .accessibilityValue(layout == option ? L10n.text("Selected") : "")
                    }
                }
                Text(detailsFocus?.detail ?? (layoutFocus ?? layout).detail)
                    .font(.system(size: 26)).foregroundStyle(.secondary)
                HStack(spacing: 28) {
                    Text(L10n.text("While listening")).font(.callout)
                        .frame(maxWidth: 305, alignment: .leading)
                    ForEach(ListeningDetails.allCases, id: \.self) { option in
                        Button { listeningDetails = option } label: {
                            HStack {
                                Text(option.title)
                                Image(systemName: "checkmark").opacity(listeningDetails == option ? 1 : 0)
                            }
                            .font(.system(size: 28, weight: .medium))
                            .frame(maxWidth: .infinity)
                        }
                        .focused($detailsFocus, equals: option)
                        .accessibilityLabel(option.title)
                        .accessibilityValue(listeningDetails == option ? L10n.text("Selected") : "")
                        .accessibilityHint(option.detail)
                    }
                }
                .focusSection()
                Toggle(isOn: $eveningMode) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("Evening mode"))
                        Text(L10n.text("Dim artwork and track information for evening listening.")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $oledProtection) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("OLED protection"))
                        Text(L10n.text("Dim and gently shift the playback screen after inactivity.")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button(L10n.text("Done")) { closeMorePage() }
            }
            .padding(.horizontal, 48).padding(.vertical, 24)
            .defaultFocus($layoutFocus, layout)
            .onAppear { layoutFocus = layout }
        case .diagnostics: diagnostics
        case .connection:
            connectionSummary
        case .address:
            ConnectionView(host: host, close: { closeMorePage() }) { value in
                store.stopObserving(nextHost: value)
                host = value
                connectionRevision += 1
            }
        case .modes:
            let current = store.playMode
            let shuffle = current == .shuffle || current == .shuffleRepeatOne || current == .shuffleRepeatAll
            let repeatMode = (current == .repeatOne || current == .shuffleRepeatOne) ? 1 :
                ((current == .repeatAll || current == .shuffleRepeatAll) ? 2 : 0)
            let shuffleTarget = settingsMode(shuffle: !shuffle, repeatMode: repeatMode)
            VStack(alignment: .leading, spacing: 28) {
                Text(L10n.text("Playback mode")).font(.title)
                Button { settingsChangeMode(shuffleTarget) } label: {
                    HStack {
                        Text(L10n.text("Shuffle"))
                        Spacer()
                        Text(shuffle ? L10n.text("On") : L10n.text("Off"))
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(current == nil || !settingsModeAvailable(shuffleTarget))
                .accessibilityValue(shuffle ? L10n.text("On") : L10n.text("Off"))
                Text(L10n.text("Repeat")).font(.headline)
                HStack(spacing: 24) {
                    ForEach(0..<3) { value in
                        let target = settingsMode(shuffle: shuffle, repeatMode: value)
                        Button { settingsChangeMode(target) } label: {
                            Label(value == 0 ? L10n.text("No repeat") : (value == 1 ? L10n.text("Repeat track") : L10n.text("Repeat all")),
                                  systemImage: current != nil && repeatMode == value ? "checkmark.circle.fill" : "circle")
                        }
                        .disabled(current == nil || !settingsModeAvailable(target))
                        .accessibilityValue(current != nil && repeatMode == value ? L10n.text("Selected") : "")
                    }
                }
                if let playback = store.playback, current != nil, !settingsModeAvailable(shuffleTarget) {
                    ForEach(ListeningPresentation.directModes(for: playback, shuffled: shuffle), id: \.self) { mode in
                        Button(mode.label) { settingsChangeMode(mode) }
                            .disabled(!store.connected || store.sending)
                    }
                }
                if !store.connected { Text(L10n.text("Not connected to the amplifier.")).foregroundStyle(.orange) }
                if let message = store.commandMessage { Text(message).font(.caption) }
                Button(L10n.text("Back")) { closeMorePage() }
            }.padding(.horizontal, 96).padding(.vertical, 64)
        }
    }

    private var connectionHealth: ConnectionHealth {
        ConnectionHealth(connected: store.connected, status: store.amplifierStatus)
    }

    @ViewBuilder private var connectionBadge: some View {
        let health = connectionHealth
        switch health {
        case .connected:
            connectionLabel(health.title, symbol: "checkmark.circle").foregroundStyle(.mint)
        case .partial:
            connectionLabel(health.title, symbol: "exclamationmark.triangle").foregroundStyle(.orange)
        case .disconnected:
            connectionLabel(health.title).foregroundStyle(.red)
        }
    }

    private var partialConnectionDetail: String {
        guard let status = store.amplifierStatus else {
            return L10n.text("Player data is available. Amplifier status is unavailable.")
        }
        var missing: [String] = []
        if !store.connected { missing.append(L10n.text("player data")) }
        if status.inputName == nil { missing.append(L10n.text("active input")) }
        if status.volumeDB == nil { missing.append(L10n.text("volume")) }
        if status.muted == nil { missing.append(L10n.text("mute status")) }
        return L10n.format("Unavailable: %@.", missing.joined(separator: ", "))
    }

    private var connectionSummary: some View {
        let invalidHost = !store.connected && (try? AmplifierAPI.validatedHost(host)) == nil
        let preferred: ConnectionAction = invalidHost ? .address : (connectionHealth == .partial ? .diagnostics :
            (store.connected ? .address : .reconnect))
        return VStack(alignment: .leading, spacing: 32) {
            Text(L10n.text("Amplifier connection")).font(.system(size: 54, weight: .semibold))
            VStack(alignment: .leading, spacing: 18) {
                if let model = store.amplifierStatus?.model { Text(verbatim: model).font(.title2) }
                Text(verbatim: host).font(.body.monospaced()).lineLimit(2)
                connectionBadge
                if connectionHealth == .partial {
                    Text(partialConnectionDetail).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if invalidHost {
                    Text(L10n.errorDescription(AmplifierAPI.APIError.invalidHost)).font(.callout)
                } else if !store.connected, store.error != nil {
                    Text(L10n.text("Cannot retrieve data from the amplifier right now.")).font(.callout)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(36).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 24))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: connectionHealth)
            HStack(spacing: 32) {
                if connectionHealth == .partial {
                    Button(L10n.text("Diagnostics")) { morePath.append(.diagnostics) }
                        .focused($connectionFocus, equals: .diagnostics)
                }
                if !store.connected && !invalidHost {
                    Button(L10n.text("Reconnect")) { store.retryConnection(); connectionRevision += 1 }
                        .focused($connectionFocus, equals: .reconnect)
                }
                Button(L10n.text("Edit address")) {
                    returningFromAddress = true
                    morePath.append(.address)
                }
                .focused($connectionFocus, equals: .address)
                Button(L10n.text("Back")) { closeMorePage() }
            }
        }
        .frame(maxWidth: 1200, alignment: .leading)
        .onAppear {
            connectionFocus = returningFromAddress ? .address : preferred
            returningFromAddress = false
        }
        .onChange(of: preferred) { _, target in
            guard morePath.last == .connection else { return }
            if connectionFocus == .diagnostics && connectionHealth != .partial ||
                connectionFocus == .reconnect && (store.connected || invalidHost) {
                connectionFocus = target
            }
        }
    }

    private func diagnosticCard<Content: View>(_ title: String, symbol: String,
                                               @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white).padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .font(.system(size: 27)).monospacedDigit()
        .foregroundStyle(.white.opacity(0.84))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(26)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 22))
    }

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text(L10n.text("Diagnostics")).font(.system(size: 52, weight: .semibold))
                Spacer()
                connectionBadge.font(.callout)
            }
            DiagnosticReader(focus: $diagnosticFocus) {
                HStack(alignment: .top, spacing: 24) {
                    VStack(spacing: 24) {
                        diagnosticCard(L10n.text("Network"), symbol: "network") {
                            Text(L10n.format("Host: %@", store.observingHost))
                            if store.controlStreaming != nil { Text(L10n.text("WebSocket: connected")) }
                            if store.controlStreaming == false && !store.presetSubscriptionActive {
                                Text(L10n.text("HTTP player: idle on external input"))
                            } else {
                                Text(store.connected ? L10n.text("HTTP player: connected") : L10n.text("HTTP player: not connected"))
                            }
                        }
                        diagnosticCard(L10n.text("Amplifier"), symbol: "hifispeaker") {
                            Text(L10n.format("Model: %@ • Firmware: %@", store.amplifierStatus?.model ?? L10n.text("unavailable"), store.amplifierStatus?.firmware ?? L10n.text("unavailable")))
                            Text(store.amplifierStatus?.compatibility ?? L10n.text("TCP status: unavailable"))
                            if let status = store.amplifierStatus {
                                Text(L10n.format("Input: %@ • Volume: %@%@", status.inputName ?? L10n.text("unavailable"), status.volumeDB.map { AppLocalization().number($0, fractionDigits: 1) + " dB" } ?? L10n.text("unavailable"), status.muted == true ? L10n.text(" • Muted") : ""))
                                Text(L10n.format("RoomPerfect: %@ • Voicing: %@", status.roomPerfect ?? L10n.text("unavailable"), status.voicing ?? L10n.text("unavailable")))
                            }
                            if let status = store.amplifierStatus, let format = ListeningPresentation.inputFormat(status) {
                                Text(verbatim: format)
                            }
                            if let error = store.amplifierError { Text(error).foregroundStyle(.orange) }
                        }
                        if let error = store.presetError {
                            diagnosticCard(L10n.text("Saved presets"), symbol: "square.grid.2x2") {
                                Text(verbatim: error).foregroundStyle(.orange)
                            }
                        }
                    }
                    VStack(spacing: 24) {
                        diagnosticCard(L10n.text("Player"), symbol: "play.circle") {
                            let controls = capabilities
                            Text(L10n.format("Controls: %@", controls.summary))
                            if let detail = controls.seekDetail { Text(detail) }
                            if let error = store.error { Text(error).foregroundStyle(.orange) }
                        }
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let traffic = store.metrics.summary()
                            diagnosticCard(L10n.text("Synchronization"), symbol: "waveform.path.ecg") {
                                Text(L10n.format("Last event: %@", age(store.lastEventAt, now: context.date)))
                                Text(L10n.format("Last position: %@", age(store.lastPositionAt, now: context.date)))
                                Text(L10n.format("Last snapshot: %@", age(store.lastSnapshotAt, now: context.date)))
                                Text(L10n.format("Last amplifier status: %@", age(store.lastAmplifierAt, now: context.date)))
                                Text(L10n.format("Last minute: %@ HTTP requests • %@ TCP queries • %@ errors",
                                                 String(traffic.http), String(traffic.tcp), String(traffic.errors)))
                                Text(L10n.format("Active queues: %@ • Reconnects: %@", String(traffic.queues), String(traffic.reconnects)))
                                if let mean = traffic.mean, let p95 = traffic.p95 {
                                    Text(L10n.format("Response time: %@ ms mean • %@ ms p95", String(mean), String(p95)))
                                }
                                Text(L10n.format("Resynchronizations: %@", AppLocalization().number(Double(store.resynchronizations))))
                            }
                        }
                    }
                }
            }
            HStack {
                Button(L10n.text("Reconnect")) { store.retryConnection(); connectionRevision += 1 }
                    .focused($diagnosticFocus, equals: .reconnect)
                if store.controlStreaming == nil {
                    Button(L10n.text("Refresh status")) { Task { await store.refreshAmplifier() } }
                        .focused($diagnosticFocus, equals: .refresh)
                }
                Button(L10n.text("Back")) { closeMorePage() }
                    .focused($diagnosticFocus, equals: .back)
            }
            .focusSection()
            .onMoveCommand { direction in
                if direction == .up { diagnosticFocus = .reading }
            }
        }.padding(.horizontal, 48).padding(.vertical, 24)
        .onAppear { store.setDiagnosticsVisible(true) }
        .onDisappear { store.setDiagnosticsVisible(false) }
    }

    private var capabilities: (summary: String, seekDetail: String?) {
        guard store.connected, !externalInput, let playback = store.playback else {
            return (L10n.text("unavailable"), nil)
        }
        let actions = [PlaybackAction.previous, .pause, .resume, .stop, .next].filter { store.isAvailable($0) }
            .map { action in
                switch action {
                case .previous: return L10n.text("previous")
                case .pause: return L10n.text("pause")
                case .resume: return L10n.text("resume")
                case .stop: return "stop"
                case .next: return L10n.text("next")
                }
            }.joined(separator: ", ")
        let seekReason = playback.seekUnavailableReason ?? (store.timing.position == nil || store.positionIsStale(at: .now)
            ? L10n.text("No current position for seeking.") : nil)
        if !actions.isEmpty { return (actions, seekReason ?? L10n.text("Seeking available.")) }
        if seekReason == nil { return (L10n.text("seeking only"), nil) }
        return (playback.controls == nil ? L10n.text("unavailable") : L10n.text("no available actions"), seekReason)
    }

    private func age(_ date: Date?, now: Date) -> String {
        guard let date else { return L10n.text("no sample") }
        return L10n.format("%@ s ago", AppLocalization().number(Double(Int(max(0, now.timeIntervalSince(date)))), fractionDigits: 0))
    }

    @ViewBuilder
    private var playbackProgress: some View {
        if let duration = store.playback?.duration {
            VStack(alignment: .leading, spacing: 8) {
                if !activity.isQuiet, store.playback?.canSeek == true, store.timing.position != nil {
                    Button {
                        receiveRemote(.select)
                    } label: {
                        timedProgress(duration: duration)
                    }
                    .buttonStyle(PlaybackProgressButtonStyle())
                    .focusEffectDisabled()
                    .focused($mainFocus, equals: .seek)
                    .disabled(!store.connected || store.sending)
                } else if store.timing.position != nil {
                    timedProgress(duration: duration)
                }
            }
            .padding(.top, store.playback?.canSeek == true && store.timing.position != nil ? 66 : 0)
        }
    }

    private func timedProgress(duration: Double) -> some View {
        let hidden = activity.isQuiet && listeningDetails == .minimal
        let advancing = store.timing.extrapolating
        return TimelineView(.animation(minimumInterval: advancing ? 1.0 / 30.0 : 1,
                                       paused: scenePhase != .active || hidden || !store.isPlaying)) { _ in
            let now = ContinuousClock.now
            let actual = store.timing.displayedPosition(at: now) ?? 0
            let stale = store.positionIsStale(at: now)
            let target = stale ? nil : seekDraft?.position(from: actual, duration: duration)
            progressBar(actual: actual, duration: duration, target: target, stale: stale)
                .onChange(of: seekDraft != nil && target == nil, initial: true) { _, expired in
                    if expired { activity.cancelSeek() }
                }
        }
        .hiddenDuringListening(hidden)
    }

    private func progressBar(actual: Double, duration: Double, target: Double?, stale: Bool) -> some View {
        let boundedPosition = target ?? actual
        let quiet = activity.isQuiet && contrast != .increased
        let focused = mainFocus == .seek && !activity.isQuiet
        let thickness: CGFloat = focused ? 12 : (quiet ? 3 : 4)
        return VStack(spacing: 12) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let fraction = boundedPosition / duration
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(focused ? 0.35 : (quiet ? 0.12 : 0.18)))
                        .frame(height: thickness)
                    Capsule().fill(.white.opacity(focused ? 1 : (quiet ? 0.50 : 0.65)))
                        .frame(width: width * fraction, height: thickness)
                    if target != nil {
                        let actualX = max(5, min(width - 5, width * actual / duration))
                        let targetX = max(14, min(width - 14, width * fraction))
                        let overlaps = abs(targetX - actualX) < 20
                        Capsule().fill(.cyan).frame(width: 10, height: overlaps ? 18 : 26)
                            .offset(x: actualX - 5, y: overlaps ? -24 : 0)
                        let delta = ((boundedPosition - actual) / 1000).rounded()
                        let seconds = (delta > 0 ? "+" : "") + localization.context.number(delta, fractionDigits: 0)
                        let label = timeLabel(boundedPosition) + "  ·  " + L10n.format("%@ s", seconds)
                        Text(verbatim: label).font(.system(size: 30, weight: .semibold).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .frame(width: 336, height: 48).background(.black.opacity(0.85), in: Capsule())
                            .offset(x: max(0, min(width - 336, width * fraction - 168)), y: -59)
                    }
                    if focused {
                        Circle().fill(.white)
                            .frame(width: 28, height: 28)
                            .offset(x: min(max(0, width * fraction - 14), max(0, width - 28)))
                    }
                }
                .frame(height: 24)
                // Use the space vacated by transport without reflowing the identity above it.
                .offset(y: activity.isQuiet ? (geometry.bounds(of: .named("listeningContent"))?.maxY ?? 28) - 28 : 0)
            }
            .frame(height: 24)
            HStack {
                Text(timeLabel(actual)).hiddenDuringListening(activity.isQuiet)
                Spacer()
                if stale {
                    Text(L10n.text("No fresh position — progress frozen"))
                } else if focused {
                    Text(L10n.text(target == nil ? "Left/right: ±10 s" : "Left/right: ±10 s • Select: confirm"))
                }
                Spacer()
                let remaining = (duration / 1000).rounded(.down) - (actual / 1000).rounded(.down)
                Text((remaining > 0 ? "−" : "") + timeLabel(remaining * 1000))
                    .hiddenDuringListening(activity.isQuiet)
            }
            .font(.system(size: 26).monospacedDigit())
            .foregroundStyle(.white.opacity(focused ? 1 : 0.75))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stale
            ? L10n.text("Playback position") + ", " + L10n.text("No fresh position — progress frozen")
            : L10n.text("Playback position"))
        .accessibilityValue(target == nil
            ? L10n.format("%@ of %@", timeLabel(actual), timeLabel(duration))
            : L10n.format("%@ of %@. Seek target: %@", timeLabel(actual), timeLabel(duration), timeLabel(boundedPosition)))
    }

    private func timeLabel(_ milliseconds: Double) -> String {
        AppLocalization.timeLabel(milliseconds)
    }

    private func artwork(image: Image?, brightness: Double, historical: Bool) -> some View {
        Group {
            if let image {
                image.resizable().scaledToFit()
                    .modifier(EveningHighlights(enabled: eveningMode, brightness: brightness))
                    .overlay {
                        if softenText && brightness > 0.75 {
                            Color.black.opacity(activity.isQuiet ? 0.12 : 0)
                                .animation(reduceMotion ? nil : .easeInOut(duration: activity.isQuiet ? 1.8 : 0.4),
                                           value: activity.isQuiet)
                        }
                    }
                    .opacity(historical ? 0.7 : 1)
                    .id(store.playback?.icon)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.3), radius: 24, y: 12)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: store.playback?.icon)
        .accessibilityHidden(true)
    }

    private func control(_ label: String, symbol: String, action: PlaybackAction) -> some View {
        Button {
            guard receiveRemote(.select) else { return }
            Task {
                await store.send(action)
                if scenePhase == .active && !hasPresentedPanel && store.connected {
                    mainFocus = remoteControls.transport
                }
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .semibold))
                .frame(width: action == store.primaryAction ? 72 : 52, height: 48)
        }
        .modifier(ListeningControlStyle())
        .accessibilityLabel(label)
        .focused($mainFocus, equals: action == .previous ? .previous : (action == .next ? .next : .primary))
        .disabled(!store.connected || store.sending)

    }
}

private extension View {
    // The final scroll position is clamped by the viewport, not by the title's line grid.
    func informationLines(size: CGFloat, weight: UIFont.Weight = .regular) -> some View {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        return self.font(Font(font)).fixedSize(horizontal: false, vertical: true)
            .mask {
                GeometryReader { text in
                    let top = text.frame(in: .named("informationReading")).minY
                    let lines = max(1, (text.size.height / font.lineHeight).rounded())
                    let height = max(1, text.size.height / lines)
                    let clipped = ceil(max(0, 12 - top) / height)
                    Color.white.offset(y: clipped * height)
                }
            }
    }

    // Reserve the same layout without exposing invisible buttons or counters to tvOS focus.
    @ViewBuilder func hiddenDuringListening(_ quiet: Bool) -> some View {
        if quiet {
            hidden().accessibilityHidden(true)
        } else {
            self
        }
    }
}

/// Newer systems supply their native material; tvOS 17 retains native bordered focus.
private struct ListeningControlStyle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if #available(tvOS 26.0, *), !reduceTransparency, contrast != .increased {
            content.buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }
}

private struct ConnectionView: View {
    @EnvironmentObject private var localization: LocalizationSettings
    @State private var draftHost: String
    @State private var error: AmplifierAPI.APIError?
    private enum Focus: Hashable { case host, connect, cancel }
    @FocusState private var focus: Focus?
    let connect: (String) -> Void
    let close: () -> Void

    init(host: String, close: @escaping () -> Void, connect: @escaping (String) -> Void) {
        _draftHost = State(initialValue: host)
        self.connect = connect
        self.close = close
    }

    var body: some View {
        let _ = localization.context
        VStack(alignment: .leading, spacing: 32) {
            HStack(spacing: 24) {
                Image(systemName: "network")
                    .font(.system(size: 44, weight: .medium))
                    .frame(width: 84, height: 84)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.text("Amplifier connection")).font(.title.weight(.semibold))
                    Text(L10n.text("Apple TV and TDAI-2210 must be on the same local network."))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            TextField(L10n.text("Hostname or IPv4 address"), text: $draftHost)
                .font(.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .host)
                .onMoveCommand { direction in
                    if direction == .down { focus = .connect }
                }
            Label(L10n.text("Default: tdai2210.local. No http:// or port number."), systemImage: "info.circle")
                .font(.callout).foregroundStyle(.secondary)
            if let error {
                Label(L10n.errorDescription(error), systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack(spacing: 32) {
                Button {
                    do {
                        let value = try AmplifierAPI.validatedHost(draftHost)
                        connect(value)
                        close()
                    } catch {
                        self.error = error as? AmplifierAPI.APIError
                        focus = .host
                    }
                } label: {
                    Label(L10n.text("Connect"), systemImage: "link")
                }
                .focused($focus, equals: .connect)
                Button { close() } label: {
                    Label(L10n.text("Cancel"), systemImage: "xmark")
                }
                .focused($focus, equals: .cancel)
            }
            .modifier(ListeningControlStyle())
        }
        .frame(maxWidth: 1100, alignment: .leading)
        .padding(64)
        .defaultFocus($focus, .host)
        .onChange(of: draftHost) { _, _ in error = nil }
    }
}
