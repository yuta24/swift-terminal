import Darwin
import Foundation
import Synchronization

/// A gate a mock script waits on until the test opens it.
final class MockGate: Sendable {
  private let semaphore = DispatchSemaphore(value: 0)

  func open() {
    semaphore.signal()
  }

  func wait() {
    _ = semaphore.wait(timeout: .now() + 20)
  }
}

/// Polls `condition` until it holds; false after `timeout`.
func eventually(timeout: Duration = .seconds(10), _ condition: () async -> Bool) async -> Bool {
  let deadline = ContinuousClock.now + timeout
  while ContinuousClock.now < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return await condition()
}

/// A connected socket. Writes are serialized; reads happen on the connection's own thread.
final class MockSocket: Sendable {
  private enum Life {
    case open, dropped, closed
  }

  let fd: Int32
  private let life = Mutex(Life.open)

  init(fd: Int32) {
    self.fd = fd
    // A write never blocks a test (or `stop()`) for long.
    var limit = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
  }

  func write(_ data: Data) {
    life.withLock { life in
      guard life == .open else { return }
      data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
          let sent = Darwin.send(fd, raw.baseAddress! + offset, raw.count - offset, 0)
          guard sent > 0 else { return }
          offset += sent
        }
      }
    }
  }

  func read() -> Data? {
    var buffer = [UInt8](repeating: 0, count: 65536)
    let count = recv(fd, &buffer, buffer.count, 0)
    guard count > 0 else { return nil }
    return Data(buffer[0 ..< count])
  }

  /// Ends the connection both ways without a close frame.
  func drop() {
    life.withLock { life in
      guard life == .open else { return }
      life = .dropped
      Darwin.shutdown(fd, SHUT_RDWR)
    }
  }

  /// When the connection's thread is done with it. Afterwards nothing touches the descriptor.
  func finish() {
    life.withLock { life in
      if life == .open { Darwin.shutdown(fd, SHUT_RDWR) }
      if life != .closed { Darwin.close(fd) }
      life = .closed
    }
  }
}
