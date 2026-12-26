import XCTest

@testable import OmniVideo

final class FeedRulesTests: XCTestCase {
  private let rules = FeedRules(include: "Official", exclude: " 花絮 / VLOG ", minutes: 3)
  private let entries = [
    Entry(id: "54", title: "GEM VLOG#54《任天堂》MV 幕後花絮", seconds: 735),
    Entry(id: "mv", title: "《任天堂 Play On》Official Music Video", seconds: 220),
    Entry(id: "studio", title: "Official 花絮", seconds: 316),
    Entry(id: "53", title: "Official Vlog #53", seconds: 912),
    Entry(id: "preview", title: "OFFICIAL TEASER", seconds: 179),
    Entry(id: "concert", title: "演唱会现场", seconds: 312),
    Entry(id: "lyric", title: "official lyric video", seconds: 180),
    Entry(id: "upcoming", title: "Official Premiere"),
  ]

  func testKeywordGroupsAndBoundary() {
    XCTAssertEqual(entries.filter(rules.matches).map(\.id), ["mv", "lyric"])
    XCTAssertEqual(rules.rejection(entries[2]), "排除词「花絮」")
    XCTAssertEqual(rules.rejection(entries[3]), "排除词「VLOG」")
    XCTAssertEqual(rules.rejection(entries[7]), "时长未知")
    let varied = FeedRules(
      include: "Music Video／演唱会", exclude: "花絮/VLOG, 预告，幕后、彩排;采访；花字\n直播", minutes: 0)
    XCTAssertEqual(varied.include, ["Music Video", "演唱会"])
    XCTAssertEqual(varied.exclude, ["花絮", "VLOG", "预告", "幕后", "彩排", "采访", "花字", "直播"])
    XCTAssertEqual(entries.filter(varied.matches).map(\.id), ["mv", "concert"])
    let empty = FeedRules(include: " ， /", exclude: "//、  ", minutes: 0)
    XCTAssertFalse(empty.isActive)
    XCTAssertEqual(entries.filter(empty.matches).count, entries.count)
  }

  func testFilteredViewsAndSearchAcrossPages() {
    let first = Array(entries.prefix(4))
    let stages = ["mv": Stage.ready, "54": Stage.ready]
    XCTAssertEqual(VideoFilter.latest.results(first, rules: rules).map(\.id), ["mv"])
    for tab in [VideoFilter.latest, .updates] {
      XCTAssertEqual(tab.results(entries, rules: rules).map(\.id), ["mv", "lyric"])
      XCTAssertEqual(tab.results(entries, rules: rules, showAll: true).count, entries.count)
      XCTAssertEqual(tab.results(entries, rules: rules, query: "lyric").map(\.id), ["lyric"])
      XCTAssertTrue(tab.results(entries, rules: rules, query: "VLOG").isEmpty)
    }
    XCTAssertEqual(
      VideoFilter.saved.results(entries, rules: rules, stages: stages).map(\.id), ["mv"])
    XCTAssertEqual(
      VideoFilter.missing.results(entries, rules: rules, stages: stages).map(\.id), ["lyric"])
  }

  func testSavedRuleAndAutomaticQueue() throws {
    let url = try XCTUnwrap(URL(string: "https://media.example.org/music/"))
    var feed = Feed(
      url: url, title: "音乐现场", filter: "Official", exclude: "花絮/VLOG",
      minimum: 3, automatic: true)
    feed = try JSONDecoder().decode(Feed.self, from: JSONEncoder().encode(feed))
    let list = entries.map { entry in
      var item = entry
      item.enclosure = url.appendingPathComponent(item.id + ".mp4")
      return item
    }
    XCTAssertTrue(feed.ingest([]).isEmpty)
    XCTAssertEqual(feed.ingest(list).map(\.title), [entries[6].title, entries[1].title])
    XCTAssertEqual(feed.updates.map(\.id), ["mv", "lyric"])
    XCTAssertTrue(feed.ingest(list).isEmpty)
    feed.pendingDownloads = list
    XCTAssertEqual(feed.releasePending().count, 2)
    XCTAssertNil(feed.pendingDownloads)
  }

  func testDurationsFromCatalogAndSavedFilesDoNotChangeHistory() throws {
    let source = try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ"))
    var library = Library()
    var job = library.link(source)
    job.stage = .ready
    job.duration = 180.25
    library.jobs = [job]
    let updates = [Entry(id: "mv", title: "Official Music Video", link: source), entries[7]]
    var catalog = entries[7]
    catalog.seconds = 326
    let resolved = library.timedEntries(updates, catalog: [catalog])
    XCTAssertEqual(resolved.filter(rules.matches).map(\.id), ["mv", "upcoming"])
    XCTAssertNil(updates[0].seconds)
    XCTAssertNil(updates[1].seconds)
  }
}
