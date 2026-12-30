import AppKit
import PaneSketchApplication
import PaneSketchDomain
import PaneSketchInfrastructure
import PaneSketchPresentation
import PaneSketchUpdateInfrastructure
import SwiftUI

@MainActor
@main
struct PaneSketchApp: App {
  @StateObject private var model: LayoutEditorModel
  private let snapDragPresenter: SnapDragPanelPresenter

  init() {
    let configuration = PaneSketchAppConfiguration.makeStore()
    let catalog = LayoutWorkspaceUseCases(store: configuration)
    let accessibility = MacAccessibilityWindowAccess()
    let displays = MacDisplayTopologyProvider()
    let displayChanges = MacDisplayParameterNotifier()
    let windowChanges = MacAccessibilityWindowChangeNotifier()
    let pointerEvents = MacGlobalPointerEventMonitor()
    let softwareUpdates = SoftwareUpdateSettingsFactory.make(
      feedURL: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
      publicEDKey: Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)
    let commands = WindowCommandService(
      windows: accessibility, displays: displays, configuration: configuration,
      mutationLock: configuration)
    let snapDragSession = SnapDragSessionCoordinator(
      clock: SystemMonotonicClock(),
      windows: accessibility, displays: displays, pointerEvents: pointerEvents)
    _model = StateObject(
      wrappedValue: LayoutEditorModel(
        commands: commands,
        windowAccess: accessibility,
        displays: displays,
        catalog: catalog,
        permission: accessibility,
        softwareUpdates: softwareUpdates,
        layoutTransferFiles: SafeLayoutTransferFileReader(),
        displayChanges: displayChanges,
        windowChanges: windowChanges,
        pointerEvents: pointerEvents,
        snapDragSessionCoordinator: snapDragSession))
    snapDragPresenter = SnapDragPanelPresenter(model: _model.wrappedValue)
  }

  var body: some Scene {
    WindowGroup("PaneSketch", id: "main-editor") {
      LayoutEditorView(model: model)
        .task {
          snapDragPresenter.start()
          await model.startup()
        }
    }
    .defaultSize(width: 1_040, height: 700)

    MenuBarExtra("PaneSketch", systemImage: "rectangle.split.2x1") {
      MenuBarContent(model: model)
    }
    .menuBarExtraStyle(.menu)

    Settings {
      PaneSketchSettingsView(model: model)
    }
    .defaultSize(width: 540, height: 540)
  }
}

@MainActor
private struct MenuBarContent: View {
  @ObservedObject var model: LayoutEditorModel
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    Button {
      model.togglePaused()
    } label: {
      Label(
        title: {
          Text(LocalizedStringKey(model.isPaused ? "menu.resume" : "menu.pause"), bundle: .module)
        },
        icon: { Image(systemName: model.isPaused ? "play.fill" : "pause.fill") })
    }
    .help(
      Text(
        LocalizedStringKey(
          PauseControlPresentation.helpKey(isPaused: model.isPaused, isBusy: model.isBusy)),
        bundle: .module)
    )
    .keyboardShortcut("p", modifiers: [.command, .shift])
    .disabled(model.isBusy)
    Button {
      Task { await model.undo() }
    } label: {
      Label {
        Text("menu.undoWindow", bundle: .module)
      } icon: {
        Image(systemName: "arrow.uturn.backward")
      }
    }
    .keyboardShortcut("z", modifiers: [.command, .option])
    .disabled(!model.canUndoWindowOperation)
    Divider()
    Text(menuContextLabel)
      .lineLimit(1)
    if model.isPaused {
      Text("menu.paused", bundle: .module)
    }
    Menu {
      if model.workspaces.isEmpty {
        Text("menu.noWorkspaces", bundle: .module)
      } else {
        ForEach(model.workspaces, id: \.id) { workspace in
          Button {
            Task { await model.applyWorkspace(workspace) }
          } label: {
            if model.selectedWorkspaceID == workspace.id {
              Label(workspace.name, systemImage: "checkmark")
            } else {
              Text(workspace.name)
            }
          }
          .disabled(model.isBusy)
        }
      }
    } label: {
      Label("menu.workspaces", systemImage: "rectangle.stack")
    }
    Button {
      openWindow(id: "main-editor")
    } label: {
      Label {
        Text("menu.openEditor", bundle: .module)
      } icon: {
        Image(systemName: "rectangle.split.2x1")
      }
    }
    .keyboardShortcut("o", modifiers: [.command])
    Button {
      openSettings()
    } label: {
      Label(String(localized: "menu.settings", bundle: .module), systemImage: "gearshape")
    }
    Divider()
    Button(role: .destructive) {
      NSApp.terminate(nil)
    } label: {
      Label {
        Text("menu.quit", bundle: .module)
      } icon: {
        Image(systemName: "power")
      }
    }
    .keyboardShortcut("q", modifiers: [.command])
  }

  private var menuModeName: String {
    switch model.workspaceMode {
    case .floating: return String(localized: "menu.modeFloating", bundle: .module)
    case .tiling: return String(localized: "menu.modeTiling", bundle: .module)
    case .hybrid: return String(localized: "menu.modeHybrid", bundle: .module)
    }
  }

  private var menuContextLabel: String {
    let screenName =
      model.selectedDisplay?.name ?? String(localized: "menu.screenUnavailable", bundle: .module)
    return String(
      format: String(localized: "menu.context", bundle: .module), locale: .current,
      arguments: [screenName, menuModeName])
  }
}
