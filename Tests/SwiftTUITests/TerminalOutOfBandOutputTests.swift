import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime

#if canImport(Dispatch)
  import Dispatch
#endif

/// `TerminalOutOfBandOutput` routes app-written control bytes through the
/// presenting host's writer so they never land inside a frame.
///
/// Routing is checked on a private registry, and the host wiring by
/// membership in the shared one, so suites that enable raw mode on other
/// hosts in parallel cannot disturb these tests.
@MainActor
@Suite
struct TerminalOutOfBandOutputTests {
  @Test("Output goes to the most recently registered writer, then back to the one before it")
  func routesToMostRecentWriter() {
    let registry = TerminalOutOfBandWriterRegistry()
    let first = OutOfBandRecordingController()
    let second = OutOfBandRecordingController()
    let firstWriter = TerminalPresentationWriter(controller: first, outputFileDescriptor: 1)
    let secondWriter = TerminalPresentationWriter(controller: second, outputFileDescriptor: 1)

    #expect(!registry.submit("<none>"))

    registry.register(firstWriter)
    registry.register(secondWriter)
    #expect(registry.submit("<a>"))
    secondWriter.drain()
    #expect(second.writes == ["<a>"])
    #expect(first.writes.isEmpty)

    registry.unregister(secondWriter)
    #expect(registry.submit("<b>"))
    firstWriter.drain()
    #expect(first.writes == ["<b>"])

    registry.unregister(firstWriter)
    #expect(!registry.submit("<c>"))
    #expect(first.writes == ["<b>"])
    #expect(second.writes == ["<a>"])
  }

  @Test("Re-registering a writer makes it the target again without duplicating it")
  func reregisterMovesWriterToTop() {
    let registry = TerminalOutOfBandWriterRegistry()
    let first = OutOfBandRecordingController()
    let second = OutOfBandRecordingController()
    let firstWriter = TerminalPresentationWriter(controller: first, outputFileDescriptor: 1)
    let secondWriter = TerminalPresentationWriter(controller: second, outputFileDescriptor: 1)

    registry.register(firstWriter)
    registry.register(secondWriter)
    registry.register(firstWriter)
    #expect(registry.submit("<a>"))
    firstWriter.drain()
    #expect(first.writes == ["<a>"])

    registry.unregister(firstWriter)
    #expect(registry.submit("<b>"))
    secondWriter.drain()
    #expect(second.writes == ["<b>"])
    #expect(!registry.contains(firstWriter))
  }

  @Test("Output follows the frame written ahead of it in the same write")
  func outputFollowsPendingFrame() {
    let registry = TerminalOutOfBandWriterRegistry()
    let controller = OutOfBandRecordingController()
    let writer = TerminalPresentationWriter(controller: controller, outputFileDescriptor: 1)
    registry.register(writer)

    controller.blockWrites()
    writer.submit(.init(sequence: 1, output: "one", frameOrdinal: 1, submittedAt: .now()))
    controller.waitUntilBlocked()
    writer.submit(.init(sequence: 2, output: "two", frameOrdinal: 2, submittedAt: .now()))
    #expect(registry.submit("<osc>"))
    controller.releaseWrites()
    writer.drain()

    #expect(controller.writes == ["one", "two<osc>"])
  }

  @Test("A writer with an unconsumed write failure refuses output")
  func refusesAfterWriteFailure() throws {
    let registry = TerminalOutOfBandWriterRegistry()
    let controller = OutOfBandRecordingController()
    let writer = TerminalPresentationWriter(controller: controller, outputFileDescriptor: 1)
    registry.register(writer)

    controller.failWrites()
    writer.submit(.init(sequence: 1, output: "one", frameOrdinal: 1, submittedAt: .now()))
    writer.drain()

    #expect(!registry.submit("<osc>"))
    #expect(throws: TerminalHostError.self) { try writer.consumePendingError() }
  }

  @Test("A host registers its writer when raw mode comes up and unregisters it on exit")
  func hostRegistersWriterForRawModeSession() throws {
    let controller = OutOfBandRecordingController()
    let host = makeHost(controller: controller)

    #expect(host.presentationWriter == nil)
    try host.enableRawMode()
    let writer = try #require(host.presentationWriter)
    #expect(TerminalOutOfBandOutput.registry.contains(writer))

    try host.disableRawMode()
    #expect(!TerminalOutOfBandOutput.registry.contains(writer))
    #expect(host.presentationWriter == nil)
  }

  private func makeHost(controller: OutOfBandRecordingController) -> TerminalHost {
    let host = TerminalHost(
      inputFileDescriptor: 0,
      outputFileDescriptor: 1,
      fallbackSize: .init(width: 80, height: 24),
      controller: controller,
      capabilityProfile: .trueColor,
      environment: ["TERM": "xterm-256color"]
    )
    host.capabilityProbe.hasProbedAppearance = true
    return host
  }
}

private final class OutOfBandRecordingController: TerminalControlling, Sendable {
  private struct State {
    var writes: [String] = []
    var blocks = false
    var blocked = false
    var fails = false
  }

  private let state = LockedBox(State())
  private let gate = DispatchSemaphore(value: 0)
  private let entered = DispatchSemaphore(value: 0)

  var writes: [String] { state.value.writes }

  func blockWrites() { state.withLock { $0.blocks = true } }
  func failWrites() { state.withLock { $0.fails = true } }
  func waitUntilBlocked() {
    #expect(entered.wait(timeout: .now() + 5) == .success)
  }

  func releaseWrites() {
    let wasBlocked = state.withLock { state -> Bool in
      state.blocks = false
      return state.blocked
    }
    if wasBlocked { gate.signal() }
  }

  func isATTY(_: Int32) -> Bool { true }

  func enterRawMode(input _: Int32, output _: Int32) throws -> TerminalModeSnapshot {
    TerminalModeSnapshot()
  }

  func restore(_: TerminalModeSnapshot, input _: Int32, output _: Int32) throws {}

  func windowSize(of _: Int32) throws -> CellSize { .init(width: 80, height: 24) }

  func cellPixelSize(of _: Int32) throws -> PixelSize? { nil }

  func write(_ output: String, to _: Int32) throws {
    let (blocks, fails) = state.withLock { state -> (Bool, Bool) in
      if state.blocks { state.blocked = true }
      return (state.blocks, state.fails)
    }
    if fails { throw TerminalHostError.failedToWrite(errno: 5) }
    if blocks {
      entered.signal()
      _ = gate.wait(timeout: .now() + 5)
      state.withLock { $0.blocked = false }
    }
    state.withLock { $0.writes.append(output) }
  }

  func read(from _: Int32, maxBytes _: Int, timeoutMilliseconds _: Int) throws -> [UInt8] { [] }
}
