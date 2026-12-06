import Synchronization

/// Writes control sequences that carry no cell content, such as terminal
/// status or resume reports, to the terminal a running app presents on.
///
/// While a ``TerminalHost`` is in raw mode, its frames reach the terminal from
/// a background writer in one or more `write(2)` calls. Bytes an app writes to
/// the same descriptor itself can land between two of those calls, inside an
/// escape sequence of the frame, and corrupt the screen. ``submit(_:)`` queues
/// the bytes on the host's writer instead, so they go out after the frame
/// that is being written and never inside one.
///
/// ``submit(_:)`` is safe to call from any thread.
public enum TerminalOutOfBandOutput {
  /// Queues `output` on the presenting terminal host's writer.
  ///
  /// When more than one host is in raw mode, the one that entered it most
  /// recently receives the output.
  ///
  /// Returns `false`, queueing nothing, when no terminal host is in raw mode
  /// or when the host has an unconsumed write failure. The caller then owns
  /// the descriptor and may write to it directly.
  @discardableResult
  public static func submit(_ output: String) -> Bool {
    #if canImport(WASILibc)
      false
    #else
      registry.submit(output)
    #endif
  }

  #if !canImport(WASILibc)
    /// The writers of the terminal hosts currently in raw mode.
    static let registry = TerminalOutOfBandWriterRegistry()
  #endif
}

#if !canImport(WASILibc)
  /// The presentation writers ``TerminalOutOfBandOutput`` can route to, most
  /// recently registered last.
  final class TerminalOutOfBandWriterRegistry: Sendable {
    private let writers = Mutex<[TerminalPresentationWriter]>([])

    /// Queues `output` on the most recently registered writer.
    func submit(_ output: String) -> Bool {
      writers.withLock { writers in
        writers.last?.submitSupplementalOutput(output) ?? false
      }
    }

    /// Makes `writer` the target of ``submit(_:)`` until it is unregistered
    /// or another writer is registered.
    func register(_ writer: TerminalPresentationWriter) {
      writers.withLock { writers in
        writers.removeAll { $0 === writer }
        writers.append(writer)
      }
    }

    /// Stops routing to `writer`. Output goes to the writer registered before
    /// it, if one is still registered. A submission that started before this
    /// call is already on `writer`'s queue, so draining `writer` afterwards
    /// flushes it.
    func unregister(_ writer: TerminalPresentationWriter) {
      writers.withLock { writers in
        writers.removeAll { $0 === writer }
      }
    }

    func contains(_ writer: TerminalPresentationWriter) -> Bool {
      writers.withLock { writers in
        writers.contains { $0 === writer }
      }
    }
  }
#endif
