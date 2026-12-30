import Foundation
import PaneSketchApplication
import Sparkle

/// The validated public configuration required before an updater is constructed.
public struct SoftwareUpdateConfiguration: Equatable, Sendable {
  public let feedURL: URL
  public let publicEDKey: String

  public init?(feedURL: String?, publicEDKey: String?) {
    guard
      let feedURL,
      let url = URL(string: feedURL),
      url.scheme?.lowercased() == "https",
      url.host != nil,
      url.user == nil,
      url.password == nil,
      url.fragment == nil,
      let publicEDKey,
      let keyBytes = Data(base64Encoded: publicEDKey),
      keyBytes.count == 32
    else { return nil }
    self.feedURL = url
    self.publicEDKey = publicEDKey
  }
}

/// App-only Sparkle adapter. Construction is only reachable after the app composition root has
/// validated both public settings. The updater is not started until the user enables checks or
/// requests a manual check.
@MainActor
public final class SparkleSoftwareUpdateSettings: SoftwareUpdateSettingsPort {
  private let controller: SPUStandardUpdaterController?
  private var hasStarted = false

  public let isAvailable: Bool

  public var automaticallyChecksForUpdates: Bool {
    controller?.updater.automaticallyChecksForUpdates ?? false
  }

  public convenience init(configuration: SoftwareUpdateConfiguration) {
    self.init(configuration: configuration, bundleInfoDictionary: Bundle.main.infoDictionary ?? [:])
  }

  init(configuration: SoftwareUpdateConfiguration, bundleInfoDictionary: [String: Any]) {
    guard
      let feedString = bundleInfoDictionary["SUFeedURL"] as? String,
      let bundledFeedURL = URL(string: feedString),
      bundledFeedURL == configuration.feedURL,
      bundleInfoDictionary["SUPublicEDKey"] as? String == configuration.publicEDKey
    else {
      controller = nil
      isAvailable = false
      return
    }
    controller = SPUStandardUpdaterController(
      startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    isAvailable = true
  }

  public func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
    guard let controller else { return }
    if enabled { startIfNeeded() }
    controller.updater.automaticallyChecksForUpdates = enabled
  }

  public func startAutomaticChecksIfEnabled() {
    guard let controller, controller.updater.automaticallyChecksForUpdates else { return }
    startIfNeeded()
  }

  public func checkForUpdates() {
    guard let controller else { return }
    startIfNeeded()
    controller.checkForUpdates(nil)
  }

  private func startIfNeeded() {
    guard !hasStarted, let controller else { return }
    hasStarted = true
    controller.startUpdater()
  }
}

/// Fails closed when either half of the public updater configuration is missing or invalid.
@MainActor
public enum SoftwareUpdateSettingsFactory {
  public static func make(
    feedURL: String?,
    publicEDKey: String?,
    configured: (SoftwareUpdateConfiguration) -> any SoftwareUpdateSettingsPort = {
      SparkleSoftwareUpdateSettings(configuration: $0)
    }
  ) -> any SoftwareUpdateSettingsPort {
    guard
      let configuration = SoftwareUpdateConfiguration(
        feedURL: feedURL, publicEDKey: publicEDKey)
    else { return UnavailableSoftwareUpdateSettings() }
    return configured(configuration)
  }
}
