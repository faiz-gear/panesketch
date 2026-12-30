import Foundation
import PaneSketchApplication
@testable import PaneSketchUpdateInfrastructure
import XCTest

@MainActor
private final class AvailableUpdateSettingsStub: SoftwareUpdateSettingsPort {
  let isAvailable = true
  var automaticallyChecksForUpdates = false

  func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
    automaticallyChecksForUpdates = enabled
  }

  func checkForUpdates() {}
}

final class SparkleSoftwareUpdateSettingsTests: XCTestCase {
  func testConfigurationRequiresAnHTTPSFeedAndThirtyTwoBytePublicKey() {
    let key = Data(repeating: 7, count: 32).base64EncodedString()

    XCTAssertNotNil(
      SoftwareUpdateConfiguration(
        feedURL: "https://updates.example.test/appcast.xml", publicEDKey: key))
    XCTAssertNil(SoftwareUpdateConfiguration(feedURL: nil, publicEDKey: key))
    XCTAssertNil(
      SoftwareUpdateConfiguration(
        feedURL: "http://updates.example.test/appcast.xml", publicEDKey: key))
    XCTAssertNil(
      SoftwareUpdateConfiguration(
        feedURL: "https://user:secret@updates.example.test/feed", publicEDKey: key))
    XCTAssertNil(
      SoftwareUpdateConfiguration(
        feedURL: "https://updates.example.test/feed#private", publicEDKey: key))
    XCTAssertNil(
      SoftwareUpdateConfiguration(
        feedURL: "https://updates.example.test/feed", publicEDKey: "not a key"))
  }

  @MainActor
  func testFactoryDoesNotConstructUpdaterForMissingOrInvalidConfiguration() {
    let key = Data(repeating: 3, count: 32).base64EncodedString()
    var constructionCount = 0

    let missingFeed = SoftwareUpdateSettingsFactory.make(
      feedURL: nil, publicEDKey: key,
      configured: { _ in
        constructionCount += 1
        return AvailableUpdateSettingsStub()
      })
    let invalidScheme = SoftwareUpdateSettingsFactory.make(
      feedURL: "http://updates.example.test/appcast.xml", publicEDKey: key,
      configured: { _ in
        constructionCount += 1
        return UnavailableSoftwareUpdateSettings()
      })

    XCTAssertFalse(missingFeed.isAvailable)
    XCTAssertFalse(invalidScheme.isAvailable)
    XCTAssertFalse(missingFeed.automaticallyChecksForUpdates)
    XCTAssertEqual(constructionCount, 0)
  }

  @MainActor
  func testFactoryConstructsUpdaterOnlyWhenBothPublicSettingsAreValid() {
    let key = Data(repeating: 9, count: 32).base64EncodedString()
    var receivedConfiguration: SoftwareUpdateConfiguration?

    let settings = SoftwareUpdateSettingsFactory.make(
      feedURL: "https://updates.example.test/appcast.xml", publicEDKey: key,
      configured: { configuration in
        receivedConfiguration = configuration
        return AvailableUpdateSettingsStub()
      })

    XCTAssertTrue(settings.isAvailable)
    XCTAssertEqual(
      receivedConfiguration?.feedURL.absoluteString, "https://updates.example.test/appcast.xml")
    XCTAssertEqual(receivedConfiguration?.publicEDKey, key)
  }

  @MainActor
  func testSparkleAdapterFailsClosedWhenBundleConfigurationDoesNotMatchValidatedValues() {
    let key = Data(repeating: 5, count: 32).base64EncodedString()
    guard
      let configuration = SoftwareUpdateConfiguration(
        feedURL: "https://updates.example.test/appcast.xml", publicEDKey: key)
    else {
      XCTFail("Expected valid update configuration")
      return
    }
    let adapter = SparkleSoftwareUpdateSettings(
      configuration: configuration,
      bundleInfoDictionary: [
        "SUFeedURL": "https://different.example.test/appcast.xml",
        "SUPublicEDKey": key,
      ])

    XCTAssertFalse(adapter.isAvailable)
    XCTAssertFalse(adapter.automaticallyChecksForUpdates)
    adapter.setAutomaticallyChecksForUpdates(true)
    adapter.checkForUpdates()
    XCTAssertFalse(adapter.automaticallyChecksForUpdates)
  }
}
