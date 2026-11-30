import Darwin
import Foundation

/// Probes a bounded prefix for files that have no recognized document type.
enum ModTextFile {
  private static let sampleBytes = 8 * 1024

  static func hasTextPrefix(_ file: URL) -> Bool {
    let descriptor = open(file.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    var facts = stat()
    guard fstat(descriptor, &facts) == 0, facts.st_mode & S_IFMT == S_IFREG else { return false }
    var bytes = [UInt8](repeating: 0, count: sampleBytes)
    let count = bytes.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
    guard count > 0 || facts.st_size == 0, count >= 0 else { return false }
    let sample = bytes.prefix(count)
    let encoding: String.Encoding = switch Array(sample.prefix(4)) {
    case [0, 0, 0xFE, 0xFF], [0xFF, 0xFE, 0, 0]: .utf32
    default: sample.starts(with: [0xFF, 0xFE]) || sample.starts(with: [0xFE, 0xFF]) ? .utf16 : .utf8
    }
    // A full sample can end partway through a Unicode character.
    let trailingLimit = Int64(count) < facts.st_size ? min(3, count) : 0
    for trailing in 0 ... trailingLimit {
      if let value = String(bytes: sample.dropLast(trailing), encoding: encoding) {
        return value.unicodeScalars.allSatisfy { scalar in
          switch scalar.value {
          case 9, 10, 12, 13: true
          default: scalar.properties.generalCategory != .control
          }
        }
      }
    }
    return false
  }
}
