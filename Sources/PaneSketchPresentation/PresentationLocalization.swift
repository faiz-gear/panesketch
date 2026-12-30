import Foundation

public enum PauseControlPresentation {
  public static func helpKey(isPaused: Bool, isBusy: Bool) -> String {
    if isBusy { return "menu.pause.busyHelp" }
    return isPaused ? "menu.resume" : "menu.pause"
  }
}

enum PresentationLocalization {
  static func string(_ key: String, locale: Locale) -> String {
    let bundle = localizedBundle(for: locale)
    return String(
      localized: String.LocalizationValue(key), bundle: bundle, locale: locale)
  }

  static func format(_ key: String, locale: Locale, arguments: [CVarArg]) -> String {
    String(format: string(key, locale: locale), locale: locale, arguments: arguments)
  }

  private static func localizedBundle(for locale: Locale) -> Bundle {
    let language = locale.language.languageCode?.identifier
    let localization = language == "zh" ? "zh-Hans" : "en"
    guard
      let localizationURL = Bundle.module.url(
        forResource: localization, withExtension: "lproj"),
      let bundle = Bundle(url: localizationURL)
    else {
      return .module
    }
    return bundle
  }
}
