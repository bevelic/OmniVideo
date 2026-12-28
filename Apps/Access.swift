import Foundation
import Network

struct Access: Codable, Sendable {
  enum Mode: String, Codable, CaseIterable {
    case system = "系统"
    case direct = "直连"
    case http = "HTTP"
    case socks = "SOCKS5"
  }
  enum Kind: String, Codable, CaseIterable {
    case cookies = "Cookie 文件"
    case cloud = "CookieCloud"
    case api = "X-API-Key"
    case bearer = "Bearer Token"
  }
  var mode = Mode.system
  var host = ""
  var port = "7890"
  var authenticated = false
  var sites = [String: Kind]()
  var cloudPlans: [String: CloudPlan]?
  var browserLogins: Set<String>?
  var custom: Bool { mode == .http || mode == .socks }
  var proxyKey: String { "proxy/\(mode.rawValue)/\(host):\(port)" }
  static var current: Access {
    get throws {
      if let text = try LocalConfig.shared.value("network.json") {
        return try JSONDecoder().decode(Self.self, from: Data(text.utf8))
      }
      #if !DEBUG
        // Only non-secret settings from builds 1–6 are kept. No credential migration.
        if let old = UserDefaults.standard.data(forKey: "access.configuration") {
          var settings = try JSONDecoder().decode(Self.self, from: old)
          settings.sites = [:]
          settings.cloudPlans = nil
          return settings
        }
      #endif
      return Self()
    }
  }
  func applyingProxy(from draft: Self) -> Self {
    var next = self
    next.mode = draft.mode
    next.host = draft.host
    next.port = draft.port
    next.authenticated = draft.authenticated
    return next
  }

