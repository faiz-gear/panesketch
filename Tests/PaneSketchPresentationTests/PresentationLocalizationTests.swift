import Foundation
import PaneSketchDomain
import XCTest

@testable import PaneSketchPresentation

final class PresentationLocalizationTests: XCTestCase {
  func testPauseControlHelpMatchesTheActionAndBusyState() {
    XCTAssertEqual(PauseControlPresentation.helpKey(isPaused: false, isBusy: false), "menu.pause")
    XCTAssertEqual(PauseControlPresentation.helpKey(isPaused: true, isBusy: false), "menu.resume")
    XCTAssertEqual(
      PauseControlPresentation.helpKey(isPaused: false, isBusy: true), "menu.pause.busyHelp")
    XCTAssertEqual(
      PauseControlPresentation.helpKey(isPaused: true, isBusy: true), "menu.pause.busyHelp")
  }

  func testLanguageBundlesFollowRequestedLocaleInsteadOfHostPreference() {
    XCTAssertEqual(
      PresentationLocalization.string("layout.title", locale: Locale(identifier: "en")),
      "Layout")
    XCTAssertEqual(
      PresentationLocalization.string("layout.title", locale: Locale(identifier: "zh-Hans")),
      "布局")
    XCTAssertEqual(
      PresentationLocalization.string("permission.enable", locale: Locale(identifier: "en-US")),
      "Enable Accessibility")
    XCTAssertEqual(
      PresentationLocalization.string(
        "permission.enable", locale: Locale(identifier: "zh-Hans-CN")),
      "启用辅助功能权限")
  }

  func testExampleLayoutOnboardingCopyExistsInBothLocales() {
    let keys = [
      "onboarding.example.title", "onboarding.example.editor",
      "onboarding.example.browser", "onboarding.example.terminal",
      "onboarding.example.accessibility", "onboarding.example.help",
      "onboarding.example.use", "onboarding.example.confirm.title",
      "onboarding.example.confirm.message", "snap.selector.cancel", "layout.ratio",
    ]
    for locale in [Locale(identifier: "en"), Locale(identifier: "zh-Hans")] {
      for key in keys {
        let value = PresentationLocalization.string(key, locale: locale)
        XCTAssertFalse(value.isEmpty, "Missing \(key) in \(locale.identifier)")
        XCTAssertFalse(value.contains(key), "Unresolved key \(key) in \(locale.identifier)")
      }
    }

    XCTAssertEqual(
      PresentationLocalization.string(
        "onboarding.example.confirm.message", locale: Locale(identifier: "en")),
      "Unsaved layout edits, window bindings, workspace mode, automatic reflow, exclusion rules and the draft name will be reset. Saved workspaces will remain unchanged."
    )
    XCTAssertEqual(
      PresentationLocalization.string(
        "onboarding.example.confirm.message", locale: Locale(identifier: "zh-Hans")),
      "未保存的布局修改、窗口绑定、工作区模式、自动重排、排除规则和草稿名称都将重置。已保存的工作区保持不变。")
  }

  func testSnapSelectorInstructionsDescribePreviewThenExplicitConfirmation() {
    let english = PresentationLocalization.string(
      "snap.selector.instruction", locale: Locale(identifier: "en"))
    let chinese = PresentationLocalization.string(
      "snap.selector.instruction", locale: Locale(identifier: "zh-Hans"))

    XCTAssertTrue(english.localizedCaseInsensitiveContains("preview"))
    XCTAssertTrue(english.localizedCaseInsensitiveContains("confirm"))
    XCTAssertTrue(english.localizedCaseInsensitiveContains("cancel"))
    XCTAssertFalse(english.localizedCaseInsensitiveContains("click the map"))
    XCTAssertTrue(chinese.contains("预览"))
    XCTAssertTrue(chinese.contains("确认"))
    XCTAssertTrue(chinese.contains("取消"))
    XCTAssertFalse(chinese.contains("点击地图"))
  }

