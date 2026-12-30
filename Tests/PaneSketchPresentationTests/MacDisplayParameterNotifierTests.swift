import AppKit
import PaneSketchInfrastructure
import XCTest

@MainActor
final class MacDisplayParameterNotifierTests: XCTestCase {
  func testAppKitDisplayParameterNotificationIsPublishedAsTopologyChange() async {
    let notifier = MacDisplayParameterNotifier()
    let stream = notifier.topologyChanges()
    let nextEvent = Task {
      var iterator = stream.makeAsyncIterator()
      return await iterator.next()
    }
    await Task.yield()

    NotificationCenter.default.post(
      name: NSApplication.didChangeScreenParametersNotification, object: nil)

    let event: Void? = await nextEvent.value
    if case .none = event { XCTFail("Expected the screen-change event") }
  }
}
