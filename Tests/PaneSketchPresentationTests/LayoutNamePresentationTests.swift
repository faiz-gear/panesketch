import Foundation
import PaneSketchDomain
import XCTest

@testable import PaneSketchPresentation

final class LayoutNamePresentationTests: XCTestCase {
  func testOnlyCanonicalPresetNamesUseLocalizedLabels() {
    XCTAssertEqual(
      LayoutNamePresentation.displayName(
        for: .developerWorkspace, locale: Locale(identifier: "en")),
      "Developer 60/20/20")
    XCTAssertEqual(
      LayoutNamePresentation.displayName(
        for: .developerWorkspace, locale: Locale(identifier: "zh-Hans")),
      "开发工作区 60/20/20")

    let renamedPreset = LayoutDefinition(
      id: LayoutDefinition.developerWorkspace.id, name: "Writing Desk",
      root: LayoutDefinition.developerWorkspace.root)
    XCTAssertEqual(
      LayoutNamePresentation.displayName(
        for: renamedPreset, locale: Locale(identifier: "en")),
      "Writing Desk")
    XCTAssertEqual(
      LayoutNamePresentation.displayName(
        for: renamedPreset, locale: Locale(identifier: "zh-Hans")),
      "Writing Desk")
  }

  func testEditedNameWinsBeforeLayoutIsSaved() {
    XCTAssertEqual(
      LayoutNamePresentation.displayName(
        for: .developerWorkspace, editedName: "Research",
        locale: Locale(identifier: "zh-Hans")),
      "Research")
  }

  func testCustomLayoutNameIsPreservedWithoutPresetLocalization() {
    let custom = LayoutDefinition(
      id: "custom-grid", name: "Research Desk",
      root: .region(RegionID("main")))

    XCTAssertEqual(
      LayoutNamePresentation.displayName(
        for: custom, locale: Locale(identifier: "zh-Hans")),
      "Research Desk")
  }
}
