import Foundation

@main struct LocalizationTests {
    @MainActor static func main() {
        let polish = AppLocalization(preferredLanguages: ["pl-PL"], locale: Locale(identifier: "pl_PL"))
        precondition(polish.language == "pl", "Polish language variants select Polish")
        precondition(AppLocalization(preferredLanguages: ["de-DE", "pl-PL"]).language == "en", "Unsupported primary language ignores secondary Polish")
        precondition(AppLocalization(preferredLanguages: ["en-GB"]).language == "en", "English variants")
        precondition(AppLocalization(preferredLanguages: []).language == "en", "Missing language falls back to English")
        precondition(polish.text("Connection", bundle: .main) == "Połączenie", "Polish resource lookup")
        let settings = LocalizationSettings()
        settings.refresh(preferredLanguages: ["en-US"], locale: Locale(identifier: "pl_PL"))
        precondition(settings.context.language == "en", "Activation refresh changes interface language")
        precondition(settings.context.number(-25.5, fractionDigits: 1) == "-25,5", "Regional formatting remains Polish with English interface")
        precondition(AppLocalization.timeLabel(65000) == "1:05", "Minute duration")
        precondition(AppLocalization.timeLabel(3665000) == "1:01:05", "Hour duration")
        let english = AppLocalization(preferredLanguages: ["en-US"], locale: Locale(identifier: "en_US"))
        precondition(english.number(-25.5, fractionDigits: 1) == "-25.5", "English regional formatting")
        precondition(english.text("Connection") == "Connection", "English resource lookup")
        precondition(polish.text("Missing translation uses its English key") == "Missing translation uses its English key", "Missing key falls back to English")
        let expectedLanguage = CommandLine.arguments.last!
        precondition(AppLocalization().language == expectedLanguage, "Actual process language preferences")
        precondition(L10n.text("Connection") == (expectedLanguage == "pl" ? "Połączenie" : "Connection"), "Live resource selection")
        precondition(L10n.errorDescription(URLError(.timedOut)) == (expectedLanguage == "pl" ? "Przekroczono czas połączenia." : "The connection timed out."), "Network errors follow the primary language")
        precondition(AmplifierAPI.APIError.http("getData", 503).errorDescription == (expectedLanguage == "pl" ? "Błąd HTTP 503: getData." : "HTTP error 503: getData."), "Parameterized API errors")
        precondition(AmplifierStatusParser.StatusError.timeout.errorDescription == (expectedLanguage == "pl" ? "Przekroczono czas odczytu TCP 84." : "TCP 84 read timed out."), "TCP errors")
        precondition(L10n.errorDescription(NSError(domain: "FixtureNetwork", code: 123)) == (expectedLanguage == "pl" ? "Żądanie sieciowe nie powiodło się (FixtureNetwork, 123)." : "Network request failed (FixtureNetwork, 123)."), "Unknown network errors retain technical identity in the selected language")
        let bundle = Bundle.main
        for language in ["en", "pl"] {
            let path = bundle.path(forResource: language, ofType: "lproj")!
            let strings = Bundle(path: path)!.localizedString(forKey: "NSLocalNetworkUsageDescription", value: "MISSING", table: "InfoPlist")
            precondition(strings != "MISSING" && strings.contains("LyngView"), "Permission purpose resources")
        }
        print("PASS: localization behavior (\(expectedLanguage))")
    }
}
