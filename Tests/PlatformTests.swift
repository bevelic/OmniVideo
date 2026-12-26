import XCTest

@testable import OmniVideo

#if os(macOS)
  import AppKit
#endif

final class PlatformTests: XCTestCase {
  func testDomainsAndShareText() throws {
    XCTAssertEqual(Set(Platform.catalog.map(\.id)).count, 16)
    for site in Platform.catalog {
      XCTAssertEqual(site.home.platform, site)
      XCTAssertNil(try XCTUnwrap(URL(string: "https://" + site.host + ".invalid/video")).platform)
    }
    let urls = LinkInput.urls(
      "分享： https://youtu.be/aqz-KE-bpKQ ，https://www.youtube.com/watch?v=aqz-KE-bpKQ\nhttps://b23.tv/travel \nhttps://john:pass@example.org/movie.mp4"
    )
    XCTAssertEqual(urls.map { $0.platform?.id }, ["youtube.com", "bilibili.com"])
    XCTAssertTrue(
      try XCTUnwrap(URL(string: "https://space.bilibili.com/123456/video")).isCollection)
    XCTAssertTrue(
      try XCTUnwrap(URL(string: "https://www.youtube.com/playlist?list=PLguide")).isCollection)
    XCTAssertFalse(urls[0].isCollection)
  }

