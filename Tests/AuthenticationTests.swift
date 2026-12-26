import XCTest

@testable import OmniVideo

final class AuthenticationTests: XCTestCase {
  private let host = "www.example.org"

  func testHeaderImportAndRejection() throws {
    let jar = try CookieImport.parse("Cookie: locale=zh; theme=blue==", host: host)
    XCTAssertEqual(CookieImport.count(jar), 2)
    XCTAssertTrue(jar.contains("www.example.org\tFALSE\t/\tTRUE\t0\ttheme\tblue=="))
    for text in ["Set-Cookie: a=b", "a=b; Path=/", "a=b\r\nAuthorization: auth", "a=b\nc=d", ""] {
      XCTAssertThrowsError(try CookieImport.parse(text, host: host))
    }
  }

  func testScopedJSON() throws {
    let list = """
      [{"name":"theme","value":"blue","domain":".example.org","expirationDate":1234.5},
       {"name":"wrong","value":"1","domain":"notexample.org"},
       {"name":"host","value":"1","domain":"example.org","hostOnly":true},
       {"name":"expired","value":"1","domain":".example.org","expires":1000},
       {"name":"partitioned","value":"1","domain":".example.org","partitionKey":{}},
       {"name":"path","value":"day","domain":"www.example.org","path":"/feed"}]
      """
    for text in [
      list, "{\"cookies\":" + list + "}", "{\"cookie_data\":{\"example.org\":" + list + "}}",
    ] {
      let result = try CookieImport.parse(text, host: host, now: 1000)
      XCTAssertEqual(CookieImport.count(result), 2)
      XCTAssertTrue(result.contains("\ttheme\tblue"))
      XCTAssertTrue(result.contains("\t/feed\tTRUE\t0\tpath\tday"))
      XCTAssertFalse(result.contains("expired"))
    }
  }

  func testCloudCompatibility() throws {
    let account = try CookieCloud(
      server: "https://cloud.example.org", uuid: "studio", password: "passphrase")
    let legacy =
      "U2FsdGVkX19hYmNkZWYxMnGGCwZpzL6od5hlkB3ftPqoVLWWJY/B/O4zajE5DhJq"
      + "QyxLY2CpKeGSPB7gNCmof9ImQZ2tCH/uVDKYWdeAnYt1RMXLq4c79MDhdy/e/l0b"
      + "vswqW2shxioanfuwSmSpsca9ZOgUd6nDoPday5UicvQ="
    let fixed =
      "QIerP2W6H59ZlgtGd5YXcxagM/O52CQJWW6AGkU2dclLR4CzHsTCyaIv+yJHRLIL"
      + "ClcVU8WD9wU9GAXxy3+YSv2TwY7e7+7rH3ZaYlOFJ3E1q8Q4GSQ9KCcuSfJSna4r"
      + "uhqEf6kYCEgq+8CaagfLrQ=="
    for (mode, blob) in [("legacy", legacy), ("aes-128-cbc-fixed", fixed)] {
      let data = try JSONEncoder().encode(["encrypted": blob, "crypto_type": mode])
      let jar = try account.decode(data, host: host)
      XCTAssertTrue(jar.contains("\ttheme\tblue"))
      XCTAssertThrowsError(try account.decode(data, host: "another.example.net"))
      let other = try CookieCloud(server: account.server, uuid: "studio", password: "changed")
      XCTAssertThrowsError(try other.decode(data, host: host))
    }
    XCTAssertThrowsError(try account.decode(Data("{}".utf8), host: host))
  }

  func testCloudEndpointAndSchedule() throws {
    for url in ["http://example.org", "https://a:b@example.org", "https://example.org/?a=1"] {
      XCTAssertThrowsError(try CookieCloud(server: url, uuid: "studio", password: "passphrase"))
    }
    XCTAssertThrowsError(
      try CookieCloud(server: "https://example.org", uuid: "../", password: "passphrase"))
    let start = Date()
    var plan = CloudPlan(minutes: 30, lastSuccess: start)
    XCTAssertFalse(plan.due(at: start.addingTimeInterval(1799)))
    XCTAssertTrue(plan.due(at: start.addingTimeInterval(1800)))
    plan.attempted = start.addingTimeInterval(1800)
    XCTAssertFalse(plan.due(at: start.addingTimeInterval(2099), onLoginFailure: true))
    XCTAssertTrue(plan.due(at: start.addingTimeInterval(2100), onLoginFailure: true))
    plan.minutes = 0
    XCTAssertFalse(plan.due(at: .distantFuture, onLoginFailure: true))
    XCTAssertFalse(plan.due(at: .distantFuture))
  }

