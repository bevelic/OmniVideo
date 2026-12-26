import AVFoundation
import XCTest

@testable import OmniVideo

final class Workflow: XCTestCase {
  let base = URL(string: "http://127.0.0.1:39671")!
  func testAccess() throws {
    XCTAssertEqual(try Access.domain(" WWW.Example.org "), "www.example.org")
    XCTAssertThrowsError(try Access.domain("example.org:443/"))
    XCTAssertNil(try Access().proxyURL())
    XCTAssertEqual(try Access(mode: .direct).proxyURL(), "")
    XCTAssertEqual(
      try Access(mode: .socks, host: "127.0.0.1", port: "1080").proxyURL(),
      "socks5://127.0.0.1:1080")
    XCTAssertThrowsError(try Access(mode: .http, host: "127.0.0.1", port: "0").configuration())
    let cookie = "#HttpOnly_.example.org\tTRUE\t/\tFALSE\t0\tsession\tlocal"
    let expired = "www.example.org\tFALSE\t/\tTRUE\t1\told\tgone"
    let scoped = try Access.cookies(cookie + "\r\n" + expired, host: "www.example.org")
    XCTAssertTrue(scoped.contains("www.example.org\tFALSE\t/\tTRUE\t0\tsession\tlocal"))
    XCTAssertFalse(scoped.contains("gone"))
    XCTAssertThrowsError(try Access.cookies(cookie, host: "badexample.org"))
    XCTAssertThrowsError(try Access.cookies(expired, host: "www.example.org"))
    var request = URLRequest(url: URL(string: "https://www.example.org/download")!)
    request.setValue("local", forHTTPHeaderField: "X-API-Key")
    let task = URLSession.shared.dataTask(with: request)
    defer { task.cancel() }
    XCTAssertNil(
      RedirectGuard.checked(task, URLRequest(url: URL(string: "https://cdn.example.org/download")!))
    )
    XCTAssertNotNil(RedirectGuard.checked(task, request))
  }
  func testSubscriptionConsent() throws {
    let channel = try feedURL(URL(string: "https://www.youtube.com/channel/UCabc")!)
    var feed = Feed(url: channel, title: "Blender", automatic: true)
    let short = URL(string: "https://youtu.be/aqz-KE-bpKQ")!
    let full = URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ")!
    XCTAssertEqual(short.mediaKey, full.mediaKey)
    XCTAssertNil(URL(string: "https://www.youtube.com.example.org/watch?v=aqz-KE-bpKQ")?.videoID)
    let item = Entry(id: "latest", title: "Big Buck Bunny", link: short)
    XCTAssertNil(feed.download(for: item))
    feed.approved = true
    feed.rateLimit = 5
    XCTAssertTrue(feed.ingest([Entry(id: "earlier")]).isEmpty)
    let jobs = feed.ingest([item])
    #if os(macOS)
      XCTAssertEqual(jobs.count, 1)
      XCTAssertEqual(jobs.first?.rateLimit, 5)
      XCTAssertEqual(jobs.first?.sourceApproved, true)
    #else
      XCTAssertTrue(jobs.isEmpty)
    #endif
    XCTAssertTrue(feed.ingest([item]).isEmpty)
  }
  func testDestinationConflict() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var job = Job(
      source: base, title: "../曝光:设置", profile: .original, directory: nil, folder: "北岸影像")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    job.directory = try makeBookmark(root)
    try FileManager.default.createDirectory(at: job.workspace, withIntermediateDirectories: true)
    job.local = job.id.uuidString + "/clip.mp4"
    let file = try XCTUnwrap(job.file)
    try Data("media".utf8).write(to: file)
    try Data("caption".utf8).write(to: job.workspace.appendingPathComponent("字幕.srt"))
    let output = URL(fileURLWithPath: try deliver(job))
    XCTAssertEqual(
      try Data(contentsOf: output.deletingPathExtension().appendingPathExtension("srt")),
      Data("caption".utf8))
    XCTAssertEqual(try deliver(job), output.path)
    XCTAssertTrue(output.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"))
    try Data("existing".utf8).write(to: output)
    XCTAssertThrowsError(try deliver(job))
    XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "existing")
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "media")
  }
  func testChapterAnchors() async throws {
    let cues = [
      Cue(id: 1, start: 2, end: 4, text: "调整白平衡"), Cue(id: 2, start: 210, end: 211, text: "锁定曝光"),
    ]
    let items = try await Intelligence.highlights(cues, model: false)
    XCTAssertEqual(items.map(\.start), [2, 210])
    XCTAssertEqual(items.map(\.text), cues.map(\.text))
  }
  func testOfflineCut() async throws {
    let tail = try await Intelligence.plan("截取后 1 分钟", duration: 95)
    XCTAssertEqual(tail.start, 35)
    let track = try await Intelligence.plan("提取 1.5 到 3 秒音频", duration: 4)
    XCTAssertTrue(track.audio)
    XCTAssertEqual(track.start, 1.5)
    XCTAssertEqual(track.end, 3)
    XCTAssertThrowsError(try Intelligence.explicitCut("截取前30秒", duration: 5))
    XCTAssertNil(try Intelligence.explicitCut("删除前30秒", duration: 60))
  }
  func testTimeline() {
    let track = "1\n00:00:00,200 --> 00:00:02,000\n测光\n\n2\n00:00:02,000 --> 00:00:04,000\n曝光\n"
    let cues = Cue.parse(track)
    XCTAssertEqual(cues.count, 2)
    let clipped = Cue.parse(Cue.trim(cues, from: 1, to: 3))
    XCTAssertEqual(clipped.first?.start, 0)
    XCTAssertEqual(Cue.parse(Cue.trim(cues, from: 1, to: 3, speed: 2)).last?.end, 1)
    XCTAssertEqual(clipped.last?.end, 2)
    XCTAssertEqual(clipped.last?.text, "曝光")
  }
  func testFormat() {
    let vtt = "WEBVTT\n\n00:00:00.100 --> 00:00:01.000\n北岸影像\n"
    let srt = core(1, vtt)
    XCTAssertTrue(srt.contains("00:00:00,100"))
    XCTAssertTrue(
      core(2, srt, srt.replacingOccurrences(of: "北岸影像", with: "North")).contains("North"))
    XCTAssertFalse(core(0, "../北岸:影像").contains("/"))
    XCTAssertNil(webURL("file:///etc"))
    XCTAssertNil(webURL("https://a:b@host"))
    XCTAssertTrue(youtube(URL(string: "https://m.youtube.com/watch?v=x")!))
    XCTAssertTrue(core(3, String(repeating: "视频", count: 4000)).contains("\u{1e}"))
  }
  func testGap() throws {
    var feed = Feed(url: base, title: "摄影")
    feed.seen = ["0"]
    let recent = (0...125).reversed().map { Entry(id: String($0)) }
    let merged = try feed.catchUp(Array(recent.prefix(15)), archive: recent)
    XCTAssertEqual(merged.count, 125)
    XCTAssertEqual(Set(merged.map(\.id)).count, 125)
    XCTAssertThrowsError(try feed.catchUp([], archive: Array(recent.dropLast())))
  }
  func testDiscovery() throws {
    var f = Feed(url: base, title: "摄影", automatic: true)
    let list = (0..<125).map {
      Entry(
        id: String($0), title: "曝光补偿", enclosure: base.appendingPathComponent("\($0).mp4"),
        seconds: 600)
    }
    XCTAssertTrue(f.ingest([Entry(id: "past")]).isEmpty)
    XCTAssertEqual(f.ingest(list).count, 125)
    XCTAssertTrue(f.ingest(list.reversed()).isEmpty)
    f.minimum = 5
    XCTAssertTrue(f.ingest([Entry(id: "pending", enclosure: base)]).isEmpty)
    XCTAssertEqual(f.ingest([Entry(id: "pending", enclosure: base, seconds: 600)]).count, 1)
    let channel = try feedURL(URL(string: "https://www.youtube.com/channel/UCabc")!)
    XCTAssertTrue(channel.absoluteString.contains("channel_id=UCabc"))
    var yt = Feed(url: channel, title: "频道", automatic: true, history: true)
    XCTAssertTrue(yt.ingest(list).isEmpty)
    let xml =
      "<feed><entry><id>abc</id><title>桥</title><link href=\"https://example.com/m\"/></entry></feed>"
    XCTAssertEqual(try Reader().read(Data(xml.utf8)).first?.title, "桥")
    XCTAssertThrowsError(try Reader().read(Data("bad".utf8)))
  }
  #if os(macOS)
    func testWebPage() async throws {
      let job = Job(
        source: base.appendingPathComponent("lesson.html"), title: "摄影", profile: .original,
        webpage: true)
      try FileManager.default.createDirectory(at: job.workspace, withIntermediateDirectories: true)
      let done = try await prepare(job)
      XCTAssertEqual(done.duration, 4, accuracy: 0.1)
    }
  #endif
  func testBatch() {
    let list = (0..<1000).map {
      Job(source: base.appendingPathComponent("\($0).mp4"), title: "摄影课", profile: .original)
    }
    var index = BatchIndex([])
    let start = Date()
    XCTAssertEqual((list + list).filter { index.include($0) }.count, 1000)
    print("Batch 2000", Date().timeIntervalSince(start))
    var alternate = list[0]
    alternate.profile = .audio
    XCTAssertTrue(index.include(alternate))
  }
  @MainActor func testFailure() async throws {
    let store = Store()
    await store.start(
      database: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    let missing = Job(
      source: base.appendingPathComponent("missing.mp4"), title: "已撤回的影片", profile: .original)
    store.add([missing])
    for _ in 0..<100 {
      if store.library.jobs.first?.stage == .failed { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTAssertEqual(store.library.jobs.first?.stage, .failed)
    XCTAssertTrue(store.library.jobs.first?.detail.contains("404") == true)
    XCTAssertNil(store.library.jobs.first?.file)
  }
  func testDatabase() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let db = try Storage(url: file)
    var library = Library()
    library.jobs = (0..<1000).map { Job(source: base, title: "摄影课 \($0)", profile: .original) }
    library.presets = [DownloadPreset(name: "随身听", profile: .audio, rate: 5)]
    let time = Date()
    try db.write(library)
    let reopened = try Storage(url: file).load()
    XCTAssertEqual(reopened.presets?.first?.profile, .audio)
    XCTAssertEqual(reopened.presets?.first?.rate, 5)
    XCTAssertEqual(reopened.jobs.map(\.id), library.jobs.map(\.id))
    print("SQLite 1000 tasks save and reopen", Date().timeIntervalSince(time))
  }
  @MainActor func testRoundTrip() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let target = root.appendingPathComponent("db.sqlite")
    let s = Store()
    await s.start(database: target)
    XCTAssertFalse(s.loading)
    let folder = try makeBookmark(root)
    let feed = Feed(
      url: base.appendingPathComponent("feed.xml"), title: "摄影", automatic: true, history: true,
      wifi: false, directory: folder)
    s.saveFeed(feed)
    for _ in 0..<300 {
      if let state = s.library.jobs.first?.stage, [.ready, .failed].contains(state) { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    let job = try XCTUnwrap(s.library.jobs.first, s.library.feeds.first?.error ?? "")
    XCTAssertEqual(job.stage, .ready, job.detail)
    XCTAssertEqual(job.duration, 4, accuracy: 0.1)
    let output = try XCTUnwrap(job.delivered, job.detail)
    XCTAssertTrue(FileManager.default.fileExists(atPath: output))
    XCTAssertEqual(try deliver(job), output)
    s.add([job])
    XCTAssertEqual(s.library.jobs.count, 1)
    let file = try XCTUnwrap(job.file)
    let clip = root.appendingPathComponent("剪辑.mp4")
    try await render(file, to: clip, profile: .hd, range: 1...3)
    let length = try await probe(clip)
    XCTAssertEqual(length, 2, accuracy: 0.05)
    let fast = root.appendingPathComponent("fast.mp4")
    try await render(file, to: fast, profile: .mobile, range: 1...3, speed: 2)
    let fastLength = try await probe(fast)
    XCTAssertEqual(fastLength, 1, accuracy: 0.05)
    let audio = root.appendingPathComponent("片段.m4a")
    try await render(file, to: audio, profile: .audio)
    let audioLength = try await probe(audio)
    XCTAssertEqual(audioLength, 4, accuracy: 0.1)
    let saved = try Storage(url: target).load()
    XCTAssertEqual(saved.jobs.first?.stage, .ready)
    XCTAssertEqual(saved.feeds.first?.seen, ["studio"])
  }
}
