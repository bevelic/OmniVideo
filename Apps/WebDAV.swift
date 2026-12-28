import CryptoKit
import Foundation

struct WebDAVTarget: Identifiable, Codable, Sendable {
  var id = UUID()
  var name = ""
  var address = ""
  var username = ""
  var password = ""
  private static let key = "destinations.json"
  private static let prefix = "omnivideo:dav:"
  var reference: Data { Data((Self.prefix + id.uuidString).utf8) }

  static func id(_ data: Data?) -> UUID? {
    guard let data, data.starts(with: prefix.utf8), data.count == prefix.utf8.count + 36 else {
      return nil
    }
    return UUID(uuidString: String(decoding: data.dropFirst(prefix.count), as: UTF8.self))
  }

  static func all(_ config: LocalConfig = .shared) throws -> [Self] {
    guard let text = try config.value(key) else { return [] }
    return try JSONDecoder().decode([Self].self, from: Data(text.utf8))
  }

  static func find(_ id: UUID, config: LocalConfig = .shared) throws -> Self {
    guard let item = try all(config).first(where: { $0.id == id }) else {
      throw Problem("WebDAV 配置已移除，请重新选择保存位置。")
    }
    return item
  }

  func save(removing: Bool = false, config: LocalConfig = .shared) throws {
    var items = try Self.all(config).filter { $0.id != id }
    if !removing {
      _ = try endpoint()
      guard
        !items.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame })
      else { throw Problem("已有同名位置，请修改名称。") }
      items.append(self)
    }
    let data = try JSONEncoder().encode(items)
    try config.save(items.isEmpty ? nil : String(decoding: data, as: UTF8.self), as: Self.key)
  }

  mutating func changeAddress(to next: String) {
    let oldURL = URL(string: address)
    let newURL = URL(string: next)
    if oldURL?.host?.lowercased() != newURL?.host?.lowercased()
      || oldURL?.scheme?.lowercased() != newURL?.scheme?.lowercased()
      || (oldURL?.port ?? 443) != (newURL?.port ?? 443)
    {
      password = ""
    }
    address = next
  }

  func endpoint() throws -> URL {
    #if DEBUG
      let development =
        address.hasPrefix("http://127.0.0.1:") && URL(string: address)?.host == "127.0.0.1"
    #else
      let development = false
    #endif
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let url = URL(string: address), let host = url.host, !host.isEmpty,
      url.scheme == "https" || development,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
      !username.contains(":"), !username.isEmpty || password.isEmpty
    else { throw Problem("填写名称和 HTTPS 文件夹地址，账号与密码请单独填写。") }
    return url.hasDirectoryPath ? url : url.appendingPathComponent("", isDirectory: true)
  }

  private func makeSession(wifi: Bool = false) throws -> URLSession {
    let config = try Access.current.configuration()
    config.allowsExpensiveNetworkAccess = !wifi
    config.allowsCellularAccess = !wifi
    config.timeoutIntervalForRequest = 45
    return URLSession(configuration: config, delegate: CookieCloud.NoRedirect(), delegateQueue: nil)
  }

  private func request(_ method: String, _ url: URL) -> URLRequest {
    var result = URLRequest(url: url)
    result.httpMethod = method
    if !username.isEmpty {
      result.setValue(
        "Basic " + Data((username + ":" + password).utf8).base64EncodedString(),
        forHTTPHeaderField: "Authorization")
    }
    if method == "PROPFIND" {
      result.setValue("0", forHTTPHeaderField: "Depth")
      result.setValue("application/xml", forHTTPHeaderField: "Content-Type")
      result.httpBody = Data(
        #"<propfind xmlns="DAV:"><prop><resourcetype/></prop></propfind>"#.utf8)
    } else if method == "PUT" {
      result.setValue("*", forHTTPHeaderField: "If-None-Match")
      result.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    }
    return result
  }

  private func checked(_ response: URLResponse, allow: [Int]) throws -> HTTPURLResponse {
    guard let result = response as? HTTPURLResponse else { throw Problem("WebDAV 没有返回 HTTP 响应。") }
    if allow.contains(result.statusCode) { return result }
    let reason: String
    switch result.statusCode {
    case 300..<400: reason = "请填写重定向后的 HTTPS 文件夹地址。"
    case 401, 403: reason = "请检查账号、应用专用密码和读写权限。"
    case 404, 409: reason = "请检查文件夹是否存在。"
    case 412: reason = "已有同名文件，已停止写入。请改名或另选位置。"
    case 507: reason = "目标空间不足。"
    default: reason = "请检查 WebDAV 服务和目录权限。"
    }
    throw Problem("WebDAV HTTP \(result.statusCode)。" + reason)
  }

  private func verify(_ folder: URL, session: URLSession) async throws {
    let (body, response) = try await session.data(for: request("PROPFIND", folder))
    _ = try checked(response, allow: [207])
    guard body.count < 1_048_576,
      String(decoding: body, as: UTF8.self).contains(/(?i)<(?:[\w.-]+:)?collection[\s\/>]/)
    else {
      throw Problem("服务器未确认这是 WebDAV 文件夹，请检查路径。")
    }
  }
  func test() async throws {
    let session = try makeSession()
    defer { session.invalidateAndCancel() }
    try await verify(endpoint(), session: session)
  }

  func upload(_ job: Job) async throws -> String {
    guard let file = job.file else { throw Problem("找不到本机文件。") }
    let session = try makeSession(wifi: job.wifi)
    defer { session.invalidateAndCancel() }
    var folder = try endpoint()
    if !job.folder.isEmpty {
      folder.appendPathComponent(core(0, job.folder), isDirectory: true)
      let (_, response) = try await session.data(for: request("MKCOL", folder))
      _ = try checked(response, allow: [201, 405])
    }
    try await verify(folder, session: session)
    let files = try outputFiles(job, media: file)
    for (source, filename) in files {
      try Task.checkCancellation()
      let url = folder.appendingPathComponent(filename)
      let values = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
      guard let length = values.fileSize else { throw Problem("无法读取本机文件大小。") }
      // A retry after a failed sidecar must never overwrite an unrelated object.
      let key =
        url.absoluteString + "|" + username + "|"
        + String(values.contentModificationDate?.timeIntervalSince1970 ?? 0)
      let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
      let receipt = job.workspace.appendingPathComponent(".dav-" + hash)
      let (_, head) = try await session.data(for: request("HEAD", url))
      let existing = try checked(head, allow: [200, 404])
      if existing.statusCode == 200 {
        guard existing.expectedContentLength == length,
          let tag = existing.value(forHTTPHeaderField: "ETag"),
          let saved = try? String(contentsOf: receipt, encoding: .utf8), saved == tag
        else {
          throw Problem("WebDAV 已有同名文件，未覆盖。请另选保存位置。")
        }
        continue
      }
      let (_, response) = try await session.upload(for: request("PUT", url), fromFile: source)
      let put = try checked(response, allow: [201, 200, 204])
      let (_, after) = try await session.data(for: request("HEAD", url))
      let stored = try checked(after, allow: [200])
      guard stored.expectedContentLength == length else { throw Problem("WebDAV 文件大小不一致，已保留本机文件。") }
      if let tag = stored.value(forHTTPHeaderField: "ETag"), !tag.hasPrefix("W/"),
        put.value(forHTTPHeaderField: "ETag").map({ $0 == tag }) ?? true
      {
        try tag.write(to: receipt, atomically: true, encoding: .utf8)
      }
    }
    return name + " / " + files[0].name
  }
}
