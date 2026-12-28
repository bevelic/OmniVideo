import WebKit
import XCTest

@testable import OmniVideo

final class DeliveryTests: XCTestCase {
  func testPlatformNames() throws {
    let names = [
      "youtube.com": "(3) 夜景 - YouTube",
      "bilibili.com": "夜景_哔哩哔哩_bilibili",
      "douyin.com": "夜景 - 抖音",
      "xiaohongshu.com": "夜景 - 小红书",
      "instagram.com": "Studio on Instagram: \"夜景\"",
      "x.com": "X 上的 摄影师：“夜景” / X",
      "tiktok.com": "夜景 #摄影 | TikTok",
      "vimeo.com": "夜景 on Vimeo",
      "twitch.tv": "夜景 - Twitch",
      "reddit.com": "夜景 : r/video",
      "weibo.com": "夜景 - 微博",
      "youku.com": "夜景-教育-高清完整正版视频在线观看-优酷",
      "facebook.com": "6.5 万次播放 · 1,319 个心情 | 夜景 | Facebook",
      "soundcloud.com": "Stream 夜景 | Listen online for free on SoundCloud",
      "dailymotion.com": "夜景─影片 Dailymotion",
      "pinterest.com": "[Видео] 夜景",
    ]
    XCTAssertEqual(Set(names.keys), Set(Platform.catalog.map(\.id)))
    for site in Platform.catalog {
      XCTAssertEqual(MediaName.clean(names[site.id], site: site), "夜景", site.id)
      XCTAssertEqual(try LoginSession.entry(site.host).host, site.host)
    }
    let source = try XCTUnwrap(URL(string: "https://youtu.be/aqz-KE-bpKQ?t=90"))
    let job = Job.link(source, profile: .original, directory: nil, title: "航拍 4K EP.03 - YouTube")
    XCTAssertEqual(job.fileStem, "航拍 4K EP.03 · YouTube [aqz-KE-bpKQ]")
    var custom = job
    custom.title = "月光/夜景"
    custom.customTitle = true
    XCTAssertEqual(custom.fileStem, "月光_夜景")
    XCTAssertEqual(
      MediaName.clean("%25E5%25A4%259C%25E6%2599%25AF https://example.com/long", site: nil), "夜景")
    XCTAssertNil(MediaName.clean("b3023ed58fb44a96ecf5715a", site: nil))
    XCTAssertNil(MediaName.clean("https://cdn.example.org/file.mp4", site: nil))
    XCTAssertNil(MediaName.clean("�", site: nil))
  }

  func testProxyChangeKeepsCurrentLoginState() {
    var draft = Access()
    draft.mode = .http
    draft.host = "127.0.0.1"
    draft.browserLogins = ["previous.example.org"]
    var current = Access()
    current.sites["x.com"] = .cookies
    current.browserLogins = ["x.com"]
    current.cloudPlans = ["www.youtube.com": CloudPlan(minutes: 30)]
    let updated = current.applyingProxy(from: draft)
    XCTAssertEqual(updated.mode, .http)
    XCTAssertEqual(updated.sites, current.sites)
    XCTAssertEqual(updated.browserLogins, current.browserLogins)
    XCTAssertEqual(updated.cloudPlans, current.cloudPlans)
  }

  @MainActor func testVimeoPlayerSettingsAreNotTheVideoTitle() async throws {
    var config = WebPage.Configuration()
    config.websiteDataStore = .nonPersistent()
    let page = WebPage(configuration: config)
    let url = URL(string: "https://vimeo.com/76979871")!
    let html = """
      <html><head><meta property="og:title" content="海边的清晨"></head>
      <body><header><h1>Settings</h1></header><video title="Player" preload="none"></video></body></html>
      """
    for try await _ in page.load(html: html, baseURL: url) {}
    let media = try await BrowserMedia.inspect(page, source: url)
    XCTAssertEqual(media.title, "海边的清晨")
  }

  @MainActor func testSeparateMediaTitlesAndScopedRecommendations() async throws {
    var config = WebPage.Configuration()
    config.websiteDataStore = .nonPersistent()
    let page = WebPage(configuration: config)
    let url = URL(string: "https://studio.example.org/course")!
    let html = """
      <html><title>摄影教程</title>
      <meta property="og:video" content="https://studio.example.org/recommended.mp4">
      <script type="application/ld+json">{"@type":"VideoObject","contentUrl":"https://studio.example.org/trailer.mp4","name":"课程预告"}</script>
      <body><article>
        <video title="光圈" preload="none" src="/one.mp4"></video>
        <figure><video preload="none"><source src="/two.mp4"></video><figcaption>快门</figcaption></figure>
      </article><article><video preload="none" src="/other.mp4"></video></article>
      </body></html>
      """
    for try await _ in page.load(html: html, baseURL: url) {}
    let media = try await BrowserMedia.inspect(page, source: url)
    XCTAssertEqual(media.urls.map(\.lastPathComponent), ["one.mp4", "two.mp4"])
    XCTAssertEqual(media.urls.compactMap { media.titlesByURL[$0] }, ["光圈", "快门"])
  }