  func testStatusRequiresPositiveEvidence() {
    func result(
      _ status: Int, _ text: String = "", sent: Bool = true, youtube: Bool = true,
      location: String? = nil
    ) -> String {
      SiteCheck.sessionStatus(
        code: status, sent: sent, youtube: youtube, location: location, body: Data(text.utf8))
    }
    let signedIn = #"{"LOGGED_IN": true}"#
    XCTAssertEqual(result(200, signedIn), "网页显示已登录")
    XCTAssertTrue(result(200, #"{"LOGGED_IN":false}"#).contains("未登录"))
    XCTAssertEqual(result(200, signedIn, sent: false), "未发送凭据")
    XCTAssertEqual(result(200, signedIn, youtube: false), result(200))
    XCTAssertFalse(result(200).contains("已登录"))
    XCTAssertEqual(result(401), result(302, location: "https://accounts.google.com/"))
    XCTAssertTrue(result(302, location: "https://example.org/").contains("未转发"))
    XCTAssertTrue(result(403).contains("拒绝"))
    XCTAssertTrue(result(429).contains("频繁"))
  }

  func testLocalPermissionsAndRemoval() throws {
    let fm = FileManager.default
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let config = LocalConfig(folder: dir)
    defer { try? fm.removeItem(at: dir) }
    let key = "network.json"
    let file = dir.appendingPathComponent(key)
    XCTAssertNil(try config.value(key))
    try config.save("first", as: key)
    try config.save("second", as: key)
    XCTAssertEqual(try config.read(key), "second")
    for (path, expected) in [(dir.path, 0o700), (file.path, 0o600)] {
      let info = try fm.attributesOfItem(atPath: path)
      XCTAssertEqual(info[.posixPermissions] as? Int, expected)
    }
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    XCTAssertThrowsError(try config.read(key))
    try config.save(nil, as: key)
    XCTAssertNil(try config.value(key))
    try config.save("original", as: CookieCloud.configName)
    try fm.createSymbolicLink(
      at: file, withDestinationURL: dir.appendingPathComponent(CookieCloud.configName))
    XCTAssertThrowsError(try config.value(key))
    try config.save("replacement", as: key)
    XCTAssertEqual(try config.read(CookieCloud.configName), "original")
  }

  #if os(macOS)
    func testWebsiteCredentialHandoff() throws {
      let fm = FileManager.default
      let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let config = LocalConfig(folder: folder.appendingPathComponent("settings"))
      defer { try? fm.removeItem(at: folder) }
      let target = try XCTUnwrap(URL(string: "https://www.example.org/watch"))
      let other = try XCTUnwrap(URL(string: "https://media.example.org/watch"))
      let content = try CookieImport.parse("theme=blue", host: host)
      try config.save(content, as: "site/" + host)
      for kind in [Access.Kind.cloud, .cookies] {
        let access = Access(sites: [host: kind])
        let args = try WebMedia.cookieArguments(
          for: target, access: access, in: folder, config: config)
        XCTAssertEqual(args.first, "--cookies")
        let file = try XCTUnwrap(args.last)
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), content)
        XCTAssertEqual(try fm.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600)
        try fm.removeItem(atPath: file)
        XCTAssertTrue(
          try WebMedia.cookieArguments(for: other, access: access, in: folder, config: config)
            .isEmpty)
      }
      try config.save("studio", as: "site/" + host)
      for kind in [Access.Kind.api, .bearer] {
        let access = Access(sites: [host: kind])
        XCTAssertTrue(
          try WebMedia.cookieArguments(for: target, access: access, in: folder, config: config)
            .isEmpty)
      }
      XCTAssertTrue(
        needsAuthentication(WebMedia.error("HTTP Error 401", code: 1).localizedDescription))
    }
  #endif

  func testPlatformRoutesAndQueueGroups() throws {
    for site in Platform.catalog {
      XCTAssertEqual(site.home.authHost, site.host)
    }
    let short = try XCTUnwrap(URL(string: "https://youtu.be/abcdefghijk"))
    XCTAssertEqual(short.authHost, "www.youtube.com")
    var job = Job(source: short, title: "官方音乐视频", profile: .original)
    job.stage = .failed
    job.detail = "站点要求登录。请在“网络与认证”导入该站点的有效 Cookie 后重试。"
    XCTAssertTrue(job.needsLogin)
    XCTAssertEqual(job.queueGroup, .failed)
    job.detail = "HTTP 401"
    XCTAssertTrue(job.needsLogin)
    job.detail = "HTTP 429"
    XCTAssertFalse(job.needsLogin)
    job.stage = .exporting
    XCTAssertEqual(job.queueGroup, .failed)
    job.detail = ""
    XCTAssertEqual(job.queueGroup, .running)
    job.stage = .paused
    XCTAssertEqual(job.queueGroup, .paused)
    job.stage = .ready
    XCTAssertEqual(job.queueGroup, .saved)
  }
}
