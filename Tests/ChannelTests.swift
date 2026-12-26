import XCTest

@testable import OmniVideo

final class ChannelTests: XCTestCase {
  private func channel() throws -> Feed {
    let source = try XCTUnwrap(
      URL(string: "https://www.youtube.com/channel/UCabcdefghijkabcdefghijk"))
    return Feed(url: try feedURL(source), title: "摄影课堂", approved: true, automatic: true)
  }

  func testMetadataFromSelectedTab() throws {
    let row = """
      {"richItemRenderer":{"content":{"lockupViewModel":{
        "contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentId":"aqz-KE-bpKQ",
        "metadata":{"lockupMetadataViewModel":{"title":{"content":"Big Buck Bunny"}}},
        "contentImage":{"thumbnailViewModel":{"overlays":[{"thumbnailBottomOverlayViewModel":{
          "badges":[{"thumbnailBadgeViewModel":{"text":"10:35"}}]}}]}}
      }}}}
      """
    let html = """
      <script>{"INNERTUBE_CLIENT_VERSION":"2.0.1"}</script>
      <script>var ytInitialData = {"contents":{"twoColumnBrowseResultsRenderer":{"tabs":[
        {"tabRenderer":{"selected":false}},
        {"tabRenderer":{"selected":true,"content":{"richGridRenderer":{"contents":[
          \(row),{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"p2"}}}}
        ]}}}}
      ]}}};</script>
      """
    let batch = try PublicChannel.first(Data(html.utf8))
    XCTAssertEqual(batch.next, .youtube(token: "p2", version: "2.0.1"))
    XCTAssertEqual(batch.entries.map(\.title), ["Big Buck Bunny"])
    XCTAssertEqual(batch.entries.first?.seconds, 635)
    XCTAssertEqual(batch.entries.first?.link?.videoID, "aqz-KE-bpKQ")
    let response = """
      {"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[\(row)]}}]}
      """
    let last = try PublicChannel.continuation(Data(response.utf8), version: "2.0.1")
    XCTAssertNil(last.next)
    XCTAssertEqual(last.entries.count, 1)
    XCTAssertThrowsError(try PublicChannel.first(Data("<html>missing</html>".utf8)))
    XCTAssertThrowsError(try PublicChannel.continuation(Data("{}".utf8), version: "2.0.1"))
  }

  @MainActor func testArchiveDoesNotAdvanceSubscription() async throws {
    var feed = try channel()
    feed.updates = (0..<8).map { Entry(id: String($0)) }
    feed.seen = feed.updates.map(\.id)
    let pages = ChannelBrowser { _, cursor in
      let start: Int
      if case .offset(let offset) = cursor { start = offset } else { start = 0 }
      let entries = (max(0, start - 1)..<(start + 30)).map { Entry(id: String($0)) }
      return ChannelPage(entries: entries, next: start < 270 ? .offset(start + 30) : nil)
    }
    let first = pages.refresh(feed)
    XCTAssertEqual(pages.entries.count, 8)
    await first.value
    XCTAssertEqual(pages.entries.count, 30)
    for _ in 1..<10 {
      let more = pages.next(feed)
      XCTAssertNil(pages.next(feed))
      await more?.value
    }
    XCTAssertFalse(pages.more)
    XCTAssertNil(pages.next(feed))
    XCTAssertEqual(pages.entries.map(\.id), (0..<300).map(String.init))
    XCTAssertEqual(feed.seen.count, 8)
    XCTAssertNil(feed.checked)
    XCTAssertNil(feed.pendingDownloads)
  }

  @MainActor func testRetryKeepsRowsAndCursor() async throws {
    actor Load {
      var calls = 0
      func page(_ cursor: ChannelCursor?) throws -> ChannelPage {
        calls += 1
        if calls == 1 { return ChannelPage(entries: [Entry(id: "new")], next: .offset(1)) }
        if calls == 2 { throw URLError(.timedOut) }
        if calls == 3 { return ChannelPage(entries: [Entry(id: "older")], next: cursor) }
        guard cursor == .offset(1) else { throw URLError(.badURL) }
        return ChannelPage(entries: [Entry(id: "older")])
      }
    }
    let feed = try channel()
    let service = Load()
    let pages = ChannelBrowser { _, cursor in try await service.page(cursor) }
    await pages.refresh(feed).value
    await pages.next(feed)?.value
    XCTAssertNotNil(pages.issue)
    XCTAssertEqual(pages.entries.map(\.id), ["new"])
    await pages.next(feed)?.value
    XCTAssertNotNil(pages.issue)
    await pages.next(feed)?.value
    XCTAssertNil(pages.issue)
    XCTAssertEqual(pages.entries.map(\.id), ["new", "older"])
  }

