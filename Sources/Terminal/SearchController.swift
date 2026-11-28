import AppKit

@MainActor final class SearchController: SearchBarDelegate {
  private weak var terminalView: TerminalView?
  private var searchBar: SearchBarView?
  private var searchTotal: Int?
  private var searchSelected: Int?

  init(terminalView: TerminalView) {
    self.terminalView = terminalView
  }

  func showSearchBar() {
    if let searchBar {
      searchBar.focusSearchField()
      return
    }
    createSearchBar()
    sendSearchQuery("")
  }

  func findNext() {
    guard terminalView?.session != nil, searchBar != nil else { return }
    let action = "navigate_search:next"
    terminalView?.performBindingAction(action)
  }

  func findPrevious() {
    guard terminalView?.session != nil, searchBar != nil else { return }
    let action = "navigate_search:previous"
    terminalView?.performBindingAction(action)
  }

  func startSearch(needle: String?) {
    if let searchBar {
      if let needle, !needle.isEmpty {
        searchBar.needle = needle
      }
      searchBar.focusSearchField()
      return
    }
    createSearchBar(needle: needle)
    sendSearchQuery(needle ?? "")
  }

  func endSearch() {
    dismissSearchBar()
  }

  func updateSearchTotal(_ total: Int?) {
    searchTotal = total
    searchBar?.updateResults(total: searchTotal, selected: searchSelected)
  }

  func updateSearchSelected(_ selected: Int?) {
    searchSelected = selected
    searchBar?.updateResults(total: searchTotal, selected: searchSelected)
  }

  func teardown() {
    searchBar?.removeFromSuperview()
    searchBar = nil
  }

  // MARK: - Private

  private func closeSearch() {
    guard searchBar != nil else { return }
    sendEndSearch()
    dismissSearchBar()
  }

  private func createSearchBar(needle: String? = nil) {
    guard let terminalView else { return }
    let bar = SearchBarView()
    bar.delegate = self
    terminalView.addSubview(bar)
    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: terminalView.topAnchor, constant: 8),
      bar.trailingAnchor.constraint(equalTo: terminalView.trailingAnchor, constant: -8)
    ])
    searchBar = bar
    if let needle, !needle.isEmpty {
      bar.needle = needle
    }
    bar.focusSearchField()
  }

  private func dismissSearchBar() {
    searchBar?.removeFromSuperview()
    searchBar = nil
    searchTotal = nil
    searchSelected = nil
    terminalView?.window?.makeFirstResponder(terminalView)
  }

  private func sendSearchQuery(_ query: String) {
    guard terminalView?.session != nil else { return }
    let action = "search:\(query)"
    terminalView?.performBindingAction(action)
  }

  private func sendEndSearch() {
    guard terminalView?.session != nil else { return }
    let action = "end_search"
    terminalView?.performBindingAction(action)
  }

  // MARK: - SearchBarDelegate

  func searchBar(_ searchBar: SearchBarView, didChangeQuery query: String) {
    sendSearchQuery(query)
  }

  func searchBarDidNavigateNext(_ searchBar: SearchBarView) {
    findNext()
  }

  func searchBarDidNavigatePrevious(_ searchBar: SearchBarView) {
    findPrevious()
  }

  func searchBarDidClose(_ searchBar: SearchBarView) {
    closeSearch()
  }
}
