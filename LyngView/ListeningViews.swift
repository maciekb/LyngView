import SwiftUI

enum PlaybackLayout: String, CaseIterable, Identifiable {
    case artwork, cinematic, typography

    var id: String { rawValue }
    var title: String {
        switch self {
        case .artwork: return L10n.text("A — Artwork and metadata")
        case .cinematic: return L10n.text("B — Full-screen artwork")
        case .typography: return L10n.text("C — Typography first")
        }
    }
    var detail: String {
        switch self {
        case .artwork: return L10n.text("Large artwork beside the title. Controls below.")
        case .cinematic: return L10n.text("Artwork as the background. Metadata and controls below.")
        case .typography: return L10n.text("Large title, smaller artwork and compact controls.")
        }
    }
}

enum ListeningDetails: String, CaseIterable {
    case minimal, standard, hifi

    var title: String {
        switch self {
        case .minimal: return L10n.text("Minimal")
        case .standard: return L10n.text("Standard")
        case .hifi: return "Hi-Fi"
        }
    }

    var detail: String {
        switch self {
        case .minimal: return L10n.text("Title and artist, without the progress bar.")
        case .standard: return L10n.text("Title, artist, album and progress bar.")
        case .hifi: return L10n.text("Standard plus source format and amplifier profile when available.")
        }
    }
}

struct EveningHighlights: ViewModifier {
    let enabled: Bool
    let brightness: Double

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            let ceiling = 0.84 - 0.22 * brightness
            // A soft-light curve followed by gain keeps near-white artwork tones distinct.
            content.overlay { Rectangle().fill(Color(white: 0.30)).blendMode(.softLight) }
                .compositingGroup()
                .colorMultiply(Color(white: ceiling))
        } else {
            content
        }
    }
}

struct ListeningBackground: View {
    let layout: PlaybackLayout
    let image: Image?
    let evening: Bool
    let brightness: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geometry in
            if layout == .cinematic, !reduceTransparency, contrast != .increased, let image {
                image.resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .blur(radius: 22, opaque: true)
                    .clipped()
                    .modifier(EveningHighlights(enabled: evening, brightness: brightness))
                    .overlay(.black.opacity(0.10 + 0.56 * brightness))
                    .overlay {
                        LinearGradient(stops: [
                            .init(color: .black.opacity(0.54 + 0.14 * brightness), location: 0),
                            .init(color: .black.opacity(0.08), location: 0.30),
                            .init(color: .black.opacity(0.55), location: 0.60),
                            .init(color: .black.opacity(0.92), location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                        LinearGradient(colors: [.black.opacity(0.52), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                    }
            } else {
                ZStack {
                    Color(red: 0.06, green: 0.07, blue: 0.09)
                    if image == nil, !reduceTransparency, contrast != .increased {
                        RadialGradient(colors: [.white.opacity(0.07), .clear], center: .center,
                                       startRadius: 0, endRadius: geometry.size.height * 0.6)
                    }
                    if !reduceTransparency, contrast != .increased, let image {
                        image.resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped().blur(radius: 90)
                            .modifier(EveningHighlights(enabled: evening, brightness: brightness))
                            .overlay(.black.opacity(layout == .typography ? 0.85 : 0.76))
                    }
                    LinearGradient(colors: [.clear, .black.opacity(0.45)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct ListeningLayout<Header: View, Artwork: View, Metadata: View, Progress: View, Transport: View, Feedback: View>: View {
    let layout: PlaybackLayout
    let dense: Bool
    let hasImage: Bool
    let header: Header
    let artwork: Artwork
    let metadata: (CGFloat) -> Metadata
    let progress: Progress
    let transport: Transport
    let feedback: Feedback

    var body: some View {
        VStack(spacing: 16) {
            header
            GeometryReader { area in
                identity(in: area.size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: hasImage && layout == .cinematic ? .bottomLeading : .center)
            }
            progress
            transport
            feedback.fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func identity(in area: CGSize) -> some View {
        if !hasImage {
            let width = min(1350, area.width * 0.94)
            metadata(width).frame(maxWidth: width)
        } else if layout == .artwork || layout == .cinematic {
            let cinematic = layout == .cinematic
            let lift = cinematic ? min(70, max(0, area.height - 472)) : 0
            let side = min(area.height - lift, cinematic || dense ? 472 : 560)
            let gap: CGFloat = dense ? 48 : 72
            let inset: CGFloat = cinematic ? 72 : 0
            HStack(alignment: layout == .cinematic ? .bottom : .center, spacing: gap) {
                artwork.frame(width: side, height: side)
                metadata(max(0, area.width - inset - side - gap)).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, inset)
            .padding(.bottom, lift)
        } else {
            let side = min(area.height, dense ? 392 : 472)
            let gap: CGFloat = dense ? 56 : 128
            let width: CGFloat = dense ? 1620 : 1480
            HStack(spacing: gap) {
                metadata(max(0, min(area.width, width) - side - gap))
                artwork.frame(width: side, height: side)
            }
            .frame(maxWidth: width)
        }
    }
}
