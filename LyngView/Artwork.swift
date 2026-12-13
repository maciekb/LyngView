import Foundation

/// Validates artwork addresses independently of the view and network loader.
enum ArtworkAddress {
    static func url(_ value: String) -> URL? {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        if scheme == "http", url.port == 8080, !safeLocalPath(url) { return nil }
        return url
    }

    private static func safeLocalPath(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil else { return false }
        let path = components.percentEncodedPath
        let pattern = #"^/(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_-]+\.(?:png|jpe?g|webp|gif)$"#
        guard path.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil else { return false }
        return !path.split(separator: "/").contains { $0.lowercased() == "api" }
    }

    static func resolved(_ value: String, host: String) -> URL? {
        guard let url = url(value) else { return nil }
        if url.scheme?.lowercased() == "http", url.host?.lowercased() == "static.airable.io",
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.scheme = "https"
            return components.url
        }
        if url.scheme?.lowercased() == "http", url.port == 8080, let source = url.host,
           source.split(separator: ".").count == 4,
           source.split(separator: ".").allSatisfy({ UInt8($0) != nil }),
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.host = host
            return components.url
        }
        return url
    }

    static func redirectAllowed(from source: URL, to destination: URL) -> Bool {
        guard let checked = url(destination.absoluteString),
              checked.scheme?.lowercased() == "https", checked.port != 8080 else { return false }
        return source.scheme?.lowercased() == "http" || source.scheme?.lowercased() == "https"
    }
}

#if canImport(UIKit) && canImport(SwiftUI)
import SwiftUI
import UIKit
import ImageIO

private final class ArtworkRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let source = response.url, let destination = request.url,
              ArtworkAddress.redirectAllowed(from: source, to: destination) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

private final class ArtworkThumbnail: Sendable {
    let image: CGImage
    let brightness: Double

    init(_ image: CGImage) {
        self.image = image
        // Sample once per decoded thumbnail, off the main actor.
        guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue), let pixel = context.data else {
            brightness = 0.5
            return
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        brightness = Double(pixel.load(as: UInt8.self)) / 255
    }
}

private actor ArtworkLoader {
    static let shared = ArtworkLoader()
    private static let maximumBytes = 5 * 1024 * 1024
    private let cache: NSCache<NSURL, ArtworkThumbnail> = {
        let cache = NSCache<NSURL, ArtworkThumbnail>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 64
        return cache
    }()
    private let session = URLSession(configuration: .ephemeral, delegate: ArtworkRedirectDelegate(), delegateQueue: nil)

    func thumbnail(for url: URL) async throws -> ArtworkThumbnail? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let (bytes, response) = try await session.bytes(from: url)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              response.mimeType?.lowercased().hasPrefix("image/") == true,
              response.expectedContentLength <= Int64(Self.maximumBytes) else { return nil }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < Self.maximumBytes else { return nil }
            data.append(byte)
        }
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 40_000_000 / height,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
              ] as CFDictionary) else { return nil }
        try Task.checkCancellation()
        let result = ArtworkThumbnail(thumbnail)
        cache.setObject(result, forKey: url as NSURL, cost: thumbnail.bytesPerRow * thumbnail.height)
        return result
    }
}

struct CachedArtwork<Content: View>: View {
    let url: URL?
    let transaction: Transaction
    @ViewBuilder let content: (Image?, Double) -> Content
    @State private var artwork: (image: Image, brightness: Double)?

    init(url: URL?, transaction: Transaction, @ViewBuilder content: @escaping (Image?, Double) -> Content) {
        self.url = url
        self.transaction = transaction
        self.content = content
    }

    var body: some View {
        content(artwork?.image, artwork?.brightness ?? 0)
            .task(id: url) {
                artwork = nil
                guard let url, let thumbnail = try? await ArtworkLoader.shared.thumbnail(for: url),
                      !Task.isCancelled else { return }
                withTransaction(transaction) {
                    artwork = (Image(uiImage: UIImage(cgImage: thumbnail.image)), thumbnail.brightness)
                }
            }
    }
}
#endif
