import Foundation

extension LocalizedStringResource.BundleDescription {
    /// The app's resource bundle, for `LocalizedStringResource(…, bundle: .module)`: SwiftPM's `Bundle.module` is a `Bundle`, not a `BundleDescription`.
    static var module: Self { .atURL(Bundle.module.bundleURL) }
}

extension LocalizedStringResource {
    /// The text in the app's language as plain text, names included without pills.
    var text: String { RefString(self).plain }

    /// Text that is shown as it is, such as git's output, a commit subject or text already localized and put together elsewhere.
    static func verbatim(_ text: String) -> LocalizedStringResource {
        LocalizedStringResource(stringLiteral: text)
    }

    /// Text built from a `RefString`, for an API that takes a resource; its names stay pills.
    static func verbatim(_ text: RefString) -> LocalizedStringResource { verbatim(text.marked) }
}

/// The language the interface shows and the locale its dates and numbers follow.
enum AppLanguage {
    /// The user's locale (region, clock, calendar) with the interface's language, so an English interface on a German system says "5 minutes ago" and still uses the 24-hour clock.
    static let locale: Locale = {
        let language = Bundle.module.preferredLocalizations.first ?? "en"
        var components = Locale.Components(locale: .autoupdatingCurrent)
        components.languageComponents = Locale.Language.Components(languageCode: Locale.LanguageCode(language))
        return Locale(components: components)
    }()
}
