import Foundation

enum CookieImport {
  static let limit = 4_194_304

  static func parse(
    _ source: String, host: String, now: TimeInterval = Date().timeIntervalSince1970
  )
    throws -> String
  {
    let host = try Access.domain(host)
    guard source.utf8.count <= limit else { throw Problem("内容超过 4 MB，请仅导出指定站点。") }
    let text = source.trimmingCharacters(
      in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
    guard !text.isEmpty else { throw Problem("没有可用的 Cookie。") }
    if text.hasPrefix("[") || text.hasPrefix("{") {
      return try json(Data(text.utf8), host: host, now: now)
    }
    if text.hasPrefix("#") || text.contains("\t") {
      return try Access.cookies(source, host: host, now: now)
    }
    let header = text.lowercased().hasPrefix("cookie:") ? String(text.dropFirst(7)) : text
    guard !header.contains(where: \.isNewline) else { throw Problem("请只粘贴 Cookie 请求头。") }
    let attributes = ["domain", "path", "max-age", "expires", "samesite", "secure", "httponly"]
    var rows = [String]()
    for part in header.split(separator: ";") {
      let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard pair.count == 2 else { throw Problem("请输入 name=value 格式的 Cookie。") }
      let name = pair[0].trimmingCharacters(in: .whitespaces)
      let value = pair[1].trimmingCharacters(in: .whitespaces)
      guard valid(name, value), !attributes.contains(name.lowercased()) else {
        throw Problem("请只粘贴 Cookie 请求头，不支持 Set-Cookie 或其他请求头。")
      }
      rows.append("\(host)\tFALSE\t/\tTRUE\t0\t\(name)\t\(value)")
    }
    return try Access.cookies(rows.joined(separator: "\n"), host: host, now: now)
  }

  static func valid(_ name: String, _ value: String) -> Bool {
    !name.isEmpty
      && name.utf8.allSatisfy {
        33...126 ~= $0 && !"()<>@,;:\\\"/[]?={}#".utf8.contains($0)
      } && value.utf8.allSatisfy { 32...126 ~= $0 && $0 != 59 }
  }

  static func json(
    _ data: Data, host: String, now: TimeInterval = Date().timeIntervalSince1970,
    cloud: Bool = false
  ) throws -> String {
    typealias Object = [String: Any]
    guard data.count <= limit, let root = try? JSONSerialization.jsonObject(with: data) else {
      throw Problem("无法读取 Cookie JSON，请检查导出格式。")
    }
    let object = root as? Object
    let groups: [[Object]]
    if let domains = object?["cookie_data"] as? Object {
      groups = domains.values.compactMap { $0 as? [Object] }
    } else if !cloud, let list = root as? [Object] ?? object?["cookies"] as? [Object] {
      groups = [list]
    } else {
      throw Problem("未找到 Cookie 列表，请检查导出文件或 CookieCloud 配置。")
    }
    var lines = [String]()
    for item in groups.joined() {
      guard let domain = item["domain"] as? String, let name = item["name"] as? String,
        let value = item["value"] as? String, valid(name, value), item["partitionKey"] == nil,
        !domain.contains(where: { $0.isWhitespace })
      else { continue }
      let path = item["path"] as? String ?? "/"
      guard path.hasPrefix("/"), !path.contains(where: { $0.isNewline || $0 == "\t" }) else {
        continue
      }
      let hostOnly = item["hostOnly"] as? Bool ?? !domain.hasPrefix(".")
      var expiry: Int64 = 0
      if let raw = item["expirationDate"] ?? item["expires"] {
        guard let date = (raw as? NSNumber)?.doubleValue ?? (raw as? String).flatMap(Double.init),
          date.isFinite, date >= -1, date < Double(Int64.max)
        else { continue }
        if date > 0 {
          guard date > now else { continue }
          expiry = Int64(date)
        }
      }
      lines.append(
        [domain, hostOnly ? "FALSE" : "TRUE", path, "TRUE", String(expiry), name, value]
          .joined(separator: "\t"))
    }
    return try Access.cookies(lines.joined(separator: "\n"), host: host, now: now)
  }

  static func count(_ jar: String) -> Int {
    jar.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.count
  }
}
