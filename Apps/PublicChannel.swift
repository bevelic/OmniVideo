import Foundation

// Only the selected Videos tab and its continuation belong in the channel catalog.
// Recursively extracting links also picks up recommendations, tabs and navigation items.
enum PublicChannel {
  private typealias Object = [String: Any]
  private static let unavailable = Problem("暂时无法读取频道视频，请重试或查看订阅更新。")

  static func load(_ url: URL, after cursor: ChannelCursor?) async throws -> ChannelPage {
    let access = try Access.current
    let session = URLSession(
      configuration: try access.configuration(), delegate: RedirectGuard(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    // The mobile page embeds a different markup and a JavaScript-escaped payload.
    let page = url.appending(queryItems: [URLQueryItem(name: "app", value: "desktop")])
    var request = URLRequest(url: page, timeoutInterval: 20)
    if case .youtube(let token, let version) = cursor {
      request.url = URL(string: "https://www.youtube.com/youtubei/v1/browse")
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(
        withJSONObject: [
          "context": ["client": ["clientName": "WEB", "clientVersion": version]],
          "continuation": token,
        ] as Object)
    }
    let (bytes, response) = try await session.data(for: request)
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      throw Problem("频道请求失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)），请稍后重试。")
    }
    guard bytes.count <= 12_000_000 else { throw Problem("频道页面过大，请刷新重试。") }
    if case .youtube(_, let version) = cursor { return try continuation(bytes, version: version) }
    return try first(bytes)
  }

  static func first(_ data: Data) throws -> ChannelPage {
    let html = String(decoding: data, as: UTF8.self)
    guard let start = html.range(of: "var ytInitialData = ")?.upperBound,
      let end = html[start...].range(of: "</script>")?.lowerBound,
      let brace = html[start..<end].lastIndex(of: "}"),
      let root = try JSONSerialization.jsonObject(with: Data(html[start...brace].utf8)) as? Object,
      let tabs = value(root, "contents", "twoColumnBrowseResultsRenderer", "tabs") as? [Object],
      let active = tabs.first(where: { value($0, "tabRenderer", "selected") as? Bool == true }),
      let rows = value(active, "tabRenderer", "content", "richGridRenderer", "contents")
        as? [Object]
    else { throw unavailable }
    let version = html.firstMatch(of: /"INNERTUBE_CLIENT_VERSION"\s*:\s*"([0-9A-Za-z._-]{1,80})"/)
      .map { String($0.1) }
    return try batch(rows, version: version)
  }

  static func continuation(_ data: Data, version: String) throws -> ChannelPage {
    guard let root = try JSONSerialization.jsonObject(with: data) as? Object,
      let actions = root["onResponseReceivedActions"] as? [Object],
      let rows = actions.compactMap({
        value($0, "appendContinuationItemsAction", "continuationItems") as? [Object]
      }).first
    else { throw unavailable }
    return try batch(rows, version: version)
  }

  private static func value(_ row: Object, _ path: String...) -> Any? {
    var current: Any? = row
    for key in path { current = (current as? Object)?[key] }
    return current
  }

  private static func batch(_ rows: [Object], version: String?) throws -> ChannelPage {
    var entries = [Entry]()
    var next: ChannelCursor?
    for row in rows {
      if let item = row["continuationItemRenderer"] as? Object {
        guard
          let token = value(item, "continuationEndpoint", "continuationCommand", "token")
            as? String,
          !token.isEmpty, token.utf8.count < 64_000, let version
        else { throw unavailable }
        next = .youtube(token: token, version: version)
        continue
      }
      guard let content = value(row, "richItemRenderer", "content") as? Object else { continue }
      let id: String?
      let title: String?
      let duration: String?
      if let video = content["lockupViewModel"] as? Object,
        video["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO"
      {
        id = video["contentId"] as? String
        title = value(video, "metadata", "lockupMetadataViewModel", "title", "content") as? String
        let overlays = value(video, "contentImage", "thumbnailViewModel", "overlays") as? [Object]
        let badges = overlays?.compactMap {
          value($0, "thumbnailBottomOverlayViewModel", "badges") as? [Object]
        }.first
        duration =
          badges?.compactMap { value($0, "thumbnailBadgeViewModel", "text") as? String }.first
      } else if let video = content["videoRenderer"] as? Object {
        id = video["videoId"] as? String
        title = (value(video, "title", "runs") as? [Object])?.compactMap { $0["text"] as? String }
          .joined()
        duration = value(video, "lengthText", "simpleText") as? String
      } else {
        continue
      }
      guard let id, let url = URL(string: "https://www.youtube.com/watch?v=" + id),
        url.videoID == id, let title, !title.isEmpty
      else { continue }
      entries.append(
        Entry(id: "yt:video:" + id, title: title, link: url, seconds: duration.flatMap(seconds)))
    }
    guard rows.isEmpty || !entries.isEmpty else { throw unavailable }
    return ChannelPage(entries: entries, next: next)
  }

  private static func seconds(_ text: String) -> Int? {
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    guard (2...3).contains(parts.count) else { return nil }
    var total = 0
    for part in parts {
      guard let n = Int(part), (0...999).contains(n) else { return nil }
      total = total * 60 + n
    }
    return total
  }
}
