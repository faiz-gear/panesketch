import AppKit
import PaneSketchApplication
import PaneSketchDomain
import SwiftUI
import UniformTypeIdentifiers

private func presentationString(_ key: String, locale: Locale) -> String {
  PresentationLocalization.string(key, locale: locale)
}

private func presentationFormat(_ key: String, locale: Locale, arguments: [CVarArg]) -> String {
  PresentationLocalization.format(key, locale: locale, arguments: arguments)
}

private func autoReflowStatusText(
  _ state: AutomaticReflowSessionState, locale: Locale
) -> String {
  let key: String
  switch state {
  case .off: key = "workspace.autoReflow.state.off"
  case .waitingForApply: key = "workspace.autoReflow.state.waiting"
  case .active: key = "workspace.autoReflow.state.active"
  case .paused: key = "workspace.autoReflow.state.paused"
  }
  return presentationString(key, locale: locale)
}

private struct DisplayLayoutThumbnail: View {
  let display: DisplaySnapshot
  let layout: LayoutDefinition

  var body: some View {
    let bounds = display.usableFrame
    let regions = (try? LayoutResolver.resolve(layout, in: bounds)) ?? []
    GeometryReader { proxy in
      let scale = min(
        Double(proxy.size.width) / max(bounds.width, 1),
        Double(proxy.size.height) / max(bounds.height, 1))
      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
          .fill(Color.primary.opacity(0.035))
        Canvas { context, _ in
          for region in regions {
            let frame = region.frame
            let rect = CGRect(
              x: (frame.minX - bounds.minX) * scale,
              y: (frame.minY - bounds.minY) * scale,
              width: frame.width * scale, height: frame.height * scale)
            let path = Path(roundedRect: rect, cornerRadius: 2)
            context.fill(path, with: .color(Color.accentColor.opacity(0.16)))
            context.stroke(path, with: .color(Color.accentColor.opacity(0.6)), lineWidth: 0.8)
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
          .strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.8)
      }
    }
    .frame(width: 74, height: 42)
    .accessibilityHidden(true)
  }
}

private func autoReflowStateSymbol(_ state: AutomaticReflowSessionState) -> String {
  switch state {
  case .off: "minus.circle"
  case .waitingForApply: "clock"
  case .active: "checkmark.circle.fill"
  case .paused: "pause.circle"
  }
}

private struct InspectorSectionGroupBoxStyle: GroupBoxStyle {
  func makeBody(configuration: Configuration) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      configuration.label
        .font(.headline)
      configuration.content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 5)
    .overlay(alignment: .bottom) { Divider() }
  }
}

private struct SplitDividerHandle: View {
  @Environment(\.locale) private var locale
  @State private var isHovered = false
  @State private var isDragging = false
  let label: String
  let path: [Bool]
  let axis: SplitAxis
  let ratio: Double
  let gap: Double
  let dividerCoordinate: Double
  let parentFrame: Rect2D
  let onChange: ([Bool], Double) -> Void
  let onBegin: () -> Void
  let onEnd: () -> Void

  var body: some View {
    let horizontal = axis == .horizontal
    let divider = dividerCoordinate
    ZStack {
      Capsule()
        .fill(isHovered || isDragging ? Color.accentColor : Color.secondary.opacity(0.7))
        .frame(width: horizontal ? 3 : 30, height: horizontal ? 30 : 3)
    }
    .frame(
      width: horizontal ? 24 : CGFloat(parentFrame.width),
      height: horizontal ? CGFloat(parentFrame.height) : 24
    )
    .position(
      x: CGFloat(horizontal ? divider : parentFrame.minX + parentFrame.width / 2),
      y: CGFloat(horizontal ? parentFrame.minY + parentFrame.height / 2 : divider)
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .gesture(
      DragGesture(minimumDistance: 2, coordinateSpace: .named("layoutCanvas"))
        .onChanged { gesture in
          if !isDragging {
            isDragging = true
            onBegin()
          }
          let coordinate = Double(horizontal ? gesture.location.x : gesture.location.y)
          let newRatio =
            (try? LayoutEditing.ratio(
              atCoordinate: coordinate, in: parentFrame, axis: axis, gap: gap)) ?? ratio
          onChange(path, min(max(newRatio, 0.15), 0.85))
        }
        .onEnded { _ in
          isDragging = false
          onEnd()
        }
    )
    .accessibilityElement()
    .accessibilityLabel(Text(label))
    .accessibilityValue(
      presentationFormat("layout.percentage", locale: locale, arguments: [Int(ratio * 100)])
    )
    .accessibilityAdjustableAction { direction in
      let delta = direction == .increment ? 0.01 : -0.01
      onBegin()
      onChange(path, min(max(ratio + delta, 0.15), 0.85))
      onEnd()
    }
    .focusable()
    .onKeyPress(.leftArrow) { adjustFromKeyboard(horizontal: true, negative: true) }
    .onKeyPress(.rightArrow) { adjustFromKeyboard(horizontal: true, negative: false) }
    .onKeyPress(.upArrow) { adjustFromKeyboard(horizontal: false, negative: true) }
    .onKeyPress(.downArrow) { adjustFromKeyboard(horizontal: false, negative: false) }
    .help(presentationString("layout.split.dragHelp", locale: locale))
  }

  private func adjustFromKeyboard(horizontal: Bool, negative: Bool) -> KeyPress.Result {
    guard horizontal == (axis == .horizontal) else { return .ignored }
    let delta = negative ? -0.01 : 0.01
    onBegin()
    onChange(path, min(max(ratio + delta, 0.15), 0.85))
    onEnd()
    return .handled
  }
}

private struct ExampleWindowLayoutPreview: View {
  @Environment(\.locale) private var locale

  var body: some View {
    GeometryReader { geometry in
      let gap: CGFloat = 4
      let availableWidth = max(0, geometry.size.width - gap)
      let editorWidth = availableWidth * 0.6
      HStack(spacing: gap) {
        windowRegion("onboarding.example.editor", symbol: "chevron.left.forwardslash.chevron.right")
          .frame(width: editorWidth, height: geometry.size.height)
        VStack(spacing: gap) {
          windowRegion("onboarding.example.browser", symbol: "globe")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          windowRegion("onboarding.example.terminal", symbol: "terminal")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: availableWidth - editorWidth, height: geometry.size.height)
      }
    }
    .padding(6)
    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      presentationString("onboarding.example.accessibility", locale: locale))
  }

  private func windowRegion(_ key: String, symbol: String) -> some View {
    VStack(spacing: 5) {
      Image(systemName: symbol)
        .font(.system(size: 14, weight: .medium))
        .accessibilityHidden(true)
      Text(presentationString(key, locale: locale))
        .font(.caption2)
        .lineLimit(1)
        .allowsTightening(true)
        .minimumScaleFactor(0.55)
    }
    .foregroundStyle(.primary)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor.opacity(0.45)) }
  }
}

@MainActor
public struct LayoutEditorView: View {
  @ObservedObject private var model: LayoutEditorModel
  @Environment(\.locale) private var locale
  @Environment(\.scenePhase) private var scenePhase
  @State private var isPermissionPromptDismissed = false
  @State private var showsSnapSelector = false
  @State private var focusedSnapDisplayID: String?
  @State private var snapTarget: SnapTargetSnapshot?
  @State private var showsLayoutImporter = false
  @State private var showsLayoutExporter = false
  @State private var layoutExportDocument: LayoutTransferDocument?
  @State private var showsExampleLayoutConfirmation = false

  public init(model: LayoutEditorModel) {
    _model = ObservedObject(wrappedValue: model)
  }

  init(model: LayoutEditorModel, exampleLayoutConfirmationPresented: Bool) {
    _model = ObservedObject(wrappedValue: model)
    _showsExampleLayoutConfirmation = State(initialValue: exampleLayoutConfirmationPresented)
  }

