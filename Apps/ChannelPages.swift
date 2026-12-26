import Foundation
import Observation

enum ChannelCursor: Equatable, Sendable {
  case youtube(token: String, version: String)
  case offset(Int)
}

struct ChannelPage: Sendable {
  static let count = 30
  let entries: [Entry]
  var next: ChannelCursor?

  // Browsing is independent of Feed.ingest, the subscription watermark and the download queue.
  static func load(_ feed: Feed, after cursor: ChannelCursor?) async throws -> Self {
    guard let url = feed.channelPage else {
      return ChannelPage(entries: try await fetchFeed(feed.url))
    }
    let offset: Int
    if case .offset(let start) = cursor { offset = start } else { offset = 0 }
    if offset == 0, youtube(url), url.path.hasSuffix("/videos") {
      do {
        return try await PublicChannel.load(url, after: cursor)
      } catch {
        try Task.checkCancellation()
        #if os(macOS)
          // Switching backends halfway through a channel can silently skip a range.
          guard cursor == nil else { throw error }
        #else
          throw error
        #endif
      }
    }
    #if os(macOS)
      let info = try await WebMedia.metadata(url, count: count, offset: offset)
      guard let items = info.entries else { throw Problem("未能读取视频列表，请刷新频道。") }
      if items.isEmpty { return ChannelPage(entries: []) }
      let entries = try ChannelList.entries(info, source: url)
      return ChannelPage(
        entries: entries, next: items.count < count ? nil : .offset(offset + items.count))
    #else
      return ChannelPage(entries: try await fetchFeed(feed.url))
    #endif
  }
}

@MainActor @Observable
final class ChannelBrowser {
  private(set) var entries = [Entry]()
  private(set) var loading = false
  private(set) var more = false
  private(set) var issue: String?
  private(set) var loaded = false
  @ObservationIgnored private var cursor: ChannelCursor?
  @ObservationIgnored private var keys = Set<String>()
  @ObservationIgnored private var request: Task<Void, Never>?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var retryFirst = false
  typealias Loader = @Sendable (Feed, ChannelCursor?) async throws -> ChannelPage
  private let loader: Loader

  init(loader: @escaping Loader = { try await ChannelPage.load($0, after: $1) }) {
    self.loader = loader
  }

  func cancel() {
    generation += 1
    request?.cancel()
    request = nil
    loading = false
  }

  @discardableResult
  func refresh(_ feed: Feed) -> Task<Void, Never> {
    cancel()
    if !loaded { entries = feed.updates }
    return fetch(feed, after: nil)
  }

  @discardableResult
  func next(_ feed: Feed) -> Task<Void, Never>? {
    guard !loading, more, let cursor else { return nil }
    return fetch(feed, after: cursor)
  }

  func retry(_ feed: Feed) {
    if retryFirst { refresh(feed) } else { next(feed) }
  }

  private func fetch(_ feed: Feed, after position: ChannelCursor?) -> Task<Void, Never> {
    loading = true
    issue = nil
    retryFirst = position == nil
    let stamp = generation
    let task = Task { [weak self, loader] in
      do {
        let page = try await loader(feed, position)
        guard let self, stamp == self.generation, !Task.isCancelled else { return }
        if position == nil {
          self.keys.removeAll(keepingCapacity: true)
          self.entries = []
        }
        var batch = Set<String>()
        let additions = page.entries.filter {
          !self.keys.contains($0.id) && batch.insert($0.id).inserted
        }
        if let position, page.next == position || (additions.isEmpty && page.next != nil) {
          self.issue = "频道返回了重复的页面，请重试或刷新。"
        } else {
          self.keys.formUnion(batch)
          self.entries.append(contentsOf: additions)
          self.cursor = page.next
          self.more = page.next != nil
          self.loaded = true
        }
      } catch {
        guard let self, stamp == self.generation, !Task.isCancelled else { return }
        self.issue = error.localizedDescription
      }
      self?.loading = false
      self?.request = nil
    }
    request = task
    return task
  }
}
