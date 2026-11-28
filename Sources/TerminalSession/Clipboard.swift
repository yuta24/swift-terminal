import Foundation
import Synchronization

/// How the terminal answers a program's clipboard request (OSC 52), as Ghostty's
/// `clipboard-read` and `clipboard-write` settings.
public enum ClipboardPolicy: String, Sendable, Equatable {
  case allow
  case ask
  case deny
}

/// Ghostty's defaults: writes are allowed, reads ask every time.
public struct ClipboardSettings: Sendable, Equatable {
  public var read: ClipboardPolicy
  public var write: ClipboardPolicy

  public init(read: ClipboardPolicy = .ask, write: ClipboardPolicy = .allow) {
    self.read = read
    self.write = write
  }
}

/// A clipboard request that needs the UI. Values only, like `SessionEvent`.
public enum ClipboardRequest: Sendable, Equatable {
  /// A program wants the clipboard text. With `confirm`, ask the person first
  /// (`clipboard-read = ask`); otherwise read it without asking (`allow`).
  /// Answer `.text` with the clipboard's text, or `.denied`.
  case read(confirm: Bool)
  /// A program wants to put `text` on the clipboard and the person must confirm it
  /// (`clipboard-write = ask`). Answer `.allowed` or `.denied`; on `.allowed` the session
  /// sends `SessionEvent.clipboard`. Writes allowed outright only send that event.
  /// Nothing waits for this answer, and a pane has at most one: a newer write denies it.
  case write(String)
}

public enum ClipboardReply: Sendable, Equatable {
  /// For `.read`: the text given to the program.
  case text(String)
  /// For `.write`: put the text on the clipboard.
  case allowed
  case denied
}

/// The answer to one `ClipboardRequest`.
///
/// - `.read`: the session's VT stream waits for it (libghostty-vt answers reads synchronously),
///   up to `SessionClipboard.timeout`; a read not answered by then is denied.
/// - `.write`: nothing waits; the answer is taken when it comes. A newer write from the same
///   pane denies it.
///
/// Either is denied when the pane closes.
public final class ClipboardResponder: Sendable {
  private struct State {
    var reply: ClipboardReply?
    var finished = false
    var onFinish: [@Sendable () -> Void] = []
  }

  private let state = Mutex(State())
  private let answered = DispatchSemaphore(value: 0)
  /// Set for a request nothing waits for: takes the answer as soon as it comes.
  private let completion: (@Sendable (ClipboardReply) -> Void)?
  /// Whether the session's current policy still lets this request be answered.
  private let permitted: @Sendable () -> Bool
  /// Tests only: runs after a wait timed out, before the request is ended (to answer late).
  private let afterTimeoutForTesting: (@Sendable (ClipboardResponder) -> Void)?

  init(permitted: @escaping @Sendable () -> Bool = { true },
       afterTimeoutForTesting: (@Sendable (ClipboardResponder) -> Void)? = nil,
       completion: (@Sendable (ClipboardReply) -> Void)? = nil) {
    self.permitted = permitted
    self.afterTimeoutForTesting = afterTimeoutForTesting
    self.completion = completion
  }

  /// Whether the request is open and the session's current policy still allows answering it:
  /// check it right before reading the clipboard and when the person allows. A settings
  /// reload may have made the policy stricter since the request came.
  public var isStillPermitted: Bool {
    !isFinished && permitted()
  }

  /// Answers the request, from any thread. Only the first answer counts, and none after the
  /// request is over.
  public func reply(_ value: ClipboardReply) {
    let first = state.withLock { state -> Bool in
      guard !state.finished, state.reply == nil else { return false }
      state.reply = value
      return true
    }
    guard first else { return }
    if let completion {
      completion(finish())
    } else {
      answered.signal()
    }
  }

  /// Whether the request is over: answered and taken, timed out, or cancelled.
  public var isFinished: Bool {
    state.withLock(\.finished)
  }

  /// Runs `body` once the request is over (at once if it is): to dismiss a prompt that is no
  /// longer needed. It runs on the thread that ended the request (the session's queue, or the
  /// one that answered); hop to the UI's executor.
  public func onFinish(_ body: @escaping @Sendable () -> Void) {
    let now = state.withLock { state -> Bool in
      if state.finished { return true }
      state.onFinish.append(body)
      return false
    }
    if now { body() }
  }

  /// Waits for the answer: `.denied` when none came within `timeout`.
  func wait(timeout: TimeInterval) -> ClipboardReply {
    guard answered.wait(timeout: .now() + timeout) == .success else {
      afterTimeoutForTesting?(self)
      // An answer stored after the timeout (before this lock) is discarded.
      return finish(timedOut: true)
    }
    return finish()
  }

  /// Ends the request: its answer (`.denied` without one, or after a timeout), after the
  /// `onFinish` callbacks.
  private func finish(timedOut: Bool = false) -> ClipboardReply {
    let (reply, callbacks) = state.withLock { state -> (ClipboardReply, [@Sendable () -> Void]) in
      state.finished = true
      defer { state.onFinish.removeAll() }
      return (timedOut ? .denied : state.reply ?? .denied, state.onFinish)
    }
    callbacks.forEach { $0() }
    return reply
  }
}