  public var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      HSplitView {
        canvasColumn
          .frame(minWidth: 520, idealWidth: 700, maxWidth: .infinity, maxHeight: .infinity)
        inspector
          .frame(minWidth: 290, idealWidth: 330, maxWidth: 390, maxHeight: .infinity)
      }
      Divider()
      statusBar
    }
    .frame(minWidth: 880, minHeight: 560)
    .background(.windowBackground)
    .navigationTitle(Text(presentationString("app.title", locale: locale)))
    .onOpenURL { url in
      Task { _ = await model.handleExternalURL(url) }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { Task { await model.refreshPermission() } }
    }
    .onChange(of: model.selectedDisplayID) { _, displayID in
      if displayID != focusedSnapDisplayID { showsSnapSelector = false }
    }
    .onChange(of: model.topology?.version) { _, _ in
      showsSnapSelector = false
    }
    .onChange(of: model.authorization) { _, authorization in
      if authorization != .granted { showsSnapSelector = false }
    }
    .onChange(of: model.isPaused) { _, isPaused in
      if isPaused { showsSnapSelector = false }
    }
    .onChange(of: model.isBusy) { _, isBusy in
      if isBusy { showsSnapSelector = false }
    }
    .onChange(of: showsSnapSelector) { _, isPresented in
      if !isPresented {
        snapTarget = nil
        focusedSnapDisplayID = nil
      }
    }
    .alert(
      Text(presentationString("onboarding.example.confirm.title", locale: locale)),
      isPresented: $showsExampleLayoutConfirmation
    ) {
      Button(
        presentationString("onboarding.example.use", locale: locale),
        role: .destructive
      ) {
        model.selectExampleLayout()
      }
      Button(presentationString("snap.selector.cancel", locale: locale), role: .cancel) {}
    } message: {
      Text(presentationString("onboarding.example.confirm.message", locale: locale))
    }
    .task { await model.observeDisplayChanges() }
    .fileImporter(
      isPresented: $showsLayoutImporter, allowedContentTypes: [.json],
      allowsMultipleSelection: false
    ) { result in
      switch result {
      case .success(let urls):
        guard let url = urls.first else { return }
        Task { await LayoutTransferFileImport.importLayout(from: url, into: model) }
      case .failure(let error):
        if !isUserCancellation(error) { model.reportLayoutImportFileFailure(isTooLarge: false) }
      }
    }
    .fileExporter(
      isPresented: $showsLayoutExporter, document: layoutExportDocument, contentType: .json,
      defaultFilename: "PaneSketch-Layout"
    ) { result in
      switch result {
      case .success: model.completeLayoutExport()
      case .failure(let error):
        if !isUserCancellation(error) { model.failLayoutExport() }
      }
    }
  }

  private var toolbar: some View {
    HStack(spacing: 12) {
      Image(systemName: "rectangle.split.2x1")
        .font(.title3)
        .foregroundStyle(.tint)
        .accessibilityHidden(true)
      Picker(
        presentationString("layout.picker", locale: locale),
        selection: Binding(
          get: { model.layout.id },
          set: { id in
            if let value = model.layouts.first(where: { $0.id == id }) { model.selectLayout(value) }
          }
        )
      ) {
        ForEach(model.layouts, id: \.id) { layout in
          Text(LayoutNamePresentation.displayName(for: layout, locale: locale)).tag(layout.id)
        }
      }
      .frame(width: 220)
      .disabled(model.isBusy)

      Button {
        Task {
          let name = presentationFormat(
            "layout.duplicate.name", locale: locale, arguments: [model.layoutName])
          _ = await model.duplicateCurrentLayout(named: name)
        }
      } label: {
        Label(
          presentationString("layout.duplicate", locale: locale),
          systemImage: "plus.square.on.square")
      }
      .labelStyle(.iconOnly)
      .help(presentationString("layout.duplicate", locale: locale))
      .accessibilityLabel(Text(presentationString("layout.duplicate", locale: locale)))
      .disabled(model.isBusy)

      displayMenu
      Spacer(minLength: 8)
      Button {
        Task { await model.refreshWindows() }
      } label: {
        Label(
          presentationString("window.refresh.short", locale: locale),
          systemImage: "arrow.clockwise")
      }
      .labelStyle(.iconOnly)
      .help(presentationString("window.refresh.help", locale: locale))
      .accessibilityLabel(Text(presentationString("window.refresh", locale: locale)))
      .disabled(model.isBusy)

      Button {
        model.togglePaused()
      } label: {
        Label(
          presentationString(
            model.isPaused ? "menu.resume.short" : "menu.pause.short", locale: locale),
          systemImage: model.isPaused ? "play.fill" : "pause.fill")
      }
      .labelStyle(.iconOnly)
      .help(
        presentationString(
          PauseControlPresentation.helpKey(isPaused: model.isPaused, isBusy: model.isBusy),
          locale: locale)
      )
      .accessibilityLabel(
        Text(
          presentationString(
            model.isPaused ? "menu.resume" : "menu.pause", locale: locale))
      )
      .disabled(model.isBusy)

      Button {
        guard let reference = model.selectedWindowReference,
          let window = model.windows.first(where: { $0.reference == reference }),
          let display = model.selectedDisplay,
          let topology = model.topology
        else { return }
        snapTarget = SnapTargetSnapshot(
          reference: reference, targetWindowLabel: windowTitle(window),
          displayID: display.id, displayFrame: display.usableFrame, displays: topology.displays,
          topologyVersion: topology.version)
        focusedSnapDisplayID = display.id
        showsSnapSelector = true
      } label: {
        Label(
          presentationString("window.snap.chooseArea", locale: locale),
          systemImage: "square.split.2x2")
      }
      .help(presentationString("window.snap.chooseArea.help", locale: locale))
      .accessibilityLabel(Text(presentationString("window.snap.chooseArea", locale: locale)))
      .disabled(
        model.authorization != .granted || model.topology == nil || model.selectedDisplay == nil
          || model.selectedWindowReference == nil || model.isBusy || model.isPaused
      )
      .popover(isPresented: $showsSnapSelector, arrowEdge: .bottom) {
        if let target = snapTarget {
          SnapSelectorPopover(
            displayID: target.displayID, displayFrame: target.displayFrame,
            displays: target.displays, targetWindowLabel: target.targetWindowLabel,
            title: presentationString("snap.selector.title", locale: locale),
            instruction: presentationString("snap.selector.instruction", locale: locale),
            confirmTitle: presentationString("snap.selector.confirm", locale: locale),
            cancelTitle: presentationString("snap.selector.cancel", locale: locale),
            actionTitle: { snapTitle($0) },
            onConfirm: { action in
              showsSnapSelector = false
              snapTarget = nil
              Task {
                await model.snapWindow(
                  action, reference: target.reference, displayID: target.displayID,
                  expectedTopologyVersion: target.topologyVersion)
              }
            },
            onCancel: { showsSnapSelector = false }
          )
          .frame(width: 500, height: 560)
        }
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 12)
  }

  private var displayMenu: some View {
    Menu {
      if let topology = model.topology {
        ForEach(topology.displays, id: \.id) { display in
          Button {
            model.selectDisplay(display.id)
          } label: {
            if model.selectedDisplayID == display.id {
              Label(displayLabel(display), systemImage: "checkmark")
            } else {
              Text(displayLabel(display))
            }
          }
        }
      } else {
        Text(presentationString("display.unavailable", locale: locale))
      }
    } label: {
      Label(
        model.selectedDisplay.map(displayLabel)
          ?? presentationString("display.title", locale: locale),
        systemImage: "display"
      )
      .lineLimit(1)
      .truncationMode(.middle)
      .frame(maxWidth: 220, alignment: .leading)
    }
    .accessibilityLabel(Text(presentationString("display.title", locale: locale)))
    .accessibilityValue(
      Text(
        model.selectedDisplay.map(displayLabel)
          ?? presentationString("display.unavailable", locale: locale))
    )
    .disabled(model.isBusy || (model.topology?.displays.isEmpty ?? true))
    .help(
      model.selectedDisplay.map(displayLabel)
        ?? presentationString("display.title", locale: locale)
    )
  }

  private var canvasColumn: some View {
    ScrollViewReader { scrollProxy in
      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .firstTextBaseline) {
          Text(
            LayoutNamePresentation.displayName(
              for: model.layout, editedName: model.layoutName, locale: locale)
          )
          .font(.title2.weight(.semibold))
          .lineLimit(1)
          .truncationMode(.tail)
          Spacer()
          if model.isBusy { ProgressView().controlSize(.small) }
          if model.previewPlan != nil {
            Button {
              scrollProxy.scrollTo("plan-summary", anchor: .top)
            } label: {
              Label(presentationString("plan.review", locale: locale), systemImage: "eye")
            }
            .keyboardShortcut("p", modifiers: [.command])
            .buttonStyle(.borderedProminent)
            .disabled(model.isBusy)
          } else {
            Button {
              Task { await model.preparePreview() }
            } label: {
              Label(presentationString("plan.preview", locale: locale), systemImage: "eye")
            }
            .keyboardShortcut("p", modifiers: [.command])
            .disabled(model.isBusy || model.isPaused || model.selectedDisplay == nil)
          }

          Button {
            Task { await model.undo() }
          } label: {
            Label(
              presentationString("undo.window", locale: locale),
              systemImage: "arrow.uturn.backward")
          }
          .labelStyle(.iconOnly)
          .keyboardShortcut("z", modifiers: [.command, .option])
          .help(presentationString("undo.window", locale: locale))
          .accessibilityLabel(Text(presentationString("undo.window", locale: locale)))
          .disabled(!model.canUndoWindowOperation)
        }

        displayLayoutThumbnails

        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 14) {
            editableCanvas
              .accessibilityLabel(
                Text(presentationString("layout.canvas.accessibility", locale: locale)))

            if let previewPlan = model.previewPlan {
              PlanSummary(
                plan: previewPlan, windows: model.windows, regionTitle: regionTitle,
                isBusy: model.isBusy, isPaused: model.isPaused,
                isReviewAcknowledged: model.isPreviewReviewAcknowledged,
                onAcknowledgeReview: {
                  model.setPreviewReviewAcknowledged($0, for: previewPlan.id)
                },
                onChoose: { reference, regionID in
                  Task { await model.chooseCandidate(reference, for: regionID) }
                },
                onApply: { Task { await model.applyPreview() } }
              )
              .id("plan-summary")
            } else if let result = model.commitResult {
              CommitSummary(result: result, windows: model.windows)
            } else if let result = model.undoResult {
              UndoSummary(
                result: result, windows: model.windows,
                onChooseDisplay: { reference, displayID in
                  Task { await model.undo(onDisplay: displayID, for: reference) }
                },
                onChooseWindow: { reference, selected in
                  Task { await model.undo(usingWindow: selected, for: reference) }
                },
                onConfirmConflict: { reference in Task { await model.undo(confirming: reference) } }
              )
            } else {
              Label(
                presentationString("plan.preview.pending", locale: locale),
                systemImage: "info.circle"
              )
              .font(.caption)
              .foregroundStyle(.secondary)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(18)
    }
  }

  private var editableCanvas: some View {
    let bounds =
      model.selectedDisplay?.usableFrame
      ?? Rect2D(x: 0, y: 0, width: 1_440, height: 900)
    let regions = (try? LayoutResolver.resolve(model.layout, in: bounds)) ?? []
    let splits = (try? LayoutEditing.splitDescriptors(model.layout, in: bounds)) ?? []

    return GeometryReader { proxy in
      let scale = min(
        Double(proxy.size.width) / bounds.width, Double(proxy.size.height) / bounds.height)
      let canvasWidth = bounds.width * scale
      let canvasHeight = bounds.height * scale

      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(Color.primary.opacity(0.035))
        ForEach(regions, id: \.id) { region in
          regionTile(region, bounds: bounds, scale: scale)
        }
        ForEach(splits) { split in
          SplitDividerHandle(
            label: splitLabel(split), path: split.path, axis: split.axis, ratio: split.ratio,
            gap: split.gap * scale,
            dividerCoordinate: (split.dividerCoordinate
              - (split.axis == .horizontal ? bounds.minX : bounds.minY)) * scale,
            parentFrame: Rect2D(
              x: (split.frame.minX - bounds.minX) * scale,
              y: (split.frame.minY - bounds.minY) * scale,
              width: split.frame.width * scale, height: split.frame.height * scale),
            onChange: { path, value in model.updateSplitRatio(at: path, value: value) },
            onBegin: { model.setLayoutEditInteraction(true) },
            onEnd: { model.setLayoutEditInteraction(false) }
          )
          .accessibilityIdentifier("split-\(split.id)")
          .disabled(model.isBusy)
        }
      }
      .frame(width: CGFloat(canvasWidth), height: CGFloat(canvasHeight))
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder(Color.primary.opacity(0.13), lineWidth: 1)
      }
      .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
      .coordinateSpace(name: "layoutCanvas")
    }
    .frame(minHeight: 300, idealHeight: 410, maxHeight: 520)
  }

  private var displayLayoutThumbnails: some View {
    let displays = model.topology?.displays ?? []
    return VStack(alignment: .leading, spacing: 5) {
      Text(presentationString("display.layouts", locale: locale))
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
      ScrollView(.horizontal, showsIndicators: true) {
        HStack(spacing: 8) {
          ForEach(displays, id: \.id) { display in
            let isSelected = model.selectedDisplayID == display.id
            Button {
              model.selectDisplay(display.id)
            } label: {
              VStack(spacing: 4) {
                DisplayLayoutThumbnail(display: display, layout: model.layout)
                HStack(spacing: 4) {
                  if isSelected { Image(systemName: "checkmark.circle.fill") }
                  Text(WindowChoiceOptions.displaySafe(display.name))
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
                .font(.caption2)
                .frame(maxWidth: 88)
              }
              .padding(5)
              .background(
                isSelected ? Color.accentColor.opacity(0.1) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
              )
              .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                  .strokeBorder(
                    isSelected ? Color.accentColor : Color.primary.opacity(0.12),
                    lineWidth: isSelected ? 1.3 : 0.8)
              }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(displayLabel(display)))
            .accessibilityValue(
              Text(
                presentationString(
                  isSelected ? "display.selection.selected" : "display.selection.choose",
                  locale: locale))
            )
            .accessibilityIdentifier("display-thumbnail-\(display.id)")
            .disabled(model.isBusy)
          }
        }
        .padding(.vertical, 1)
      }
      .accessibilityLabel(Text(presentationString("display.layouts", locale: locale)))
    }
  }

  private func regionTile(_ region: ResolvedRegion, bounds: Rect2D, scale: Double) -> some View {
    let selected = region.id == model.selectedRegionID
    let previewEntry = model.previewPlan?.entries.first(where: { $0.regionID == region.id })
    let label = regionTitle(region.id)
    let tileFrame = region.frame
    let bindingTitle = model.currentBindings.first(where: { $0.regionID == region.id }).map {
      WindowChoiceOptions.displaySafe(
        $0.rule.bundleIdentifier ?? $0.rule.explicitReference?.bundleIdentifier
          ?? presentationString("inspector.windowBound", locale: locale))
    }
    return LayoutRegionTile(
      label: label, frame: tileFrame, isSelected: selected, bindingTitle: bindingTitle,
      status: previewEntry?.status,
      statusDescription: previewEntry.map { previewDescription($0.status) },
      onSelect: { model.selectedRegionID = region.id }
    )
    .frame(width: CGFloat(tileFrame.width * scale), height: CGFloat(tileFrame.height * scale))
    .position(
      x: CGFloat((tileFrame.minX + tileFrame.width / 2 - bounds.minX) * scale),
      y: CGFloat((tileFrame.minY + tileFrame.height / 2 - bounds.minY) * scale)
    )
    .disabled(model.isBusy)
  }

  private func regionTitle(_ id: RegionID) -> String {
    let key: String?
    switch id.rawValue {
    case "editor": key = "layout.region.title.editor"
    case "browser": key = "layout.region.title.browser"
    case "terminal": key = "layout.region.title.terminal"
    case "left": key = "layout.region.title.left"
    case "center": key = "layout.region.title.center"
    case "right": key = "layout.region.title.right"
    default: key = nil
    }
    return key.map { presentationString($0, locale: locale) } ?? id.rawValue
  }

  private var displayWorkspaceName: String {
    model.isUsingDefaultWorkspaceName
      ? presentationString("workspace.defaultName", locale: locale)
      : model.workspaceName
  }

  private func displayLabel(_ display: DisplaySnapshot) -> String {
    "\(WindowChoiceOptions.displaySafe(display.name)) · \(Int(display.usableFrame.width.rounded())) × \(Int(display.usableFrame.height.rounded()))"
  }

  private func windowTitle(_ window: WindowSnapshot) -> String {
    let title =
      window.title?.isEmpty == false
      ? window.title ?? window.reference.bundleIdentifier
      : window.reference.bundleIdentifier
    return
      "\(WindowChoiceOptions.displaySafe(title)) · \(WindowChoiceOptions.displaySafe(window.reference.bundleIdentifier)) · \(Int(window.frame.minX.rounded())), \(Int(window.frame.minY.rounded())) · \(Int(window.frame.width.rounded()))×\(Int(window.frame.height.rounded()))"
  }

  private func snapTitle(_ action: WindowSnapAction) -> String {
    presentationString(WindowSnapPresentation.titleKey(for: action), locale: locale)
  }

  private func isUserCancellation(_ error: Error) -> Bool {
    let cocoaError = error as NSError
    return cocoaError.domain == NSCocoaErrorDomain && cocoaError.code == NSUserCancelledError
  }

  private func modeTitle(_ mode: WindowManagementMode) -> String {
    presentationString("workspace.mode.\(mode.rawValue)", locale: locale)
  }

  private func modeDescription(_ mode: WindowManagementMode) -> String {
    presentationString("workspace.mode.description.\(mode.rawValue)", locale: locale)
  }

  private func exclusionMenuTitle(_ rule: WindowMatchRule, locale: Locale) -> String {
    let matchingName: String
    if let title = rule.titleEquals ?? rule.titleContains {
      matchingName = title
    } else if let role = rule.role {
      matchingName = presentationFormat(
        "workspace.exclusion.role", locale: locale, arguments: [role])
    } else {
      matchingName = presentationString("workspace.exclusion.allWindows", locale: locale)
    }
    return presentationFormat(
      "workspace.exclusion.option", locale: locale,
      arguments: [matchingName, rule.bundleIdentifier ?? ""])
  }

  private func splitLabel(_ split: LayoutSplitDescriptor) -> String {
    splitLabel(path: split.path, axis: split.axis)
  }

  private func splitLabel(path: [Bool], axis: SplitAxis) -> String {
    let orientation = presentationString(
      axis == .horizontal ? "layout.split.horizontal" : "layout.split.vertical",
      locale: locale)
    let location =
      path.isEmpty
      ? presentationString("layout.split.root", locale: locale)
      : path.map { branch in
        presentationString(
          branch ? "layout.split.branch.second" : "layout.split.branch.first", locale: locale)
      }.joined(separator: " → ")
    return presentationFormat(
      "layout.split.accessibility", locale: locale, arguments: [orientation, location])
  }

  private func previewSymbol(_ status: WindowOperationStatus) -> String {
    switch status {
    case .pending: return "arrow.right.circle"
    case .succeeded: return "checkmark.circle.fill"
    case .skipped: return "minus.circle"
    case .failed: return "exclamationmark.circle"
    case .needsSelection: return "questionmark.circle"
    }
  }

  private func previewDescription(_ status: WindowOperationStatus) -> String {
    let key: String
    switch status {
    case .pending: key = "plan.regionWillMove"
    case .succeeded: key = "plan.regionSucceeded"
    case .skipped: key = "plan.regionSkipped"
    case .failed: key = "plan.regionFailed"
    case .needsSelection: key = "plan.regionNeedsSelection"
    }
    return presentationString(key, locale: locale)
  }
}

