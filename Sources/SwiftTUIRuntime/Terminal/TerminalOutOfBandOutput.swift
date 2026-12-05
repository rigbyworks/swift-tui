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
  /// Returns `false`, queueing nothing, when no terminal host is in raw mode
  /// or when the host has an unconsumed write failure. The caller then owns
  /// the descriptor and may write to it directly.
  @discardableResult
  public static func submit(_ output: String) -> Bool {
    #if canImport(WASILibc)
      false
    #else
      activeWriter.withLock { writer in
        writer?.submitSupplementalOutput(output) ?? false
      }
    #endif
  }

  #if !canImport(WASILibc)
    private static let activeWriter = Mutex<TerminalPresentationWriter?>(nil)

    /// Makes `writer` the target of ``submit(_:)``.
    static func register(_ writer: TerminalPresentationWriter) {
      activeWriter.withLock { $0 = writer }
    }

    /// Stops routing ``submit(_:)`` to `writer`. A submission that started
    /// before this call is already on `writer`'s queue, so draining `writer`
    /// afterwards flushes it.
    static func unregister(_ writer: TerminalPresentationWriter) {
      activeWriter.withLock { current in
        if current === writer {
          current = nil
        }
      }
    }
  #endif
}
