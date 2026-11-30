import Mods
import Synchronization

nonisolated final class ModExecApprovalGate: Sendable {
  private let declarations = Mutex<[String: [String]]>([:])

  func replace(with approvals: [String: [String]]) {
    declarations.withLock { $0 = approvals }
  }

  func allows(_ manifest: ModManifest) -> Bool {
    declarations.withLock { $0[manifest.id] == manifest.exec }
  }
}

extension AppSettings {
  func isExecApproved(_ manifest: ModManifest) -> Bool {
    modExecApprovals[manifest.id] == manifest.exec
  }

  func setExecApproval(_ allowed: Bool, for manifest: ModManifest) {
    guard !manifest.exec.isEmpty else { return }
    modExecApprovals[manifest.id] = allowed ? manifest.exec : nil
  }

  /// Forget approvals as soon as a valid manifest changes, even if it later changes back.
  func reconcileExecDeclarations(_ manifests: [ModManifest], installedIDs: Set<String>? = nil) -> Bool {
    var approvals = modExecApprovals
    var notices = modExecNotices
    if let installedIDs {
      approvals = approvals.filter { installedIDs.contains($0.key) }
      notices = notices.filter { installedIDs.contains($0.key) }
    }
    for manifest in manifests {
      if approvals[manifest.id] != manifest.exec { approvals[manifest.id] = nil }
      if notices[manifest.id] != manifest.exec { notices[manifest.id] = nil }
    }
    let changed = approvals != modExecApprovals || notices != modExecNotices
    if approvals != modExecApprovals { modExecApprovals = approvals }
    if notices != modExecNotices { modExecNotices = notices }
    return changed
  }

  func takeExecNotice(for manifests: [ModManifest]) -> String? {
    let pending = manifests.filter {
      !$0.exec.isEmpty && !isExecApproved($0) && modExecNotices[$0.id] != $0.exec
    }
    guard !pending.isEmpty else { return nil }
    for manifest in pending {
      modExecNotices[manifest.id] = manifest.exec
    }
    let names = pending.map(\.name).joined(separator: ", ")
    return "Allow declared programs for \(names) in Settings → Mods."
  }
}