private struct SnapTargetSnapshot {
  let reference: PaneSketchDomain.WindowRef
  let targetWindowLabel: String
  let displayID: String
  let displayFrame: Rect2D
  let displays: [DisplaySnapshot]
  let topologyVersion: UInt64
}

struct SnapSelectorPopover: View {
  @Environment(\.locale) private var locale
  @FocusState private var mapIsFocused: Bool
  @State private var machine: SnapSelectorMachine
  let displayID: String
  let displayFrame: Rect2D
  let displays: [DisplaySnapshot]
  let targetWindowLabel: String
  let title: String
  let instruction: String
  let confirmTitle: String
  let cancelTitle: String
  let actionTitle: (WindowSnapAction) -> String
  let onConfirm: (WindowSnapAction) -> Void
  let onCancel: () -> Void

  init(
    displayID: String, displayFrame: Rect2D, displays: [DisplaySnapshot],
    targetWindowLabel: String, title: String, instruction: String,
    confirmTitle: String,
    cancelTitle: String, actionTitle: @escaping (WindowSnapAction) -> String,
    onConfirm: @escaping (WindowSnapAction) -> Void, onCancel: @escaping () -> Void,
    initialAction: WindowSnapAction? = nil
  ) {
    self.displayID = displayID
    self.displayFrame = displayFrame
    self.displays = displays
    self.targetWindowLabel = targetWindowLabel
    self.title = title
    self.instruction = instruction
    self.confirmTitle = confirmTitle
    self.cancelTitle = cancelTitle
    self.actionTitle = actionTitle
    self.onConfirm = onConfirm
    self.onCancel = onCancel
    var initial = SnapSelectorMachine()
    try? initial.begin(
      displayID: displayID, bounds: displayFrame,
      pointer: Point2D(
        x: displayFrame.minX + displayFrame.width / 2,
        y: displayFrame.minY + displayFrame.height / 2))
    if let initialAction { initial.choose(initialAction) }
    _machine = State(initialValue: initial)
  }