  func persist() throws {
    try LocalConfig.shared.save(
      String(decoding: JSONEncoder().encode(self), as: UTF8.self), as: "network.json")
  }
  static func domain(_ raw: String) throws -> String {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !value.isEmpty, value.count <= 253,
      value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
        !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
          && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
      })
    else { throw Problem("请输入完整主机名或 IPv4 地址，不含协议、端口和路径。") }
    return value
  }
  static func cookies(
    _ source: String, host: String, now: TimeInterval = Date().timeIntervalSince1970
  ) throws -> String {
    var lines = ["# Netscape HTTP Cookie File"]
    for line in source.components(separatedBy: .newlines) {
      let row = line.hasPrefix("#HttpOnly_") ? String(line.dropFirst(10)) : line
      var fields = row.components(separatedBy: "\t")
      guard fields.count == 7, !row.hasPrefix("#"), fields[2].hasPrefix("/"),
        CookieImport.valid(fields[5], fields[6]),
        fields.allSatisfy({
          !$0.contains(where: { $0.isNewline || $0 == ";" || $0.asciiValue == 0 })
        }),
        let expiry = Int64(fields[4]), expiry == 0 || Double(expiry) > now
      else { continue }
      let domain = fields[0].lowercased()
      let base = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
      guard
        base == host || (fields[1] == "TRUE" && base.contains(".") && host.hasSuffix("." + base))
      else { continue }
      fields[0] = host
      fields[1] = "FALSE"
      fields[3] = "TRUE"
      lines.append(fields.joined(separator: "\t"))
    }
    guard lines.count > 1 else { throw Problem("没有匹配此站点的有效 Cookie，请检查域名和过期时间。") }
    return lines.joined(separator: "\n") + "\n"
  }
  func credentials(_ url: URL, config: LocalConfig = .shared) throws -> (Kind, String)? {
    guard let host = url.host?.lowercased(), let kind = sites[host] else { return nil }
    guard url.scheme?.lowercased() == "https", url.port == nil || url.port == 443 else {
      throw Problem("已绑定凭据的站点仅允许 HTTPS 默认端口。")
    }
    let value = try config.read("site/" + host)
    if kind == .cloud || kind == .cookies {
      return (kind, try Self.cookies(value, host: host))
    }
    guard !youtube(url) else { throw Problem("YouTube 网页仅支持 Cookie 认证。") }
    guard !value.isEmpty, value.utf8.allSatisfy({ 33...126 ~= $0 }) else {
      throw Problem("密钥含无效字符，请重新输入。")
    }
    return (kind, value)
  }
  func request(_ url: URL) throws -> URLRequest {
    var request = URLRequest(url: url)
    guard let (kind, value) = try credentials(url) else { return request }
    switch kind {
    case .api: request.setValue(value, forHTTPHeaderField: "X-API-Key")
    case .bearer: request.setValue("Bearer " + value, forHTTPHeaderField: "Authorization")
    case .cookies, .cloud:
      let pairs = value.components(separatedBy: "\n").compactMap { line -> String? in
        let f = line.components(separatedBy: "\t")
        let path = url.path.isEmpty ? "/" : url.path
        guard f.count == 7, path == f[2] || path.hasPrefix(f[2].hasSuffix("/") ? f[2] : f[2] + "/")
        else { return nil }
        return f[5] + "=" + f[6]
      }
      if !pairs.isEmpty {
        request.setValue(pairs.joined(separator: "; "), forHTTPHeaderField: "Cookie")
      }
    }
    return request
  }
  func address() throws -> (String, UInt16) {
    guard let number = UInt16(port), number > 0 else { throw Problem("端口范围是 1 到 65535。") }
    return (try Self.domain(host), number)
  }
  func login() throws -> [String]? {
    guard authenticated else { return nil }
    let values = try JSONDecoder().decode(
      [String].self, from: Data(try LocalConfig.shared.read(proxyKey).utf8))
    guard values.count == 2 else { throw Problem("请重新保存代理账号。") }
    return values
  }
  func configuration() throws -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    if mode == .direct {
      config.connectionProxyDictionary = [
        "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0,
        "ProxyAutoDiscoveryEnable": 0,
      ]
    }
    if custom {
      let (name, number) = try address()
      let endpoint = NWEndpoint.hostPort(
        host: NWEndpoint.Host(name), port: NWEndpoint.Port(rawValue: number)!)
      let proxy =
        mode == .http
        ? ProxyConfiguration(httpCONNECTProxy: endpoint)
        : ProxyConfiguration(socksv5Proxy: endpoint)
      if let pair = try login() { proxy.applyCredential(username: pair[0], password: pair[1]) }
      config.proxyConfigurations = [proxy]
    }
    return config
  }
  func proxyURL() throws -> String? {
    if mode == .system { return nil }
    if mode == .direct { return "" }
    let (name, number) = try address()
    var parts = URLComponents()
    parts.scheme = mode == .http ? "http" : "socks5"
    parts.host = name
    parts.port = Int(number)
    if let pair = try login() {
      parts.percentEncodedUser = pair[0].addingPercentEncoding(
        withAllowedCharacters: .alphanumerics)
      parts.percentEncodedPassword = pair[1].addingPercentEncoding(
        withAllowedCharacters: .alphanumerics)
    }
    guard let result = parts.string else { throw Problem("代理地址无效。") }
    return result
  }
  static func data(_ url: URL) async throws -> (Data, URLResponse) {
    let access = try current
    let session = URLSession(
      configuration: try access.configuration(), delegate: RedirectGuard(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    return try await session.data(for: access.request(url))
  }
}

final class RedirectGuard: NSObject, URLSessionTaskDelegate {
  static func checked(_ task: URLSessionTask, _ request: URLRequest) -> URLRequest? {
    guard let original = task.originalRequest, let source = original.url, let target = request.url
    else { return nil }
    if ["Authorization", "X-API-Key", "Cookie"].contains(where: {
      original.value(forHTTPHeaderField: $0) != nil
    }) {
      guard target.scheme == "https", target.host?.lowercased() == source.host?.lowercased(),
        (target.port ?? 443) == 443, target.path == source.path
      else { return nil }
    }
    return request
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(Self.checked(task, request)) }
}
