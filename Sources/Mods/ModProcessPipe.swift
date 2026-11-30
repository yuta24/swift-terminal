import Darwin
import Foundation

struct ModProcessPipe {
  let reader: Int32
  let writer: Int32
  var data = Data()
  var ended = false
  var truncated = false

  init() throws {
    var descriptors: [Int32] = [-1, -1]
    if pipe(&descriptors) == -1 { try ModSpawn.check(errno) }
    do {
      for index in descriptors.indices {
        let descriptor = descriptors[index]
        if descriptor <= STDERR_FILENO {
          let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
          if copy == -1 { try ModSpawn.check(errno) }
          close(descriptor)
          descriptors[index] = copy
        } else if fcntl(descriptor, F_SETFD, FD_CLOEXEC) == -1 {
          try ModSpawn.check(errno)
        }
      }
      if fcntl(descriptors[0], F_SETFL, O_NONBLOCK) == -1 { try ModSpawn.check(errno) }
    } catch {
      for descriptor in descriptors {
        close(descriptor)
      }
      throw error
    }
    reader = descriptors[0]
    writer = descriptors[1]
  }

  mutating func drain() throws {
    guard !ended else { return }
    var bytes = [UInt8](repeating: 0, count: 16 * 1024)
    // Bound each turn so a busy stream cannot starve its sibling or timeout checks.
    for _ in 0 ..< 8 {
      let count = bytes.withUnsafeMutableBytes { read(reader, $0.baseAddress, $0.count) }
      if count > 0 {
        let retained = min(count, ModLimits.execOutputBytes - data.count)
        if retained > 0 { data.append(contentsOf: bytes.prefix(retained)) }
        truncated = truncated || retained < count
      } else if count == 0 {
        ended = true
        return
      } else if errno == EAGAIN || errno == EWOULDBLOCK {
        return
      } else if errno != EINTR {
        try ModSpawn.check(errno)
      }
    }
  }
}