  private var selectedAction: WindowSnapAction? {
    guard case .preview(_, _, _, let action) = machine.state else { return nil }
    return action
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title).font(.headline)
      Text(
        presentationFormat(
          "snap.selector.target", locale: locale, arguments: [targetWindowLabel])
      )
      .font(.caption)
      .lineLimit(2)
      .fixedSize(horizontal: false, vertical: true)
      Text(instruction)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Text(
        presentationFormat(
          "snap.selector.selectedDisplay", locale: locale,
          arguments: [selectedDisplayLabel])
      )
      .font(.caption2)
      .foregroundStyle(.secondary)
      if displays.count > 1 {
        VStack(alignment: .leading, spacing: 4) {
          Text(presentationString("snap.selector.displayArrangement", locale: locale))
            .font(.caption2)
            .foregroundStyle(.secondary)
          SnapDisplayArrangement(displays: displays, selectedDisplayID: displayID)
            .frame(height: 46)
        }
      }

      GeometryReader { proxy in
        let scale = min(
          (proxy.size.width - 12) / displayFrame.width,
          (proxy.size.height - 12) / displayFrame.height)
        let mapWidth = displayFrame.width * scale
        let mapHeight = displayFrame.height * scale

        ZStack(alignment: .topLeading) {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.primary.opacity(0.045))
          Path { path in
            for fraction in [1.0 / 3.0, 0.5, 2.0 / 3.0] {
              let x = CGFloat(mapWidth * fraction)
              let y = CGFloat(mapHeight * fraction)
              path.move(to: CGPoint(x: x, y: 0))
              path.addLine(to: CGPoint(x: x, y: CGFloat(mapHeight)))
              path.move(to: CGPoint(x: 0, y: y))
              path.addLine(to: CGPoint(x: CGFloat(mapWidth), y: y))
            }
          }
          .stroke(Color.primary.opacity(0.11), lineWidth: 1)
          if let selectedAction,
            let target = try? selectedAction.target(in: displayFrame)
          {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
              .fill(Color.accentColor.opacity(0.24))
              .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                  .strokeBorder(Color.accentColor, lineWidth: 2)
              }
              .overlay(alignment: .topLeading) {
                Text(actionTitle(selectedAction))
                  .font(.caption.weight(.semibold))
                  .lineLimit(1)
                  .minimumScaleFactor(0.8)
                  .padding(.horizontal, 7)
                  .padding(.vertical, 4)
                  .background(.regularMaterial, in: Capsule())
                  .padding(6)
              }
              .frame(width: target.width * scale, height: target.height * scale)
              .position(
                x: CGFloat((target.minX - displayFrame.minX + target.width / 2) * scale),
                y: CGFloat((target.minY - displayFrame.minY + target.height / 2) * scale))
          }
        }
        .frame(width: mapWidth, height: mapHeight)
        .overlay {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
          guard case .active(let location) = phase else { return }
          var next = machine
          do {
            try next.move(
              pointer: Point2D(
                x: displayFrame.minX + Double(location.x) / scale,
                y: displayFrame.minY + Double(location.y) / scale))
            machine = next
          } catch {
            return
          }
        }
        .onTapGesture(coordinateSpace: .local) { location in
          var next = machine
          do {
            try next.move(
              pointer: Point2D(
                x: displayFrame.minX + Double(location.x) / scale,
                y: displayFrame.minY + Double(location.y) / scale))
          } catch {
            return
          }
          guard let action = next.confirm() else { return }
          onConfirm(action)
        }
        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(
          Text(
            selectedAction.map(actionTitle)
              ?? presentationString("snap.selector.noSelection", locale: locale)))
      }
      .frame(height: 152)
      .focusable()
      .focused($mapIsFocused)
      .onMoveCommand { direction in
        var next = machine
        switch direction {
        case .up: next.moveSelection(.up)
        case .down: next.moveSelection(.down)
        case .left: next.moveSelection(.left)
        case .right: next.moveSelection(.right)
        @unknown default: return
        }
        machine = next
      }
      .onExitCommand(perform: cancel)

      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8
      ) {
        ForEach(WindowSnapAction.allCases, id: \.self) { action in
          Button {
            onConfirm(action)
          } label: {
            Text(actionTitle(action))
              .lineLimit(1)
              .minimumScaleFactor(0.8)
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .onHover { hovering in
            guard hovering else { return }
            var next = machine
            next.choose(action)
            machine = next
          }
          .accessibilityAddTraits(selectedAction == action ? .isSelected : [])
        }
      }

      HStack {
        Spacer()
        Button(cancelTitle, role: .cancel, action: cancel)
          .keyboardShortcut(.cancelAction)
        Button(confirmTitle) {
          guard let action = machine.confirm() else { return }
          onConfirm(action)
        }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(.borderedProminent)
        .disabled(selectedAction == nil)
      }
    }
    .padding(16)
    .background(.windowBackground)
    .accessibilityElement(children: .contain)
    .onAppear { mapIsFocused = true }
  }

  private func cancel() {
    machine.cancel()
    onCancel()
  }

  private var selectedDisplayLabel: String {
    guard let display = displays.first(where: { $0.id == displayID }) else { return displayID }
    return
      "\(WindowChoiceOptions.displaySafe(display.name)) · \(Int(display.usableFrame.width.rounded())) × \(Int(display.usableFrame.height.rounded()))"
  }
}

