import Foundation
import Combine

struct AppLocalization: Equatable {
    let language: String
    let locale: Locale

    init(preferredLanguages: [String] = Locale.preferredLanguages, locale: Locale = .current) {
        let primary = preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        language = primary == "pl" ? "pl" : "en"
        self.locale = locale
    }

    // Use the interface language for SwiftUI and accessibility; format numbers separately.
    var interfaceLocale: Locale {
        Locale(identifier: language + "_" + (locale.region?.identifier ?? "US"))
    }

    func text(_ key: String, bundle: Bundle = .main) -> String {
        guard let path = bundle.path(forResource: language, ofType: "lproj"),
              let localized = Bundle(path: path) else { return key }
        return localized.localizedString(forKey: key, value: key, table: nil)
    }

    func number(_ value: Double, fractionDigits: Int? = nil) -> String {
        if let fractionDigits {
            return value.formatted(.number.precision(.fractionLength(fractionDigits)).locale(locale))
        }
        return value.formatted(.number.locale(locale))
    }

    static func timeLabel(_ milliseconds: Double) -> String {
        let seconds = Int(min(Double(Int.max / 1000), max(0, milliseconds / 1000)))
        if seconds >= 3600 {
            return String(format: "%ld:%02ld:%02ld", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%ld:%02ld", seconds / 60, seconds % 60)
    }
}

@MainActor
final class LocalizationSettings: ObservableObject {
    @Published private(set) var context = AppLocalization()

    func refresh(preferredLanguages: [String] = Locale.preferredLanguages, locale: Locale = .current) {
        context = AppLocalization(preferredLanguages: preferredLanguages, locale: locale)
    }
}

// Evaluate retained feedback when displayed, so a language change also updates old messages.
struct LocalizedMessage {
    private let render: () -> String
    init(_ render: @escaping () -> String) { self.render = render }
    var text: String { render() }
}

enum L10n {
    static func text(_ key: String) -> String { AppLocalization().text(key) }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: Locale(identifier: "en_US_POSIX"), arguments: arguments)
    }

    // OS error descriptions may use a secondary supported language. Own the network wording.
    static func errorDescription(_ error: Error) -> String {
        if let error = error as? AmplifierAPI.APIError { return error.errorDescription ?? text("Network request failed.") }
        if let error = error as? AmplifierStatusParser.StatusError { return error.errorDescription ?? text("Network request failed.") }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorTimedOut: return text("The connection timed out.")
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost: return text("Cannot connect to the amplifier.")
            case NSURLErrorNetworkConnectionLost: return text("The network connection was lost.")
            case NSURLErrorNotConnectedToInternet: return text("No network connection.")
            case NSURLErrorDataNotAllowed: return text("Network access is unavailable.")
            default: break
            }
        }
        return format("Network request failed (%@, %@).", nsError.domain, String(nsError.code))
    }
}
