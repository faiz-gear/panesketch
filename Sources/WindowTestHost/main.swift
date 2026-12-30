import AppKit
import Foundation
import PaneSketchE2EHarness

@MainActor
final class TestHostDelegate: NSObject, NSApplicationDelegate {
  private let runID: String
  private let nonce: String
  private var windows: [String: NSWindow] = [:]

  init(runID: String, nonce: String) {
    self.runID = runID
    self.nonce = nonce
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    Task.detached(priority: .userInitiated) { [weak self] in
      var buffered = Data()
      do {
        while true {
          let chunk = try FileHandle.standardInput.read(upToCount: 1_024) ?? Data()
          guard !chunk.isEmpty else { break }
          buffered.append(chunk)
          while let newline = buffered.firstIndex(of: 0x0a) {
            let line = Data(buffered[..<newline])
            buffered.removeSubrange(...newline)
            guard line.count <= HostControlProtocol.maximumMessageBytes else {
              await self?.writeDiagnostic("discarded oversized command")
              continue
            }
            await self?.handle(line)
          }
          if buffered.count > HostControlProtocol.maximumMessageBytes {
            buffered.removeAll(keepingCapacity: true)
            await self?.writeDiagnostic("discarded unterminated oversized command")
          }
        }
      } catch {
        await self?.writeDiagnostic("command input failed")
      }
      await MainActor.run { NSApp.terminate(nil) }
    }
  }

  private func handle(_ data: Data) async {
    let command: HostCommandEnvelope
    do { command = try HostControlProtocol.decodeCommand(data) } catch {
      writeDiagnostic("discarded invalid command")
      return
    }
    guard command.runID == runID, command.nonce == nonce else {
      writeDiagnostic("discarded command with invalid run binding")
      return
    }

    switch command.operation {
    case .createWindow:
      guard let fixtureID = command.fixtureID, let width = command.width,
        let height = command.height, let minimumWidth = command.minimumWidth,
        let minimumHeight = command.minimumHeight
      else { return }
      guard windows[fixtureID] == nil,
        windows.count < HostControlProtocol.maximumFixtureCount
      else {
        writeReply(command, status: .rejected, fixtureID: fixtureID)
        return
      }
      let offset = CGFloat(windows.count * 36)
      let window = NSWindow(
        contentRect: NSRect(
          x: CGFloat(120) + offset, y: CGFloat(160) + offset,
          width: CGFloat(width), height: CGFloat(height)),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered,
        defer: false)
      window.title = "PaneSketch E2E Fixture"
      window.identifier = NSUserInterfaceItemIdentifier("panesketch-e2e-\(fixtureID)")
      window.minSize = NSSize(width: minimumWidth, height: minimumHeight)
      window.contentView = NSView(frame: window.contentRect(forFrameRect: window.frame))
      window.isReleasedWhenClosed = false
      windows[fixtureID] = window
      window.makeKeyAndOrderFront(nil)
      if let delay = command.responseDelayMilliseconds, delay > 0 {
        try? await Task.sleep(for: .milliseconds(delay))
      }
      writeReply(command, status: .accepted, fixtureID: fixtureID)
    case .closeWindow:
      guard let fixtureID = command.fixtureID, let window = windows.removeValue(forKey: fixtureID)
      else {
        writeReply(command, status: .rejected, fixtureID: command.fixtureID)
        return
      }
      window.close()
      writeReply(command, status: .closed, fixtureID: fixtureID)
    case .ping:
      writeReply(command, status: .ready, fixtureID: nil)
    case .shutdown:
      for window in windows.values { window.close() }
      windows.removeAll()
      writeReply(command, status: .shuttingDown, fixtureID: nil)
      Task { @MainActor in NSApp.terminate(nil) }
    }
  }

  private func writeReply(
    _ command: HostCommandEnvelope, status: HostReplyStatus, fixtureID: String?
  ) {
    let reply = HostReplyEnvelope(
      runID: runID, nonce: nonce, commandID: command.commandID, status: status,
      hostPID: ProcessInfo.processInfo.processIdentifier, fixtureID: fixtureID)
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
      var data = try encoder.encode(reply)
      data.append(0x0a)
      try FileHandle.standardOutput.write(contentsOf: data)
    } catch {
      writeDiagnostic("failed to write host reply")
    }
  }

  private func writeDiagnostic(_ message: String) {
    guard let data = ("PaneSketchWindowTestHost: \(message)\n").data(using: .utf8) else { return }
    try? FileHandle.standardError.write(contentsOf: data)
  }
}

guard let hostArguments = HostControlProtocol.launchIdentity(from: CommandLine.arguments) else {
  FileHandle.standardError.write(
    Data(
      "PaneSketchWindowTestHost requires valid harness bootstrap arguments.\n".utf8))
  exit(64)
}

let application = NSApplication.shared
let delegate = TestHostDelegate(runID: hostArguments.runID, nonce: hostArguments.nonce)
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
