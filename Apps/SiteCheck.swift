import Foundation

struct SiteCheck: Codable, Equatable, Sendable {
  let network: String
  let credentials: String
  let session: String

  static func run(_ host: String, using access: Access) async throws -> Self {
    let host = try Access.domain(host)
    let youtube = host == "www.youtube.com"
    guard
      let url = URL(string: "https://" + host + (youtube ? "/feed/subscriptions?app=desktop" : "/"))
    else {
      throw Problem("站点地址无效。")
    }
    let kind = access.sites[host]
    var request = URLRequest(url: url)
    var local = "未配置"
    if let kind {
      do {
        if youtube && (kind == .api || kind == .bearer) {
          local = "此凭据不能用于 YouTube 网页"
        } else {
          request = try access.request(url)
          switch kind {
          case .cookies, .cloud:
            let count =
              request.value(forHTTPHeaderField: "Cookie")?.split(separator: ";").count ?? 0
            local = count > 0 ? "\(count) 条 Cookie 可用于此地址" : "没有匹配当前路径的 Cookie"
          case .api, .bearer: local = kind.rawValue + " 已读取"
          }
        }
      } catch {
        local = (error as? Problem)?.errorDescription ?? "本地凭据不可用"
      }
    }
    request.timeoutInterval = 12
    let sent = ["Cookie", "X-API-Key", "Authorization"].contains {
      request.value(forHTTPHeaderField: $0) != nil
    }
    let config = try access.configuration()
    config.timeoutIntervalForResource = 18
    let client = URLSession(
      configuration: config, delegate: CookieCloud.NoRedirect(), delegateQueue: nil)
    defer { client.finishTasksAndInvalidate() }
    do {
      let (bytes, response) = try await client.bytes(for: request)
      guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
      var body = Data()
      if youtube, sent, http.statusCode == 200 {
        for try await byte in bytes {
          body.append(byte)
          if body.count >= 524288 { break }
        }
      }
      let login = sessionStatus(
        code: http.statusCode, sent: sent, youtube: youtube,
        location: http.value(forHTTPHeaderField: "Location"), body: body)
      return Self(network: "HTTP \(http.statusCode)", credentials: local, session: login)
    } catch {
      try Task.checkCancellation()
      let code = (error as? URLError)?.errorCode ?? -1
      return Self(network: "连接失败（\(code)），请检查网络或代理", credentials: local, session: "未验证")
    }
  }

  static func sessionStatus(code: Int, sent: Bool, youtube: Bool, location: String?, body: Data)
    -> String
  {
    if code == 429 { return "请求过于频繁，请稍后再试" }
    if code == 403 { return "站点拒绝访问，无法确认登录" }
    guard sent else { return "未发送凭据" }
    if code == 401 { return "站点要求重新登录" }
    if (300..<400).contains(code) {
      if let location, let redirect = URL(string: location),
        redirect.host?.lowercased() == "accounts.google.com"
          || ["/login", "/signin"].contains(redirect.path)
      {
        return "站点要求重新登录"
      }
      return "站点要求跳转，未转发凭据"
    }
    guard code == 200 else { return "未能确认" }
    if youtube {
      let html = String(decoding: body, as: UTF8.self)
      if let marker = html.firstMatch(of: /"LOGGED_IN"\s*:\s*(true|false)\b/) {
        return marker.1 == "true" ? "网页显示已登录" : "网页显示未登录，请更新 Cookie"
      }
    }
    return "站点未返回明确的登录状态"
  }
}