private struct SnapDisplayArrangement: View {
  @Environment(\.locale) private var locale
  let displays: [DisplaySnapshot]
  let selectedDisplayID: String

  private var validDisplays: [DisplaySnapshot] {
    displays.filter {
      $0.usableFrame.isFiniteAndValid && $0.usableFrame.width > 0 && $0.usableFrame.height > 0
    }
  }

  var body: some View {
    GeometryReader { proxy in
      let frames = validDisplays.map(\.usableFrame)
      let minX = frames.map(\.minX).min() ?? 0
      let minY = frames.map(\.minY).min() ?? 0
      let maxX = frames.map(\.maxX).max() ?? 1
      let maxY = frames.map(\.maxY).max() ?? 1
      let width = max(1, maxX - minX)
      let height = max(1, maxY - minY)
      let horizontalScale = Double(max(1, proxy.size.width - 12)) / width
      let verticalScale = Double(max(1, proxy.size.height - 4)) / height
      let scale = min(horizontalScale, verticalScale)

      ZStack(alignment: .topLeading) {
        ForEach(validDisplays) { display in
          let frame = display.usableFrame
          RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(
              display.id == selectedDisplayID
                ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06)
            )
            .overlay {
              RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(
                  display.id == selectedDisplayID ? Color.accentColor : Color.primary.opacity(0.22),
                  lineWidth: display.id == selectedDisplayID ? 1.5 : 1)
            }
            .overlay {
              Text(WindowChoiceOptions.displaySafe(display.name))
                .font(
                  .system(size: 9, weight: display.id == selectedDisplayID ? .semibold : .regular)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 2)
            }
            .frame(
              width: CGFloat(max(16, frame.width * scale)),
              height: CGFloat(max(14, frame.height * scale))
            )
            .position(
              x: CGFloat((frame.minX - minX + frame.width / 2) * scale),
              y: CGFloat((frame.minY - minY + frame.height / 2) * scale))
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        Text(presentationString("snap.selector.displayArrangement", locale: locale))
      )
      .accessibilityValue(Text(selectedDisplayID))
    }
  }
}