/// Asks the UI about a `ClipboardRequest`. Called on the session's queue (for a read, while its
/// VT stream waits): answer through the responder, from any thread, and never wait for the
/// session there.
public typealias ClipboardHandler = @Sendable (ClipboardRequest, ClipboardResponder) -> Void

/// What a session needs for programs' clipboard requests: the policy, and the UI's handler for
/// reads and confirmations. Without a handler every read and every write that would ask is
/// denied.
public struct SessionClipboard: Sendable {
  public static let defaultTimeout: TimeInterval = 60
  public var settings: ClipboardSettings
  public var handler: ClipboardHandler?
  /// How long the VT stream waits for the answer to a read before denying it (writes do not wait).
  public var timeout: TimeInterval

  public init(settings: ClipboardSettings = ClipboardSettings(), handler: ClipboardHandler? = nil,
              timeout: TimeInterval = defaultTimeout) {
    self.settings = settings
    self.handler = handler
    self.timeout = timeout
  }
}

/// A session's clipboard state, shared by the session (which may close it from any thread) and
/// its `VTScreen` (which asks from the session's queue).
final class ClipboardGate: Sendable {
  private struct State {
    var clipboard: SessionClipboard
    var closed = false
    /// Reads being asked, with the policy test each still has to pass.
    var pending: [ObjectIdentifier: (responder: ClipboardResponder, permits: @Sendable (ClipboardSettings) -> Bool)] =
      [:]
    /// The write confirmation not answered yet (at most one per pane).
    var pendingWrite: ClipboardResponder?
  }

  private let state: Mutex<State>

  init(_ clipboard: SessionClipboard = SessionClipboard()) {
    state = Mutex(State(clipboard: clipboard))
  }

  var settings: ClipboardSettings {
    state.withLock(\.clipboard.settings)
  }

  func configure(_ clipboard: SessionClipboard) {
    state.withLock { $0.clipboard = clipboard }
  }

  /// A stricter policy denies (and so takes down) the requests it no longer permits: reads
  /// being asked, and the open write confirmation when writes become `deny`.
  func configure(_ settings: ClipboardSettings) {
    let denied = state.withLock { state -> [ClipboardResponder] in
      state.clipboard.settings = settings
      var denied = state.pending.values.filter { !$0.permits(settings) }.map(\.responder)
      if settings.write == .deny, let write = state.pendingWrite { denied.append(write) }
      return denied
    }
    denied.forEach { $0.reply(.denied) }
  }

  /// Asks the handler and waits for its answer. Denied at once without a handler, after
  /// `close()`, or on the main thread: the UI answers there, so waiting would never end.
  /// `permits` is checked against the current policy again when the answer comes, and a
  /// settings change it fails denies the request at once.
  func ask(_ request: ClipboardRequest,
           permits: @escaping @Sendable (ClipboardSettings) -> Bool = { _ in true },
           afterTimeoutForTesting: (@Sendable (ClipboardResponder) -> Void)? = nil) -> ClipboardReply {
    guard !Thread.isMainThread else { return .denied }
    let responder = ClipboardResponder(permitted: { [weak self] in
      guard let self else { return false }
      return permits(settings)
    }, afterTimeoutForTesting: afterTimeoutForTesting)
    let key = ObjectIdentifier(responder)
    let asked = state.withLock { state -> (ClipboardHandler, TimeInterval)? in
      guard !state.closed, let handler = state.clipboard.handler, permits(state.clipboard.settings) else { return nil }
      state.pending[key] = (responder, permits)
      return (handler, state.clipboard.timeout)
    }
    guard let (handler, timeout) = asked else { return .denied }
    defer { _ = state.withLock { $0.pending.removeValue(forKey: key) } }
    handler(request, responder)
    let reply = responder.wait(timeout: timeout)
    return permits(settings) ? reply : .denied
  }

  /// Asks the handler to confirm a write without waiting: `allowed` runs, on the answering
  /// thread, once the person allows it. Denied at once without a handler or after `close()`.
  /// A pane has one write confirmation at most: this one denies (and so takes down) the one
  /// before it if that is still open.
  func confirmWrite(_ text: String, allowed: @escaping @Sendable () -> Void) {
    let responder = ClipboardResponder(permitted: { [weak self] in
      guard let self else { return false }
      return settings.write != .deny
    }, completion: { reply in
      if reply == .allowed { allowed() }
    })
    let asked = state.withLock { state -> (handler: ClipboardHandler, previous: ClipboardResponder?)? in
      guard !state.closed, let handler = state.clipboard.handler else { return nil }
      defer { state.pendingWrite = responder }
      return (handler, state.pendingWrite)
    }
    guard let asked else { return }
    asked.previous?.reply(.denied)
    responder.onFinish { [weak self] in
      self?.state.withLock { state in
        if state.pendingWrite === responder { state.pendingWrite = nil }
      }
    }
    asked.handler(.write(text), responder)
  }

  /// Denies the request being asked, if any, and every later one. From any thread: the
  /// session's queue may be the one waiting.
  func close() {
    let pending = state.withLock { state -> [ClipboardResponder] in
      state.closed = true
      state.clipboard.handler = nil
      defer {
        state.pending.removeAll()
        state.pendingWrite = nil
      }
      return state.pending.values.map(\.responder) + (state.pendingWrite.map { [$0] } ?? [])
    }
    pending.forEach { $0.reply(.denied) }
  }
}
