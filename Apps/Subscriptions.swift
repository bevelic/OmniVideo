import Foundation

struct Entry: Identifiable, Codable {
  var id = ""
  var title = ""
  var link: URL?
  var enclosure: URL?
  var seconds: Int?
  var sourceKey: String { (enclosure ?? link)?.mediaKey ?? id }
}

struct FeedRules: Equatable {
  let include: [String]
  let exclude: [String]
  let minutes: Int

  init(include: String, exclude: String, minutes: Int) {
    self.include = Self.terms(include)
    self.exclude = Self.terms(exclude)
    self.minutes = minutes
  }

  private static func terms(_ text: String) -> [String] {
    text.split { "/／,，、;；".contains($0) || $0.isNewline }
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  var isActive: Bool { !include.isEmpty || !exclude.isEmpty || minutes > 0 }

  func rejection(_ entry: Entry) -> String? {
    if let word = exclude.first(where: entry.title.localizedCaseInsensitiveContains) {
      return "排除词「\(word)」"
    }
    if !include.isEmpty && !include.contains(where: entry.title.localizedCaseInsensitiveContains) {
      return "标题未命中包含词"
    }
    if minutes > 0 {
      guard let seconds = entry.seconds else { return "时长未知" }
      if seconds < minutes * 60 { return "不足 \(minutes) 分钟" }
    }
    return nil
  }

  func matches(_ entry: Entry) -> Bool { rejection(entry) == nil }
}

extension Library {
  // Older RSS updates may lack durations even after the video has been downloaded.
  func timedEntries(_ entries: [Entry], catalog: [Entry] = []) -> [Entry] {
    guard entries.contains(where: { $0.seconds == nil }) else { return entries }
    var times = [String: Int]()
    for job in jobs where job.stage == .ready && job.duration > 0 && job.duration < Double(Int.max)
    {
      times[job.source.mediaKey] = Int(job.duration)
    }
    for item in catalog where item.seconds != nil { times[item.sourceKey] = item.seconds }
    return entries.map { item in
      guard item.seconds == nil else { return item }
      var item = item
      item.seconds = times[item.sourceKey]
      return item
    }
  }
}

func feedURL(_ url: URL) throws -> URL {
  guard youtube(url) else { return url }
  var c = URLComponents(string: "https://www.youtube.com/feeds/videos.xml")!
  let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
  if let list = params.first(where: { ["list", "playlist_id"].contains($0.name) })?.value {
    c.queryItems = [URLQueryItem(name: "playlist_id", value: list)]
  } else if let channel = params.first(where: { $0.name == "channel_id" })?.value
    ?? (url.path.hasPrefix("/channel/") ? url.pathComponents.dropFirst(2).first : nil)
  {
    c.queryItems = [URLQueryItem(name: "channel_id", value: channel)]
  } else {
    throw Problem("请使用包含 /channel/UC… 的频道地址或播放列表地址。")
  }
  guard let result = c.url else { throw URLError(.badURL) }
  return result
}
final class Reader: NSObject, XMLParserDelegate {
  var entries = [Entry]()
  var current: Entry?
  var text = ""
  var valid = false
  func read(_ data: Data) throws -> [Entry] {
    guard data.count <= 8_000_000 else { throw Problem("订阅文件超过 8 MB") }
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    parser.delegate = self
    guard parser.parse(), valid else { throw Problem("无法读取订阅，请使用 RSS 或 Atom 地址。") }
    return entries
  }
  func parser(
    _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
    qualifiedName: String?, attributes a: [String: String]
  ) {
    text = ""
    if ["rss", "feed", "rdf:RDF"].contains(name) { valid = true }
    if ["item", "entry"].contains(name) { current = Entry() }
    if name == "link", a["rel"] != "enclosure", let link = webURL(a["href"] ?? "") {
      current?.link = link
    }
    if name == "enclosure" || name == "media:content" || (name == "link" && a["rel"] == "enclosure")
    {
      if let file = webURL(a["url"] ?? a["href"] ?? ""), !youtube(file),
        !(a["type"] ?? "").hasPrefix("image/")
      {
        current?.enclosure = file
      }
      if let seconds = Int(a["duration"] ?? "") { current?.seconds = seconds }
    }
  }
  func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
  func parser(_ parser: XMLParser, foundCDATA data: Data) {
    text += String(decoding: data, as: UTF8.self)
  }
  func parser(
    _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
  ) {
    guard var entry = current else { return }
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    switch name {
    case "title": if entry.title.isEmpty { entry.title = value }
    case "guid", "id": entry.id = value
    case "link": if let link = webURL(value) { entry.link = link }
    case "itunes:duration":
      let parts = value.split(separator: ":").compactMap { Int($0) }
      if (1...3).contains(parts.count), parts.allSatisfy({ (0...999999).contains($0) }) {
        entry.seconds = parts.reduce(0) { $0 * 60 + $1 }
      }
    case "item", "entry":
      if entry.id.isEmpty {
        entry.id = entry.link?.absoluteString ?? entry.enclosure?.absoluteString ?? ""
      }
      if !entry.id.isEmpty { entries.append(entry) }
      current = nil
      return
    default: break
    }
    current = entry
  }
}
func fetchFeed(_ url: URL) async throws -> [Entry] {
  let (data, r) = try await Access.data(url)
  guard (r as? HTTPURLResponse)?.statusCode == 200 else {
    throw Problem("订阅源返回 HTTP \((r as? HTTPURLResponse)?.statusCode ?? 0)")
  }
  return try Reader().read(data)
}
struct FeedSchedule: Codable {
  var dailyLimit = 0
  var quiet = false
  var startHour = 23
  var endHour = 7
  func isQuiet(at now: Date, calendar: Calendar) -> Bool {
    guard quiet, startHour != endHour else { return false }
    let hour = calendar.component(.hour, from: now)
    if startHour < endHour { return hour >= startHour && hour < endHour }
    return hour >= startHour || hour < endHour
  }
}

extension Feed {
  mutating func releasePending(at now: Date = Date(), calendar: Calendar = .current) -> [Job] {
    guard automatic, !paused, let pending = pendingDownloads, !pending.isEmpty else { return [] }
    let policy = schedule ?? FeedSchedule()
    guard !policy.isQuiet(at: now, calendar: calendar) else { return [] }
    let used =
      lastEnqueued.map { calendar.isDate($0, inSameDayAs: now) } == true ? enqueuedToday ?? 0 : 0
    let remaining = policy.dailyLimit > 0 ? max(0, policy.dailyLimit - used) : pending.count
    guard remaining > 0 else { return [] }
    var jobs = [Job]()
    var consumed = 0
    let rules = self.rules
    for item in pending {
      consumed += 1
      guard rules.matches(item), let job = download(for: item) else { continue }
      jobs.append(job)
      if jobs.count == remaining { break }
    }
    pendingDownloads = consumed == pending.count ? nil : Array(pending.dropFirst(consumed))
    if !jobs.isEmpty {
      lastEnqueued = now
      enqueuedToday = used + jobs.count
    }
    return jobs
  }
  mutating func ingest(_ entries: [Entry], at now: Date = Date(), calendar: Calendar = .current)
    -> [Job]
  {
    var known = Set(seen)
    var pending = pendingDownloads ?? []
    var added = [Entry]()
    let rules = self.rules
    for item in entries.reversed() where !known.contains(item.id) {
      if minimum > 0 && item.seconds == nil && (history || checked != nil) { continue }
      known.insert(item.id)
      guard checked != nil || history, rules.matches(item) else { continue }
      added.append(item)
      if automatic && download(for: item) != nil { pending.append(item) }
    }
    updates = Array((added.reversed() + updates).prefix(100))
    seen = Array(known)
    checked = now
    error = ""
    pendingDownloads = pending.isEmpty || !automatic ? nil : pending
    return releasePending(at: now, calendar: calendar)
  }
}

extension Feed {
  func catchUp(_ current: [Entry], archive: [Entry]) throws -> [Entry] {
    let known = Set(seen)
    guard let boundary = archive.firstIndex(where: { known.contains($0.id) }) else {
      throw Problem("近期列表与上次记录没有重叠。请检查订阅并手动补下历史。")
    }
    var ids = Set(current.map(\.id))
    return current + archive[..<boundary].filter { ids.insert($0.id).inserted }
  }
  var channelPage: URL? {
    guard youtube(url) else { return collection == true ? url : nil }
    let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func value(_ key: String) -> String? {
      guard let id = params.first(where: { $0.name == key })?.value,
        (1...100).contains(id.utf8.count),
        id.utf8.allSatisfy({
          (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
            || $0 == 45
        })
      else { return nil }
      return id
    }
    if let id = value("channel_id") {
      return URL(string: "https://www.youtube.com/channel/" + id + "/videos")
    }
    if let id = value("playlist_id") {
      return URL(string: "https://www.youtube.com/playlist?list=" + id)
    }
    return nil
  }
  func items() async throws -> [Entry] {
    #if os(macOS)
      if collection == true && !youtube(url) {
        return try await ChannelList.load(url, count: 100)
      }
      if youtube(url) {
        let current = try await fetchFeed(url)
        let gap =
          !current.isEmpty && !seen.isEmpty
          && Set(seen).isDisjoint(with: current.map(\.id))
        if minimum == 0 && !gap { return current }
        guard let source = channelPage else { throw Problem("频道或播放列表标识无效") }
        let entries = try await ChannelList.load(source, count: gap ? 250 : 150)
        let durations = Dictionary(
          entries.compactMap { e in e.link?.videoID.map { ($0, e.seconds) } },
          uniquingKeysWith: { first, _ in first })
        let merged = gap ? try catchUp(current, archive: entries) : current
        return merged.map { entry in
          var e = entry
          if let id = e.link?.videoID, let value = durations[id] ?? nil { e.seconds = value }
          return e
        }
      }
    #endif
    return try await fetchFeed(url)
  }
}

func channelAddress(_ text: String) -> URL? {
  let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
  return webURL(trimmed.hasPrefix("@") ? "https://www.youtube.com/" + trimmed : trimmed)
}
func resolveFeed(_ source: URL) async throws -> (URL, String?) {
  #if os(macOS)
    if youtube(source), let handle = source.pathComponents.dropFirst().first, handle.hasPrefix("@")
    {
      let handleURL = URL(string: "https://www.youtube.com")!.appendingPathComponent(handle)
        .appendingPathComponent("videos")
      let info = try await WebMedia.metadata(handleURL, count: 1)
      guard let id = info.channelId ?? info.entries?.first?.channelId, WebMedia.validID(id),
        let url = URL(string: "https://www.youtube.com/channel/" + id)
      else { throw Problem("未找到频道，请检查用户名。") }
      return (try feedURL(url), info.channel)
    }
  #else
    if youtube(source), let handle = source.pathComponents.dropFirst().first, handle.hasPrefix("@")
    {
      let page = URL(string: "https://www.youtube.com")!.appendingPathComponent(handle)
      let (data, response) = try await Access.data(page)
      guard (response as? HTTPURLResponse)?.statusCode == 200,
        let match = String(decoding: data.prefix(4_000_000), as: UTF8.self).firstMatch(
          of: /feeds\/videos\.xml\?channel_id=(UC[A-Za-z0-9_-]{22})/),
        let url = URL(string: "https://www.youtube.com/channel/" + String(match.1))
      else { throw Problem("网页没有公开频道订阅地址。请使用 /channel/UC… 地址。") }
      return (try feedURL(url), handle)
    }
  #endif
  return (try feedURL(source), nil)
}