extension LayoutEditorView {
  fileprivate var inspector: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if model.authorization == .granted || !isPermissionPromptDismissed {
          GroupBox {
            VStack(alignment: .leading, spacing: 10) {
              if model.authorization == .granted {
                Label(
                  presentationString("permission.granted", locale: locale),
                  systemImage: "checkmark.shield.fill"
                )
                .foregroundStyle(.green)
              } else {
                Text(presentationString("permission.required", locale: locale))
                Text(presentationString("permission.enable.help", locale: locale))
                  .font(.caption)
                  .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                  Button {
                    Task { await model.requestPermission() }
                  } label: {
                    Label(
                      presentationString("permission.enable", locale: locale),
                      systemImage: "hand.raised")
                  }
                  .disabled(model.isBusy)
                  Button(presentationString("permission.checkAgain", locale: locale)) {
                    Task { await model.refreshPermission() }
                  }
                  .disabled(model.isBusy)
                  Button(presentationString("permission.later", locale: locale)) {
                    isPermissionPromptDismissed = true
                  }
                  .disabled(model.isBusy)
                }
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          } label: {
            Label(
              presentationString("permission.title", locale: locale),
              systemImage: "accessibility")
          }
        }

        if model.authorization != .granted {
          GroupBox {
            VStack(alignment: .leading, spacing: 10) {
              ExampleWindowLayoutPreview()
                .frame(height: 116)
              Text(presentationString("onboarding.example.help", locale: locale))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
              Button {
                showsExampleLayoutConfirmation = true
              } label: {
                Label(
                  presentationString("onboarding.example.use", locale: locale),
                  systemImage: "rectangle.split.2x1")
              }
              .disabled(model.isBusy)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          } label: {
            Label(
              presentationString("onboarding.example.title", locale: locale),
              systemImage: "rectangle.3.group")
          }
          .accessibilityIdentifier("onboarding-example-layout")
        }

        GroupBox {
          VStack(alignment: .leading, spacing: 12) {
            Text(regionTitle(model.selectedRegionID)).font(.headline)
            if let path = model.selectedSplitPath, let ratio = model.selectedSplitRatio {
              VStack(alignment: .leading, spacing: 6) {
                HStack {
                  Text(splitLabel(path: path, axis: model.selectedSplitAxis ?? .horizontal))
                  Spacer()
                  TextField(
                    presentationString("layout.ratio", locale: locale),
                    value: Binding(
                      get: { model.selectedSplitRatio ?? ratio },
                      set: { model.updateSplitRatio(at: path, value: $0) }),
                    format: .percent.precision(.fractionLength(0))
                  )
                  .labelsHidden()
                  .multilineTextAlignment(.trailing)
                  .frame(width: 72)
                  .accessibilityLabel(Text(presentationString("layout.ratio", locale: locale)))
                  .disabled(model.isBusy)
                }
                Slider(
                  value: Binding(
                    get: { model.selectedSplitRatio ?? ratio },
                    set: { model.updateSplitRatio(at: path, value: $0) }),
                  in: 0.15...0.85, step: 0.01
                ) { editing in
                  model.setLayoutEditInteraction(editing)
                }
                .accessibilityLabel(Text(presentationString("layout.ratio", locale: locale)))
                .disabled(model.isBusy)
                if let gap = model.selectedSplitGap {
                  HStack {
                    Text(presentationString("layout.gap", locale: locale))
                    Spacer()
                    Text("\(Int(gap.rounded())) pt")
                      .font(.caption.monospacedDigit())
                      .foregroundStyle(.secondary)
                  }
                  Slider(
                    value: Binding(
                      get: { model.selectedSplitGap ?? gap },
                      set: { model.updateSplitGap(at: path, value: $0) }),
                    in: 0...80, step: 1
                  ) { editing in
                    model.setLayoutEditInteraction(editing)
                  }
                  .accessibilityLabel(Text(presentationString("layout.gap", locale: locale)))
                  .disabled(model.isBusy)
                }
              }
            } else {
              Text(presentationString("layout.unavailable", locale: locale))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
              Menu {
                Button {
                  model.splitSelectedRegion(axis: .horizontal)
                } label: {
                  Label(
                    presentationString("layout.edit.splitHorizontal", locale: locale),
                    systemImage: "rectangle.split.2x1")
                }
                Button {
                  model.splitSelectedRegion(axis: .vertical)
                } label: {
                  Label(
                    presentationString("layout.edit.splitVertical", locale: locale),
                    systemImage: "rectangle.split.1x2")
                }
              } label: {
                Label(
                  presentationString("layout.edit.splitRegion", locale: locale),
                  systemImage: "square.split.2x2")
              }
              .disabled(model.isBusy)
              Button {
                model.mergeSelectedRegion()
              } label: {
                Label(
                  presentationString("layout.edit.merge", locale: locale),
                  systemImage: "rectangle.compress.vertical")
              }
              .labelStyle(.iconOnly)
              .help(presentationString("layout.edit.merge", locale: locale))
              .disabled(!model.canMergeSelectedRegion || model.isBusy)
            }

            HStack(spacing: 8) {
              Button {
                model.undoLayoutEdit()
              } label: {
                Label(
                  presentationString("layout.edit.undo", locale: locale),
                  systemImage: "arrow.uturn.backward")
              }
              .keyboardShortcut("z", modifiers: [.command])
              .labelStyle(.iconOnly)
              .help(presentationString("layout.edit.undo", locale: locale))
              .disabled(!model.canUndoLayoutEdit || model.isBusy)
              Button {
                model.redoLayoutEdit()
              } label: {
                Label(
                  presentationString("layout.edit.redo", locale: locale),
                  systemImage: "arrow.uturn.forward")
              }
              .keyboardShortcut("z", modifiers: [.command, .shift])
              .labelStyle(.iconOnly)
              .help(presentationString("layout.edit.redo", locale: locale))
              .disabled(!model.canRedoLayoutEdit || model.isBusy)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
          Label(
            presentationString("inspector.region", locale: locale), systemImage: "square.dashed")
        }
        .accessibilityIdentifier("layout-region-inspector")

        GroupBox {
          VStack(alignment: .leading, spacing: 8) {
            TextField(
              presentationString("layout.name", locale: locale),
              text: Binding(
                get: {
                  LayoutNamePresentation.displayName(
                    for: model.layout, editedName: model.layoutName, locale: locale)
                },
                set: { model.layoutName = $0 })
            )
            .disabled(model.isBusy)
            Button {
              Task { await model.saveLayout() }
            } label: {
              Label(
                presentationString("layout.action.save", locale: locale),
                systemImage: "square.and.arrow.down")
            }
            .disabled(
              model.isBusy
                || model.layoutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Text(presentationString("layout.save.hint", locale: locale))
              .font(.caption)
              .foregroundStyle(.secondary)
            HStack(spacing: 8) {
              Button {
                showsLayoutImporter = true
              } label: {
                Label(
                  presentationString("layout.action.import", locale: locale),
                  systemImage: "tray.and.arrow.down")
              }
              .disabled(model.isBusy)
              Button {
                Task {
                  guard let data = await model.exportLayoutData() else { return }
                  layoutExportDocument = LayoutTransferDocument(data: data)
                  showsLayoutExporter = true
                }
              } label: {
                Label(
                  presentationString("layout.action.export", locale: locale),
                  systemImage: "square.and.arrow.up")
              }
              .disabled(model.isBusy)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
          Label(presentationString("layout.title", locale: locale), systemImage: "square.grid.2x2")
        }

        GroupBox {
          VStack(alignment: .leading, spacing: 8) {
            TextField(
              presentationString("workspace.name", locale: locale),
              text: Binding(
                get: { displayWorkspaceName },
                set: { model.setWorkspaceName($0) })
            )
            .disabled(model.isBusy)
            Picker(
              presentationString("workspace.mode", locale: locale),
              selection: Binding(
                get: { model.workspaceMode },
                set: { model.workspaceMode = $0 })
            ) {
              ForEach(WindowManagementMode.allCases, id: \.self) { mode in
                Text(modeTitle(mode)).tag(mode)
              }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("workspace-management-mode")
            .accessibilityHint(Text(modeDescription(model.workspaceMode)))
            .disabled(model.isBusy)
            Toggle(
              presentationString("workspace.autoReflow", locale: locale),
              isOn: Binding(
                get: { model.automaticReflowEnabled },
                set: { model.automaticReflowEnabled = $0 })
            )
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("workspace-auto-reflow")
            .accessibilityValue(
              Text(autoReflowStatusText(model.automaticReflowSessionState, locale: locale))
            )
            .disabled(model.isBusy || model.workspaceMode == .floating)
            Label(
              autoReflowStatusText(model.automaticReflowSessionState, locale: locale),
              systemImage: autoReflowStateSymbol(model.automaticReflowSessionState)
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
            Text(modeDescription(model.workspaceMode))
              .font(.caption)
              .foregroundStyle(.secondary)
            DisclosureGroup(
              presentationString("workspace.autoReflow.details", locale: locale)
            ) {
              Text(presentationString("workspace.autoReflow.help", locale: locale))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption)
            Menu {
              if !model.exclusionRules.isEmpty {
                Section(presentationString("workspace.exclusion.active", locale: locale)) {
                  ForEach(model.exclusionRules, id: \.self) { rule in
                    Button {
                      model.removeWorkspaceExclusion(rule)
                    } label: {
                      Label(
                        exclusionMenuTitle(rule, locale: locale),
                        systemImage: "xmark.circle")
                    }
                    .accessibilityHint(
                      Text(
                        presentationString("workspace.exclusion.removeHint", locale: locale)))
                  }
                }
              }
              if !model.workspaceExclusionCandidates.isEmpty {
                Section(presentationString("workspace.exclusion.current", locale: locale)) {
                  ForEach(model.workspaceExclusionCandidates, id: \.self) { rule in
                    let isExcluded = model.exclusionRules.contains(rule)
                    Button {
                      model.toggleWorkspaceExclusion(rule)
                    } label: {
                      Label(
                        exclusionMenuTitle(rule, locale: locale),
                        systemImage: isExcluded ? "checkmark.circle.fill" : "circle")
                    }
                    .accessibilityValue(
                      Text(
                        presentationString(
                          isExcluded
                            ? "workspace.exclusion.selected"
                            : "workspace.exclusion.notSelected", locale: locale))
                    )
                    .accessibilityAddTraits(isExcluded ? .isSelected : [])
                    .accessibilityHint(
                      Text(
                        presentationString("workspace.exclusion.toggleHint", locale: locale)))
                  }
                }
              } else if model.exclusionRules.isEmpty {
                Text(presentationString("workspace.exclusion.noCurrentWindows", locale: locale))
              }
            } label: {
              Label(
                presentationFormat(
                  "workspace.exclusions", locale: locale,
                  arguments: [model.exclusionRules.count]),
                systemImage: "rectangle.slash")
            }
            .accessibilityIdentifier("workspace-exclusions")
            .disabled(
              model.isBusy
                || (model.exclusionRules.isEmpty && model.workspaceExclusionCandidates.isEmpty))
            Text(presentationString("workspace.exclusions.hint", locale: locale))
              .font(.caption2)
              .foregroundStyle(.secondary)
            HStack {
              Button {
                model.startNewWorkspace(
                  named: presentationFormat(
                    "workspace.newName", locale: locale, arguments: [model.workspaces.count + 1]))
              } label: {
                Label(presentationString("workspace.new", locale: locale), systemImage: "plus")
              }
              .disabled(model.isBusy)
              Button {
                Task { await model.saveWorkspace(named: displayWorkspaceName) }
              } label: {
                Label(
                  presentationString("workspace.save", locale: locale),
                  systemImage: "square.and.arrow.down")
              }
              .disabled(
                model.isBusy || model.selectedDisplay == nil
                  || displayWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if model.workspaces.isEmpty {
              Text(presentationString("workspace.none", locale: locale))
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
              Menu {
                ForEach(model.workspaces, id: \.id) { workspace in
                  Button {
                    Task { await model.applyWorkspace(workspace) }
                  } label: {
                    Label(workspace.name, systemImage: "rectangle.stack")
                  }
                  .disabled(model.isBusy)
                }
              } label: {
                Label(
                  presentationString("workspace.restore", locale: locale),
                  systemImage: "arrow.uturn.forward")
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
          Label(
            presentationString("workspace.title", locale: locale), systemImage: "rectangle.stack")
        }

        GroupBox {
          VStack(alignment: .leading, spacing: 8) {
            Text(presentationString("inspector.windowBinding", locale: locale))
              .font(.subheadline.weight(.medium))
            if let binding = model.currentBindings.first(where: {
              $0.regionID == model.selectedRegionID
            }) {
              if let reference = model.selectedWindowReference,
                let selected = model.windows.first(where: { $0.reference == reference })
              {
                Text(windowTitle(selected))
                  .font(.caption)
                  .lineLimit(2)
                  .textSelection(.enabled)
              } else if let reference = model.selectedWindowReference {
                Label(
                  presentationString("inspector.windowUnavailable", locale: locale),
                  systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                Text(reference.bundleIdentifier)
                  .font(.caption2)
                  .textSelection(.enabled)
              } else {
                let ruleSummary =
                  binding.rule.bundleIdentifier
                  ?? binding.rule.titleEquals
                  ?? binding.rule.titleContains
                  ?? presentationString("inspector.ruleBound", locale: locale)
                Text(WindowChoiceOptions.displaySafe(ruleSummary))
                  .font(.caption)
                  .lineLimit(2)
                  .textSelection(.enabled)
              }
              Button {
                model.unbind(model.selectedRegionID)
              } label: {
                Label(
                  presentationString("inspector.removeBinding", locale: locale),
                  systemImage: "xmark.circle")
              }
              .disabled(model.isBusy)
              Menu {
                ForEach(model.layout.regionIDs.filter { $0 != model.selectedRegionID }, id: \.self)
                {
                  regionID in
                  Button {
                    _ = model.reassignBinding(from: model.selectedRegionID, to: regionID)
                  } label: {
                    let action = RegionBindingPresentation.action(
                      for: regionID, among: model.currentBindings)
                    let destinationIsBound = action == .swap
                    let actionKey =
                      destinationIsBound
                      ? "inspector.binding.swapWith" : "inspector.binding.moveTo"
                    Label(
                      presentationFormat(
                        actionKey,
                        locale: locale, arguments: [regionTitle(regionID)]),
                      systemImage: destinationIsBound ? "arrow.left.arrow.right" : "arrow.right")
                  }
                }
              } label: {
                Label(
                  presentationString("inspector.moveOrSwapBinding", locale: locale),
                  systemImage: "arrow.left.arrow.right")
              }
              .disabled(model.isBusy)
            } else {
              Text(presentationString("inspector.windowUnbound", locale: locale))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Menu {
              let assigned = Set(model.currentBindings.compactMap(\.rule.explicitReference))
              let selectedReference = model.selectedWindowReference
              let candidates = model.windows.filter { window in
                window.isStandardWindow && window.isVisible
                  && (window.reference == selectedReference || !assigned.contains(window.reference))
              }
              if candidates.isEmpty {
                Text(presentationString("window.none", locale: locale))
              } else {
                ForEach(candidates, id: \.reference) { window in
                  Button {
                    model.bind(window, to: model.selectedRegionID)
                  } label: {
                    Text(windowTitle(window))
                  }
                }
              }
            } label: {
              Label(
                presentationString("inspector.chooseWindow", locale: locale),
                systemImage: "macwindow.on.rectangle")
            }
            .disabled(model.isBusy)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
          Label(
            presentationString("inspector.windowBinding", locale: locale),
            systemImage: "cursorarrow.rays")
        }

      }
      .padding(16)
      .groupBoxStyle(InspectorSectionGroupBoxStyle())
    }
    .accessibilityLabel(Text(presentationString("inspector.accessibility", locale: locale)))
  }

  fileprivate var statusBar: some View {
    HStack(spacing: 8) {
      let isError =
        model.statusKey.hasSuffix("Error")
        || model.statusKey == "status.configurationError"
        || model.statusKey == "status.windowDiscoveryError"
        || model.statusKey == "status.layoutEditError"
        || model.statusKey == "status.workspaceTopologyChanged"
        || model.statusKey == "status.workspaceTopologyAmbiguous"
        || model.statusKey == "status.workspaceDisplayMissing"
        || model.statusKey == "status.workspaceNoDisplays"
      Image(systemName: isError ? "exclamationmark.circle" : "circle.fill")
        .font(.system(size: 8))
        .foregroundStyle(isError ? Color.orange : Color.secondary)
        .accessibilityHidden(true)
      Text(presentationString(model.statusKey, locale: locale))
        .font(.caption)
      if !model.statusDetail.isEmpty {
        Text(
          model.statusKey == "status.snapSkipped"
            ? WindowChoiceOptions.operationReasonDescription(model.statusDetail, locale: locale)
            : model.statusDetail
        )
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
      }
      if model.ambiguousWindowReferenceCount > 0 {
        Label(
          presentationFormat(
            "status.ambiguousWindowReferences", locale: locale,
            arguments: [model.ambiguousWindowReferenceCount]),
          systemImage: "exclamationmark.triangle"
        )
        .font(.caption)
        .foregroundStyle(.orange)
      }
      if model.pendingWorkspaceRecovery != nil, model.selectedDisplay != nil {
        Button {
          Task { _ = await model.previewPendingWorkspaceOnSelectedDisplay() }
        } label: {
          Text(presentationString("workspace.recovery.previewHere", locale: locale))
        }
        .buttonStyle(.bordered)
        .disabled(model.selectedDisplay == nil || model.isBusy)
        .help(presentationString("workspace.recovery.previewHere.help", locale: locale))
      }
      Spacer()
      if model.isPaused {
        Label(presentationString("menu.paused", locale: locale), systemImage: "pause.fill")
          .font(.caption)
      } else {
        Label(
          presentationString("workspace.mode.\(model.workspaceMode.rawValue)", locale: locale),
          systemImage: "rectangle.split.2x1"
        )
        .font(.caption)
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 8)
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.updatesFrequently)
  }
}

private struct LayoutRegionTile: View {
  @Environment(\.locale) private var locale
  let label: String
  let frame: Rect2D
  let isSelected: Bool
  let bindingTitle: String?
  let status: WindowOperationStatus?
  let statusDescription: String?
  let onSelect: () -> Void

  var body: some View {
    Button(action: onSelect) {
      VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .top) {
          Text(label).font(.headline).lineLimit(2)
          Spacer(minLength: 4)
          if isSelected { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
          if let status {
            Image(systemName: symbol(for: status))
              .accessibilityLabel(statusDescription ?? "")
          }
        }
        Text(
          presentationFormat(
            "layout.region.dimensions", locale: locale,
            arguments: [Int(frame.width.rounded()), Int(frame.height.rounded())])
        )
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        if let bindingTitle {
          Text(bindingTitle)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        } else {
          Text(presentationString("inspector.windowUnbound", locale: locale))
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .padding(12)
      .background(
        isSelected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.025),
        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(
            isSelected ? Color.accentColor : Color.primary.opacity(0.16),
            style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: isSelected ? [] : [5, 4]))
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private func symbol(for status: WindowOperationStatus) -> String {
    switch status {
    case .pending: return "arrow.right.circle"
    case .succeeded: return "checkmark.circle.fill"
    case .skipped: return "minus.circle"
    case .failed: return "exclamationmark.circle"
    case .needsSelection: return "questionmark.circle"
    }
  }
}

private struct PlanSummary: View {
  @Environment(\.locale) private var locale
  let plan: WindowPlan
  let windows: [WindowSnapshot]
  let regionTitle: (RegionID) -> String
  let isBusy: Bool
  let isPaused: Bool
  let isReviewAcknowledged: Bool
  let onAcknowledgeReview: @MainActor @Sendable (Bool) -> Void
  let onChoose: (PaneSketchDomain.WindowRef, RegionID) -> Void
  let onApply: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(presentationString("plan.impact", locale: locale)).font(.subheadline.weight(.semibold))
      ForEach(plan.entries, id: \.regionID) { entry in
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: icon(for: entry.status))
            .foregroundStyle(color(for: entry.status))
            .frame(width: 14)
          VStack(alignment: .leading, spacing: 4) {
            Text(regionTitle(entry.regionID))
              .font(.caption.weight(.medium))
            Text(detail(for: entry))
              .font(.caption2)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            if let reference = entry.reference {
              Text(WindowChoiceOptions.displayLabel(for: reference, among: windows))
                .font(.caption2)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let originalFrame = entry.originalFrame {
              Text(
                presentationFormat(
                  "plan.windowFromTo", locale: locale,
                  arguments: [
                    WindowChoiceOptions.frameDescription(originalFrame),
                    WindowChoiceOptions.frameDescription(entry.targetFrame),
                  ])
              )
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            }
            if let reason = WindowChoiceOptions.planReasonDescription(
              entry.reasonCode, locale: locale)
            {
              Text(reason)
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            if entry.status == .needsSelection {
              let selectable = WindowChoiceOptions.selectable(
                candidates: entry.candidates, among: windows)
              ForEach(selectable) { option in
                Button(option.label) { onChoose(option.reference, entry.regionID) }
                  .font(.caption)
                  .buttonStyle(.link)
                  .disabled(isBusy)
              }
              if selectable.count < entry.candidates.count {
                Text(presentationString("plan.indistinguishableWindows", locale: locale))
                  .font(.caption2)
                  .foregroundStyle(.secondary)
              }
            }
          }
        }
      }
      if !plan.unassignedWindows.isEmpty {
        Text(presentationString("plan.leftInPlace", locale: locale))
          .font(.caption.weight(.medium))
          .padding(.top, 2)
        ForEach(plan.unassignedWindows) { notice in
          HStack(alignment: .top, spacing: 8) {
            Image(
              systemName: notice.reasonCode == "workspace-excluded"
                ? "hand.raised" : "rectangle.slash"
            )
            .foregroundStyle(.secondary)
            .frame(width: 14)
            VStack(alignment: .leading, spacing: 3) {
              Text(WindowChoiceOptions.displayLabel(for: notice.reference, among: windows))
                .font(.caption2)
              Text(
                WindowChoiceOptions.planReasonDescription(notice.reasonCode, locale: locale) ?? ""
              )
              .font(.caption2)
              .foregroundStyle(.secondary)
            }
          }
        }
      }
      Text(presentationString("plan.preview.noWrite", locale: locale))
        .font(.caption2)
        .foregroundStyle(.secondary)
      Toggle(
        isOn: Binding(
          get: { isReviewAcknowledged },
          set: onAcknowledgeReview)
      ) {
        Text(presentationString("plan.reviewAcknowledgement", locale: locale))
      }
      .toggleStyle(.checkbox)
      .accessibilityIdentifier("plan-review-acknowledgement")
      Button(action: onApply) {
        Label(presentationString("plan.apply", locale: locale), systemImage: "checkmark")
      }
      .buttonStyle(.borderedProminent)
      .keyboardShortcut(.return, modifiers: [.command])
      .disabled(isBusy || isPaused || !isReviewAcknowledged)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(presentationString("plan.impact", locale: locale)))
    .id(plan.id)
  }

  private func detail(for entry: WindowPlanEntry) -> String {
    switch entry.status {
    case .pending: return presentationString("plan.itemReady", locale: locale)
    case .skipped: return presentationString("plan.itemSkipped", locale: locale)
    case .succeeded: return presentationString("plan.itemSucceeded", locale: locale)
    case .failed: return presentationString("plan.itemFailed", locale: locale)
    case .needsSelection: return presentationString("plan.itemChoose", locale: locale)
    }
  }

  private func icon(for status: WindowOperationStatus) -> String {
    switch status {
    case .pending: return "arrow.right.circle"
    case .succeeded: return "checkmark.circle"
    case .skipped: return "minus.circle"
    case .failed: return "exclamationmark.circle"
    case .needsSelection: return "questionmark.circle"
    }
  }

  private func color(for status: WindowOperationStatus) -> Color {
    switch status {
    case .pending: return .accentColor
    case .succeeded: return .green
    case .skipped: return .secondary
    case .failed: return .red
    case .needsSelection: return .orange
    }
  }
}

private struct CommitSummary: View {
  @Environment(\.locale) private var locale
  let result: CommitResult
  let windows: [WindowSnapshot]

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(presentationString("plan.results", locale: locale)).font(.subheadline.weight(.semibold))
      ForEach(Array(result.items.enumerated()), id: \.offset) { _, item in
        Text(description(item))
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func description(_ item: CommitItemResult) -> String {
    switch item {
    case .succeeded(let reference, _):
      return presentationFormat(
        "result.windowMoved", locale: locale, arguments: [label(reference)])
    case .skipped(_, let reason):
      return presentationFormat(
        "result.skipped", locale: locale,
        arguments: [WindowChoiceOptions.operationReasonDescription(reason, locale: locale)])
    case .failed(_, let reason, _):
      return presentationFormat(
        "result.failed", locale: locale,
        arguments: [WindowChoiceOptions.operationReasonDescription(reason, locale: locale)])
    case .needsSelection(_, _): return presentationString("result.needsSelection", locale: locale)
    }
  }

  private func label(_ reference: PaneSketchDomain.WindowRef) -> String {
    windows.first(where: { $0.reference == reference }).flatMap { $0.title }
      .map(WindowChoiceOptions.displaySafe)
      ?? WindowChoiceOptions.displaySafe(reference.bundleIdentifier)
  }
}

private struct UndoSummary: View {
  @Environment(\.locale) private var locale
  let result: UndoResult
  let windows: [WindowSnapshot]
  let onChooseDisplay: (PaneSketchDomain.WindowRef, String) -> Void
  let onChooseWindow: (PaneSketchDomain.WindowRef, PaneSketchDomain.WindowRef) -> Void
  let onConfirmConflict: (PaneSketchDomain.WindowRef) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(presentationString("undo.results", locale: locale)).font(.subheadline.weight(.semibold))
      ForEach(Array(result.items.enumerated()), id: \.offset) { _, item in
        switch item {
        case .restored:
          Label {
            Text(presentationString("undo.restored", locale: locale))
          } icon: {
            Image(systemName: "checkmark.circle")
          }
          .font(.caption)
          .foregroundStyle(.green)
        case .notApplied:
          Label {
            Text(presentationString("undo.notApplied", locale: locale))
          } icon: {
            Image(systemName: "minus.circle")
          }
          .font(.caption)
          .foregroundStyle(.secondary)
        case .conflict(let reference, let current):
          let identity =
            windows.first(where: { $0.reference == reference })
            .map(candidateLabel) ?? reference.bundleIdentifier
          VStack(alignment: .leading, spacing: 4) {
            Label {
              Text(presentationString("undo.conflict", locale: locale))
            } icon: {
              Image(systemName: "exclamationmark.triangle")
            }
            .font(.caption)
            .foregroundStyle(.orange)
            Text(identity)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            Text(
              "\(Int(current.minX)), \(Int(current.minY)) · \(Int(current.width))×\(Int(current.height))"
            )
            .font(.caption2.monospacedDigit())
            Button {
              onConfirmConflict(reference)
            } label: {
              Text(
                presentationFormat(
                  "undo.confirmConflictFor", locale: locale, arguments: [identity]))
            }
            .font(.caption)
            .buttonStyle(.link)
          }
        case .needsDisplaySelection(let reference, _, let candidates):
          VStack(alignment: .leading, spacing: 4) {
            Label {
              Text(presentationString("undo.displayMissing", locale: locale))
            } icon: {
              Image(systemName: "display.trianglebadge.exclamationmark")
            }
            .font(.caption)
            .foregroundStyle(.orange)
            ForEach(candidates) { display in
              Button {
                onChooseDisplay(reference, display.id)
              } label: {
                Text(
                  presentationFormat(
                    "undo.restoreOnDisplay", locale: locale,
                    arguments: [WindowChoiceOptions.displaySafe(display.name)]))
              }
              .font(.caption)
              .buttonStyle(.link)
            }
          }
        case .needsWindowSelection(_, let reference, let candidates):
          let candidateLabels = candidates.map(candidateLabel)
          let labelCounts = Dictionary(grouping: candidateLabels, by: \.self).mapValues(\.count)
          let selectable = candidates.filter {
            labelCounts[candidateLabel($0), default: 0] == 1
          }
          VStack(alignment: .leading, spacing: 4) {
            Label {
              Text(presentationString("undo.windowSelection", locale: locale))
            } icon: {
              Image(systemName: "questionmark.circle")
            }
            .font(.caption)
            .foregroundStyle(.orange)
            ForEach(selectable, id: \.reference) { candidate in
              Button {
                onChooseWindow(reference, candidate.reference)
              } label: {
                Text(candidateLabel(candidate))
              }
              .font(.caption)
              .buttonStyle(.link)
            }
            if selectable.count < candidates.count {
              Text(presentationString("undo.indistinguishableWindows", locale: locale))
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
          }
        case .failed:
          Label {
            Text(presentationString("undo.failed", locale: locale))
          } icon: {
            Image(systemName: "xmark.circle")
          }
          .font(.caption)
          .foregroundStyle(.red)
        }
      }
    }
  }

  private func candidateLabel(_ candidate: WindowSnapshot) -> String {
    let title =
      candidate.title?.isEmpty == false
      ? candidate.title ?? candidate.reference.bundleIdentifier
      : candidate.reference.bundleIdentifier
    return
      "\(WindowChoiceOptions.displaySafe(title)) · \(WindowChoiceOptions.displaySafe(candidate.reference.bundleIdentifier)) · \(Int(candidate.frame.minX.rounded())), \(Int(candidate.frame.minY.rounded())) · \(Int(candidate.frame.width.rounded()))×\(Int(candidate.frame.height.rounded()))"
  }
}