  func testPinnedPlatforms() throws {
    var state = Library()
    let defaults = state.homeSites
    let site = try XCTUnwrap(Platform.catalog.last)
    state.toggleHomeSite(site)
    XCTAssertEqual(state.homeSites.first, site)
    state = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(state))
    XCTAssertEqual(state.homeSites, [site] + defaults)
    state.toggleHomeSite(site)
    XCTAssertEqual(state.homeSites, defaults)
    state.shortcuts = [site.id, site.id, "removed"]
    XCTAssertEqual(state.homeSites, [site])
    state.shortcuts = nil
    XCTAssertEqual(state.homeSites, defaults)
  }
  func testSiteInheritance() throws {
    let source = try XCTUnwrap(URL(string: "https://www.bilibili.com/video/BV1course"))
    var library = Library()
    let rule = SiteRule(profile: .mobile, directory: Data([1, 2]), language: "zh.*", rate: 5)
    library.siteRules = ["bilibili.com": rule]
    let restored = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(library))
    let job = restored.link(source)
    XCTAssertEqual(job.profile, .mobile)
    XCTAssertEqual(job.directory, rule.directory)
    XCTAssertEqual(restored.review(source).rate, 5)
    XCTAssertEqual(restored.review(source).language, "zh.*")
    XCTAssertNil(restored.review(Platform.catalog[0].home).rate)
  }

  func testSubscriptionWindowAndRollover() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23)))
    let policy = FeedSchedule(dailyLimit: 1, quiet: true, startHour: 21, endHour: 7)
    let url = try XCTUnwrap(URL(string: "https://media.example.org/feed.xml"))
    var rule = Feed(url: url, title: "摄影手记", automatic: true, history: true, schedule: policy)
    let entries = ["daylight", "night"].map { name in
      Entry(
        id: name, title: name,
        enclosure: url.deletingLastPathComponent().appendingPathComponent(name + ".mp4"))
    }
    func hour(_ n: Int) -> Date { day.addingTimeInterval(Double(n) * 3600) }
    XCTAssertTrue(rule.ingest(entries, at: hour(21), calendar: calendar).isEmpty)
    XCTAssertTrue(rule.releasePending(at: hour(30), calendar: calendar).isEmpty)
    XCTAssertEqual(rule.pendingDownloads?.count, 2)
    rule = try JSONDecoder().decode(Feed.self, from: JSONEncoder().encode(rule))
    XCTAssertEqual(rule.releasePending(at: hour(31), calendar: calendar).map(\.title), ["night"])
    XCTAssertTrue(rule.ingest(entries, at: hour(32), calendar: calendar).isEmpty)
    XCTAssertEqual(rule.pendingDownloads?.count, 1)
    rule.paused = true
    XCTAssertTrue(rule.releasePending(at: hour(55), calendar: calendar).isEmpty)
    rule.paused = false
    XCTAssertEqual(rule.releasePending(at: hour(55), calendar: calendar).map(\.title), ["daylight"])
    XCTAssertNil(rule.pendingDownloads)
    XCTAssertTrue(rule.ingest(entries, at: hour(80), calendar: calendar).isEmpty)
    let daytime = FeedSchedule(quiet: true, startHour: 9, endHour: 17)
    XCTAssertTrue(daytime.isQuiet(at: hour(9), calendar: calendar))
    XCTAssertFalse(daytime.isQuiet(at: hour(17), calendar: calendar))
  }

  #if os(macOS)
    @MainActor func testIsolatedPasteboard() async throws {
      let board = NSPasteboard.withUniqueName()
      let store = Store()
      defer {
        store.listen(false, pasteboard: board)
        board.releaseGlobally()
      }
      board.setString("https://vimeo.com/123", forType: .string)
      store.listen(true, pasteboard: board)
      try await Task.sleep(for: .milliseconds(1200))
      XCTAssertTrue(store.inbox.isEmpty)
      let privateType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
      board.declareTypes([.string, privateType], owner: nil)
      board.setData(Data(), forType: privateType)
      board.setString("https://vimeo.com/456", forType: .string)
      try await Task.sleep(for: .milliseconds(1200))
      XCTAssertTrue(store.inbox.isEmpty)
      board.clearContents()
      board.setString("https://youtu.be/aqz-KE-bpKQ", forType: .string)
      for _ in 0..<30 where store.inbox.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
      XCTAssertEqual(store.inbox.map(\.videoID), ["aqz-KE-bpKQ"])
      store.listen(false, pasteboard: board)
      board.clearContents()
      board.setString("https://vimeo.com/789", forType: .string)
      try await Task.sleep(for: .milliseconds(1200))
      XCTAssertEqual(store.inbox.count, 1)
    }

    @MainActor func testMonitor() {
      let store = Store()
      XCTAssertNotEqual(store.library.watching, true)
      store.library.siteRules = [
        "youtube.com": SiteRule(include: "watch", exclude: "shorts"),
        "bilibili.com": SiteRule(intake: .ignore),
      ]
      store.collect(
        "https://www.youtube.com/watch?v=aqz-KE-bpKQ\nhttps://www.youtube.com/watch?v=aqz-KE-bpKQ\nhttps://www.bilibili.com/video/BV1\nhttps://www.youtube.com/shorts/abcdef01234\nhttps://example.org/movie.mp4"
      )
      XCTAssertEqual(store.inbox.count, 1)
      XCTAssertTrue(store.library.jobs.isEmpty)
      store.library.siteRules = ["vimeo.com": SiteRule(profile: .hd, rate: 10, intake: .automatic)]
      store.collect("https://vimeo.com/1084537\nhttps://vimeo.com/channels/staffpicks")
      XCTAssertEqual(store.library.jobs.count, 1)
      XCTAssertEqual(store.library.jobs.first?.rateLimit, 10)
      XCTAssertEqual(store.library.jobs.first?.profile, .hd)
    }
    func testSameSiteCollection() throws {
      let url = try XCTUnwrap(URL(string: "https://vimeo.com/channels/staffpicks"))
      let json =
        #"{"entries":[{"id":"123","url":"https://vimeo.com/123","duration":141},{"id":"123","url":"https://vimeo.com/123"},{"id":"555","url":"https://example.org/555"}]}"#
      let rows = try ChannelList.entries(
        JSONDecoder().decode(MediaInfo.self, from: Data(json.utf8)), source: url)
      XCTAssertEqual(rows.count, 1)
      var feed = Feed(url: url, title: "短片", approved: true, collection: true, automatic: true)
      XCTAssertTrue(feed.ingest(rows).isEmpty)
      let fresh = Entry(id: "124", link: URL(string: "https://vimeo.com/124"))
      XCTAssertEqual(feed.ingest([fresh] + rows).first?.source, fresh.link)
      XCTAssertTrue(feed.ingest([fresh]).isEmpty)
    }
    func testHLSAndAudioDownload() async throws {
      let url = try XCTUnwrap(URL(string: "http://127.0.0.1:39671/lesson.m3u8"))
      for profile in [Profile.original, .audio] {
        var job = Job.link(url, profile: profile, directory: nil)
        if profile == .audio { job.audioType = "mp3" }
        try FileManager.default.createDirectory(
          at: job.workspace, withIntermediateDirectories: true)
        let done = try await prepare(job)
        XCTAssertEqual(done.stage, .ready)
        XCTAssertEqual(done.file?.pathExtension, profile == .audio ? "mp3" : "mp4")
        XCTAssertEqual(done.duration, 4, accuracy: 0.2)
      }
    }
    func testCompatibleFormatsByHeight() throws {
      let payload = """
        {"formats":[
          {"format_id":"2","ext":"mp4","height":720,"vcodec":"avc1.4d"},
          {"format_id":"3","ext":"mp4","height":720,"vcodec":"av01.01"},
          {"format_id":"4","ext":"mp4","height":1080,"vcodec":"hvc1"},
          {"format_id":"5","ext":"mp4","height":1080,"vcodec":"av01.01"},
          {"format_id":"6","ext":"mp4","height":2160,"vcodec":"av01.01"},
          {"format_id":"7","ext":"mp4","height":2160,"vcodec":"avc1","has_drm":true}
        ]}
        """
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      let media = try decoder.decode(MediaInfo.self, from: Data(payload.utf8))
      XCTAssertEqual(media.choices.compactMap(\.formatId), ["6", "4", "2"])
    }
    func testCompatibleCopy() async throws {
      let url = try XCTUnwrap(URL(string: "http://127.0.0.1:39671/clip.mp4"))
      let (raw, _) = try await URLSession.shared.download(from: url)
      let source = raw.appendingPathExtension("mp4")
      try FileManager.default.moveItem(at: raw, to: source)
      defer { try? FileManager.default.removeItem(at: source) }
      let copy = try await ExportFormat.compatibleCopy(source)
      defer { try? FileManager.default.removeItem(at: copy) }
      XCTAssertNotEqual(source, copy)
      let originalDuration = try await probe(source)
      let convertedDuration = try await probe(copy)
      XCTAssertEqual(convertedDuration, originalDuration, accuracy: 0.1)
    }
    func testLoginMessage() {
      let message = WebMedia.error("The web client only works when logged-in", code: 1)
      XCTAssertTrue(message.localizedDescription.contains("Cookie"))
    }
    func testConversion() async throws {
      let input = try XCTUnwrap(URL(string: "http://127.0.0.1:39671/clip.mp4"))
      let (file, _) = try await URLSession.shared.download(from: input)
      let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let local = dir.appendingPathComponent("source.mp4")
      try FileManager.default.moveItem(at: file, to: local)
      for kind in ExportFormat.allCases {
        let dest = dir.appendingPathComponent("movie." + kind.rawValue)
        try await kind.convert(local, to: dest)
        XCTAssertGreaterThan(try dest.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 1024)
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffprobe")
        let pipe = Pipe()
        probe.standardOutput = pipe
        probe.arguments = [
          "-v", "error", "-show_entries", "format=duration", "-of",
          "default=noprint_wrappers=1:nokey=1", dest.path,
        ]
        try probe.run()
        probe.waitUntilExit()
        let raw = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let duration = try XCTUnwrap(Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(duration, 4, accuracy: 0.15)
      }
    }
  #endif
}