  func testExampleLayoutWarningListsEveryDraftValueThatWillReset() {
    let expectedResetTermsByLocale: [(Locale, [String])] = [
      (
        Locale(identifier: "en"),
        [
          "layout edits", "window bindings", "workspace mode", "automatic reflow",
          "exclusion rules", "draft name",
        ]
      ),
      (
        Locale(identifier: "zh-Hans"),
        [
          "布局修改", "窗口绑定", "工作区模式", "自动重排", "排除规则", "草稿名称",
        ]
      ),
    ]

    for (locale, terms) in expectedResetTermsByLocale {
      for key in ["onboarding.example.help", "onboarding.example.confirm.message"] {
        let message = PresentationLocalization.string(key, locale: locale)
        for term in terms {
          XCTAssertTrue(
            message.localizedCaseInsensitiveContains(term),
            "Missing \(term) in \(key) for \(locale.identifier)")
        }
      }
    }
  }

  func testRecommendedModifierResetAppearsForEveryNonDefaultChoice() {
    for modifier in SnapDragModifier.allCases {
      XCTAssertEqual(
        SnapDragModifierSettingsPresentation.showsRecommendedReset(for: modifier),
        modifier != .controlShift, "Reset visibility for \(modifier)")
    }
    XCTAssertTrue(
      SnapDragModifierSettingsPresentation.showsCommandShiftConflict(for: .commandShift))
    XCTAssertFalse(
      SnapDragModifierSettingsPresentation.showsCommandShiftConflict(for: .controlOption))
  }

  func testWorkspaceTopologyRecoveryExplainsBlockedMutationAndProvidesLocalizedAction() {
    for key in [
      "status.workspaceDisplayMissing", "status.workspaceTopologyChanged",
      "status.workspaceTopologyAmbiguous",
    ] {
      for locale in [Locale(identifier: "en"), Locale(identifier: "zh-Hans")] {
        let message = PresentationLocalization.string(key, locale: locale)
        XCTAssertFalse(message.isEmpty, "Missing (key) in (locale.identifier)")
        XCTAssertTrue(
          message.localizedCaseInsensitiveContains("preview")
            || message.contains("预览"), "Recovery action must be clear for (key)")
        XCTAssertTrue(
          message.localizedCaseInsensitiveContains("window")
            || message.contains("窗口"), "No-mutation status must be clear for (key)")
      }
    }
    XCTAssertEqual(
      PresentationLocalization.string(
        "workspace.recovery.previewHere", locale: Locale(identifier: "en")),
      "Preview on Selected Display")
    XCTAssertEqual(
      PresentationLocalization.string(
        "workspace.recovery.previewHere", locale: Locale(identifier: "zh-Hans")),
      "在所选显示器上预览")
  }

  func testLocalizedFormattingUsesTheRequestedLanguage() {
    XCTAssertEqual(
      PresentationLocalization.format(
        "result.windowMoved", locale: Locale(identifier: "en"),
        arguments: ["Editor"]),
      "Moved Editor")
    XCTAssertEqual(
      PresentationLocalization.format(
        "result.windowMoved", locale: Locale(identifier: "zh-Hans"),
        arguments: ["编辑器"]),
      "已移动 编辑器")
    XCTAssertEqual(
      PresentationLocalization.format(
        "inspector.binding.moveTo", locale: Locale(identifier: "en"),
        arguments: ["Browser"]),
      "Move binding to Browser")
    XCTAssertEqual(
      PresentationLocalization.format(
        "inspector.binding.swapWith", locale: Locale(identifier: "zh-Hans"),
        arguments: ["浏览器"]),
      "与浏览器交换绑定")
    XCTAssertEqual(
      PresentationLocalization.format(
        "workspace.exclusions", locale: Locale(identifier: "en"), arguments: [2]),
      "Exclusions (2)")
    XCTAssertEqual(
      PresentationLocalization.format(
        "workspace.exclusions", locale: Locale(identifier: "zh-Hans"), arguments: [2]),
      "排除项（2）")
    XCTAssertEqual(
      PresentationLocalization.string(
        "workspace.exclusions.hint", locale: Locale(identifier: "en")),
      "Excluded matches stay in place during workspace previews.")
    XCTAssertEqual(
      PresentationLocalization.string(
        "workspace.exclusions.hint", locale: Locale(identifier: "zh-Hans")),
      "工作区预览不会移动命中排除规则的窗口。")
    XCTAssertEqual(
      PresentationLocalization.string(
        "workspace.exclusion.selected", locale: Locale(identifier: "en")),
      "Excluded")
    XCTAssertEqual(
      PresentationLocalization.string(
        "workspace.exclusion.selected", locale: Locale(identifier: "zh-Hans")),
      "已排除")
  }