  @MainActor func testCancelledResponseCannotReplaceRefresh() async throws {
    let feed = try channel()
    let pages = ChannelBrowser { feed, _ in
      if feed.title == "摄影课堂" { await Task.yield() }
      return ChannelPage(entries: [Entry(id: feed.title)])
    }
    let stale = pages.refresh(feed)
    var newer = feed
    newer.title = "城市漫步"
    await pages.refresh(newer).value
    await stale.value
    XCTAssertEqual(pages.entries.map(\.id), ["城市漫步"])
  }

  #if os(macOS)
    func testBestTracksAndUnchangedExport() async throws {
      let url = try XCTUnwrap(URL(string: "http://127.0.0.1:39671/stream.mpd"))
      let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      var job = Library().link(url)
      XCTAssertEqual(job.profile, .original)
      job.directory = try makeBookmark(folder)
      try FileManager.default.createDirectory(at: job.workspace, withIntermediateDirectories: true)
      let done = try await prepare(job)
      let master = try XCTUnwrap(done.file)
      XCTAssertEqual(done.trackSummary, "640×360 · VP9 · OPUS")
      XCTAssertEqual(done.duration, 2, accuracy: 0.25)
      let copy = try await ExportFormat.compatibleCopy(master)
      let preview = try await probe(copy)
      XCTAssertEqual(preview, done.duration, accuracy: 0.25)
      let exported = try deliver(done)
      XCTAssertEqual(URL(fileURLWithPath: exported).pathExtension, master.pathExtension)
      XCTAssertTrue(FileManager.default.contentsEqual(atPath: master.path, andPath: exported))
      XCTAssertFalse(FileManager.default.contentsEqual(atPath: copy.path, andPath: exported))
    }
    func testHighestVideoCanHaveEmbeddedAudio() throws {
      let source = """
        {"id":"concert","title":"Live session","webpage_url":"http://127.0.0.1/",
         "extractor":"generic","extractor_key":"Generic","formats":[
           {"format_id":"low","url":"http://127.0.0.1/low.mp4","height":360,"vcodec":"avc1","acodec":"none"},
           {"format_id":"full","url":"http://127.0.0.1/full.mp4","height":1080,"vcodec":"avc1","acodec":"aac","abr":96},
           {"format_id":"music","url":"http://127.0.0.1/music.m4a","vcodec":"none","acodec":"aac","abr":192}
         ]}
        """
      let info = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
      try Data(source.utf8).write(to: info)
      defer { try? FileManager.default.removeItem(at: info) }
      let job = Library().link(try channel().url)
      let command = Process()
      command.executableURL = URL(fileURLWithPath: WebMedia.executable)
      command.arguments =
        [
          "--ignore-config", "--no-plugin-dirs", "--simulate", "--no-cache-dir", "--load-info-json",
          info.path, "--print", "format_id",
        ] + WebMedia.formatOptions(job)
      let pipe = Pipe()
      command.standardOutput = pipe
      try command.run()
      let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
      command.waitUntilExit()
      XCTAssertEqual(command.terminationStatus, 0)
      XCTAssertEqual(
        String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
        "music+full")
    }

    func testExplicitLimitsAndExistingPresets() throws {
      let feed = try channel()
      let profile = try JSONDecoder().decode(Profile.self, from: Data("\"原始文件\"".utf8))
      XCTAssertEqual(profile, .original)
      var job = Job.link(feed.url, profile: profile, directory: nil)
      let options = WebMedia.formatOptions(job)
      XCTAssertEqual(options[1], "ba+bv*/b/bv")
      XCTAssertTrue(options.contains("--audio-multistreams"))
      job.formatID = "137"
      XCTAssertEqual(WebMedia.formatOptions(job)[1], "ba+137/137")
      job.profile = .mobile
      XCTAssertTrue(WebMedia.formatOptions(job)[1].contains("[height<=720]"))
      job.profile = .hd
      XCTAssertTrue(WebMedia.formatOptions(job)[1].contains("[height<=1080]"))
    }
  #endif
}
