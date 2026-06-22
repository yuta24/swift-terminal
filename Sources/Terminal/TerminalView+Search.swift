import AppKit

// MARK: - Search

extension TerminalView {
  @objc public func showSearchBar(_ sender: Any?) {
    searchController.showSearchBar()
  }

  @objc public func findNext(_ sender: Any?) {
    searchController.findNext()
  }

  @objc public func findPrevious(_ sender: Any?) {
    searchController.findPrevious()
  }

  func startSearch(needle: String?) {
    searchController.startSearch(needle: needle)
  }

  func endSearch() {
    searchController.endSearch()
  }

  func updateSearchTotal(_ total: Int?) {
    searchController.updateSearchTotal(total)
  }

  func updateSearchSelected(_ selected: Int?) {
    searchController.updateSearchSelected(selected)
  }
}