  func testEverySnapSelectorActionHasAnEnglishAndChineseTitle() {
    for action in WindowSnapAction.allCases {
      let key = WindowSnapPresentation.titleKey(for: action)
      for locale in [Locale(identifier: "en"), Locale(identifier: "zh-Hans")] {
        let title = PresentationLocalization.string(key, locale: locale)
        XCTAssertFalse(title.isEmpty, "Missing title for \(action) in \(locale.identifier)")
        XCTAssertFalse(title.contains("window.snap."), "Unresolved key \(key)")
      }
    }
    XCTAssertEqual(
      PresentationLocalization.string(
        "snap.selector.noSelection", locale: Locale(identifier: "en")),
      "No area selected")
    XCTAssertEqual(
      PresentationLocalization.string(
        "snap.selector.noSelection", locale: Locale(identifier: "zh-Hans")),
      "尚未选择区域")
  }

  func testSnapDragMapAccessibilitySummaryIsLocalized() {
    XCTAssertEqual(
      PresentationLocalization.format(
        "snap.drag.mapAccessibilityLabel", locale: Locale(identifier: "en"),
        arguments: ["Main", "Left half"]),
      "Display map. Selected display Main. Selected area Left half.")
    XCTAssertEqual(
      PresentationLocalization.format(
        "snap.drag.mapAccessibilityLabel", locale: Locale(identifier: "zh-Hans"),
        arguments: ["主显示器", "左半"]),
      "显示器布局图。当前显示器：主显示器。当前区域：左半。")
  }

  func testBindingDestinationPresentationDistinguishesMoveFromSwap() {
    let occupiedRegion = RegionID("browser")
    let emptyRegion = RegionID("terminal")
    let bindings = [
      WindowBinding(
        regionID: occupiedRegion,
        rule: WindowMatchRule(bundleIdentifier: "example.browser"))
    ]

    XCTAssertEqual(RegionBindingPresentation.action(for: emptyRegion, among: bindings), .move)
    XCTAssertEqual(RegionBindingPresentation.action(for: occupiedRegion, among: bindings), .swap)
  }

  func testPlanReasonsForWindowsLeftInPlaceAreLocalized() {
    XCTAssertEqual(
      WindowChoiceOptions.planReasonDescription("no-free-region", locale: Locale(identifier: "en")),
      "No free layout region is available. This window will stay where it is")
    XCTAssertEqual(
      WindowChoiceOptions.planReasonDescription(
        "no-free-region", locale: Locale(identifier: "zh-Hans")),
      "没有可用布局区域，此窗口将保持原位")
    XCTAssertEqual(
      WindowChoiceOptions.planReasonDescription(
        "ambiguous-window-reference", locale: Locale(identifier: "en")),
      "The window reference is inconsistent, so it was left untouched")
    XCTAssertEqual(
      WindowChoiceOptions.planReasonDescription(
        "ambiguous-window-reference", locale: Locale(identifier: "zh-Hans")),
      "窗口引用信息不一致，因此不会移动此窗口")
  }
}