  @MainActor func testCurrentPostIgnoresRecommendations() async throws {
    var config = WebPage.Configuration()
    config.websiteDataStore = .nonPersistent()
    let page = WebPage(configuration: config)
    let url = URL(string: "https://x.com/photography/status/150001")!
    let html = """
      <html><title>X</title><body><article><span data-testid="tweetText">街头夜景</span><video></video></article>
      <article><span data-testid="tweetText">推荐视频</span><video></video></article>
      <script>
      const clips=document.querySelectorAll('video')
      for(let i=0;i<2;i++) {
        clips[i].__reactFiberTest={memoizedProps:{progressiveSrc:'https://video.twimg.com/vid/1236x720/clip'+i+'.mp4',tweet:{rest_id:String(150001+i)}}}
      }
      </script></body></html>
      """
    for try await _ in page.load(html: html, baseURL: url) {}
    let media = try await BrowserMedia.inspect(page, source: url)
    XCTAssertEqual(media.title, "街头夜景")
    XCTAssertEqual(media.urls.map(\.lastPathComponent), ["clip0.mp4"])
  }

  func testSmartNameOnDisk() async throws {
    let url = URL(string: "http://127.0.0.1:39671/clip.mp4")!
    var job = Job.link(url, profile: .original, directory: nil, title: "街头夜景 / X")
    job.sourceSite = "x.com"
    let (data, _) = try await URLSession.shared.data(from: url)
    try FileManager.default.createDirectory(at: job.workspace, withIntermediateDirectories: true)
    try data.write(to: job.staging)
    let ready = try await prepare(job)
    let file = try XCTUnwrap(ready.file)
    XCTAssertEqual(file.lastPathComponent, "街头夜景 · X.mp4")
    XCTAssertEqual(try Data(contentsOf: file), data)
    var renamed = ready
    renamed.customTitle = true
    renamed.title = "夜景.MP4"
    XCTAssertEqual(renamed.fileStem, "夜景")
  }

  @MainActor func testTabsKeepSeparateStateAndCloseLast() {
    let tabs = BrowserTabs()
    let first = tabs.active
    first.address = "https://vimeo.com/"
    tabs.open()
    let second = tabs.active
    XCTAssertFalse(first.page === second.page)
    tabs.select(first)
    XCTAssertEqual(tabs.active.address, "https://vimeo.com/")
    tabs.close(first)
    XCTAssertTrue(tabs.active === second)
    tabs.close(second)
    XCTAssertEqual(tabs.items.count, 1)
    XCTAssertEqual(tabs.active.address, "")
  }

  @MainActor func testBrowserSessionScope() async throws {
    func cookie(_ name: String, _ domain: String) throws -> HTTPCookie {
      try XCTUnwrap(
        HTTPCookie(properties: [
          .name: name, .domain: domain, .value: "fixture", .path: "/", .secure: "TRUE",
        ]))
    }
    let session = WKWebsiteDataStore.nonPersistent()
    let store = session.httpCookieStore
    defer { withExtendedLifetime(session) {} }
    let login = try cookie("auth_token", ".x.com")
    await store.setCookie(login)
    await store.setCookie(try cookie("other", ".example.org"))
    let list = await store.allCookies()
    let jar = try LoginSession.jar(list, host: "x.com")
    XCTAssertEqual(CookieImport.count(jar), 1)
    XCTAssertFalse(jar.contains("other"))
    XCTAssertThrowsError(try LoginSession.jar([cookie("guest", "x.com")], host: "x.com"))
    XCTAssertThrowsError(try LoginSession.jar(list, host: "notx.com"))
    XCTAssertThrowsError(try LoginSession.entry("user@host.org"))
    let config = LocalConfig(
      folder: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    try config.save(jar, as: "site/x.com")
    var access = Access()
    access.sites["x.com"] = .cookies
    let url = URL(string: "https://x.com/")!
    XCTAssertTrue(
      try LoginSession.restoredCookies(for: url, access: access, config: config).isEmpty)
    access.browserLogins = ["x.com"]
    let cookies = try LoginSession.restoredCookies(for: url, access: access, config: config)
    XCTAssertEqual(cookies.count, 1)
    XCTAssertEqual(cookies.first?.isHTTPOnly, true)
    XCTAssertEqual(cookies.first?.isSecure, true)
    access.sites["x.com"] = .cloud
    XCTAssertTrue(
      try LoginSession.restoredCookies(for: url, access: access, config: config).isEmpty)
  }

  @MainActor func testClearBrowserLoginForOneSite() async throws {
    let host = "studio.example.org"
    let other = "archive.example.net"
    func mock(_ domain: String) throws -> HTTPCookie {
      try XCTUnwrap(
        HTTPCookie(properties: [
          .name: "session", .domain: domain, .path: "/", .secure: "TRUE", .value: "fixture",
        ]))
    }
    await LoginSession.replaceBrowserCookies([try mock(host)], host: host)
    await LoginSession.replaceBrowserCookies([try mock(other)], host: other)
    await LoginSession.replaceBrowserCookies([], host: host)
    let cookies = await LoginSession.browser.httpCookieStore.allCookies()
    XCTAssertTrue(LoginSession.scoped(cookies, host: host).isEmpty)
    XCTAssertEqual(LoginSession.scoped(cookies, host: other).count, 1)
    await LoginSession.replaceBrowserCookies([], host: other)
  }

  func testServerChangeResetsPassword() {
    var item = WebDAVTarget(
      name: "工作室", address: "https://nas.example.org/dav/", username: "lens", password: "fixture")
    item.changeAddress(to: "https://nas.example.org:443/dav/video/")
    XCTAssertEqual(item.password, "fixture")
    item.changeAddress(to: "https://nas.example.org:8443/dav/")
    XCTAssertTrue(item.password.isEmpty)
    item.password = "fixture"
    item.changeAddress(to: "https://backup.example.org:8443/dav/")
    XCTAssertTrue(item.password.isEmpty)
  }

  func testWebDAVSettingsStayPrivate() throws {
    let config = LocalConfig(
      folder: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    var target = WebDAVTarget(
      name: "工作室", address: "https://storage.example.org/视频", username: "lens", password: "harbor")
    try target.save(config: config)
    XCTAssertEqual(try WebDAVTarget.find(target.id, config: config).name, target.name)
    XCTAssertEqual(WebDAVTarget.id(target.reference), target.id)
    XCTAssertFalse(String(decoding: target.reference, as: UTF8.self).contains(target.password))
    XCTAssertTrue(try target.endpoint().hasDirectoryPath)
    for address in [
      "http://storage.example.org", "https://user:pw@example.org",
      "https://example.org/path?token=data", "file:///tmp/",
    ] {
      target.address = address
      XCTAssertThrowsError(try target.endpoint())
    }
    try target.save(removing: true, config: config)
    XCTAssertThrowsError(try WebDAVTarget.find(target.id, config: config))
  }

  func testUploadMediaAndSubtitle() async throws {
    let endpoint = "http://127.0.0.1:39671/dav/"
    var target = WebDAVTarget(name: "工作室", address: endpoint, username: "lens", password: "harbor")
    try await target.test()
    var job = Job(
      source: URL(string: "https://video.twimg.com/file.mp4")!, title: "夜景", profile: .original,
      directory: target.reference)
    job.sourceSite = "x.com"
    job.folder = job.id.uuidString
    job.local = job.folder + "/夜景.mp4"
    let file = try XCTUnwrap(job.file)
    try FileManager.default.createDirectory(at: job.workspace, withIntermediateDirectories: true)
    try Data("clip".utf8).write(to: file)
    try Data("caption".utf8).write(to: job.workspace.appendingPathComponent("字幕.srt"))
    for _ in 0..<2 {
      let result = try await target.upload(job)
      XCTAssertEqual(result, "工作室 / 夜景 · X.mp4")
    }
    for (ext, text) in [("mp4", "clip"), ("srt", "caption")] {
      let url = try target.endpoint().appendingPathComponent(job.folder).appendingPathComponent(
        "夜景 · X." + ext)
      var request = URLRequest(url: url)
      request.setValue(
        "Basic " + Data("lens:harbor".utf8).base64EncodedString(),
        forHTTPHeaderField: "Authorization")
      let (bytes, _) = try await URLSession.shared.data(for: request)
      XCTAssertEqual(String(decoding: bytes, as: UTF8.self), text)
    }
    try Data("differing".utf8).write(to: file)
    do {
      _ = try await target.upload(job)
      XCTFail("同名文件应保留")
    } catch let error as Problem { XCTAssertTrue(error.localizedDescription.contains("同名")) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    target.address = endpoint + "redirect/"
    do {
      try await target.test()
      XCTFail("应拒绝重定向")
    } catch let error as Problem { XCTAssertTrue(error.localizedDescription.contains("302")) }
    target.address = endpoint
    target.password = "expired"
    do {
      try await target.test()
      XCTFail("错误凭据不能通过")
    } catch let error as Problem { XCTAssertTrue(error.localizedDescription.contains("401")) }
  }
}
