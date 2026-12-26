import Foundation

#if os(macOS)
  import AppKit
#endif

struct Platform: Identifiable, Hashable, Sendable {
  let name: String
  let host: String
  let domains: [String]
  let icon: String?
  let collections: Bool
  var id: String { domains[0] }
  var home: URL { URL(string: "https://" + host + "/")! }

  init(
    _ name: String, _ host: String, _ icon: String? = nil, aliases: [String] = [],
    collections: Bool = false
  ) {
    self.name = name
    self.host = host
    domains = [host.hasPrefix("www.") ? String(host.dropFirst(4)) : host] + aliases
    self.icon = icon
    self.collections = collections
  }
  static let catalog: [Platform] = [
    Platform(
      "YouTube", "www.youtube.com", "youtube", aliases: ["youtu.be", "youtube-nocookie.com"],
      collections: true),
    Platform("哔哩哔哩", "www.bilibili.com", "bilibili", aliases: ["b23.tv"], collections: true),
    Platform("抖音", "www.douyin.com", "tiktok"),
    Platform("小红书", "www.xiaohongshu.com", aliases: ["xhslink.com"]),
    Platform("Instagram", "www.instagram.com", "instagram"),
    Platform("X", "x.com", "x", aliases: ["twitter.com"]),
    Platform("TikTok", "www.tiktok.com", "tiktok", collections: true),
    Platform("Vimeo", "vimeo.com", collections: true),
    Platform("Twitch", "www.twitch.tv", "twitch", collections: true),
    Platform("Reddit", "www.reddit.com", "reddit"),
    Platform("微博", "weibo.com", aliases: ["weibo.cn"], collections: true),
    Platform("优酷", "www.youku.com", collections: true),
    Platform("Facebook", "www.facebook.com", aliases: ["fb.watch"]),
    Platform("SoundCloud", "soundcloud.com", collections: true),
    Platform("Dailymotion", "www.dailymotion.com", aliases: ["dai.ly"], collections: true),
    Platform("Pinterest", "www.pinterest.com", aliases: ["pin.it"], collections: true),
  ]
  static func match(_ url: URL) -> Platform? {
    guard let host = url.host?.lowercased() else { return nil }
    return catalog.first { site in site.domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
  }
}

enum Intake: String, Codable, CaseIterable {
  case ignore = "忽略"
  case inbox = "收集到待确认"
  case automatic = "自动下载"
}
struct SiteRule: Codable {
  var profile: Profile?
  var directory: Data?
  var language: String?
  var rate: Int?
  var intake = Intake.inbox
  var include = ""
  var exclude = ""
  func accepts(_ url: URL) -> Bool {
    let value = url.absoluteString.removingPercentEncoding ?? url.absoluteString
    return intake != .ignore && (include.isEmpty || value.localizedCaseInsensitiveContains(include))
      && (exclude.isEmpty || !value.localizedCaseInsensitiveContains(exclude))
  }
}

extension URL {
  var platform: Platform? { Platform.match(self) }
  var isCollection: Bool {
    guard let site = platform, site.collections else { return false }
    let parts = pathComponents.dropFirst()
    if youtube(self) {
      if videoID != nil { return false }
      return parts.first?.hasPrefix("@") == true
        || ["channel", "user", "c", "playlist", "feeds"].contains(parts.first ?? "")
    }
    switch site.id {
    case "bilibili.com": return host == "space.bilibili.com" || path.contains("/medialist/")
    case "tiktok.com": return parts.count == 1 && parts.first?.hasPrefix("@") == true
    case "soundcloud.com": return parts.count == 1 || path.contains("/sets/")
    case "vimeo.com":
      return path.contains("/channels/") || path.contains("/showcase/")
        || (parts.count == 1 && Int(parts.first ?? "") == nil)
    case "twitch.tv": return parts.count > 1 && lastPathComponent == "videos"
    case "dailymotion.com": return parts.first == "playlist" || parts.count == 1
    case "weibo.com": return parts.first == "u"
    case "pinterest.com": return parts.first != "pin"
    default: return false
    }
  }
  var directMedia: Bool {
    ["mp4", "m4v", "mov", "m4a", "wav", "aac", "mp3", "flac", "aiff", "caf"].contains(
      pathExtension.lowercased())
  }
}
enum LinkInput {
  private static let pattern = try! NSRegularExpression(
    pattern: #"(?i)https?://[^\s<>"，。！？、【】「」]+"#)
  static func urls(_ text: String) -> [URL] {
    let input = String(text.prefix(512_000))
    var seen = Set<String>()
    var result = [URL]()
    pattern.enumerateMatches(in: input, range: NSRange(input.startIndex..., in: input)) {
      match, _, stop in
      guard let r = match?.range, let range = Range(r, in: input) else { return }
      let value = String(input[range]).trimmingCharacters(
        in: CharacterSet(charactersIn: "'，。！？,.;!）】"))
      guard let url = webURL(value), seen.insert(url.mediaKey).inserted else { return }
      result.append(url)
      if result.count == 2000 { stop.pointee = true }
    }
    return result
  }
}

extension Library {
  var homeSites: [Platform] {
    guard let shortcuts else {
      #if os(macOS)
        return Array(Platform.catalog.prefix(7))
      #else
        return Array(Platform.catalog.prefix(4))
      #endif
    }
    var seen = Set<String>()
    return shortcuts.compactMap { key in
      guard seen.insert(key).inserted else { return nil }
      return Platform.catalog.first { $0.id == key }
    }
  }
  mutating func toggleHomeSite(_ site: Platform) {
    var ids = homeSites.map(\.id)
    if ids.contains(site.id) { ids.removeAll { $0 == site.id } } else { ids.insert(site.id, at: 0) }
    shortcuts = ids
  }
  func rule(for url: URL) -> SiteRule {
    guard let site = url.platform else { return SiteRule() }
    return siteRules?[site.id] ?? SiteRule()
  }
  func review(_ url: URL) -> ReviewRequest {
    let rule = rule(for: url)
    return ReviewRequest(
      url: url, profile: rule.profile ?? defaultProfile, directory: rule.directory ?? directory,
      rate: rule.rate, language: rule.language)
  }
  func link(_ url: URL, approved: Bool = false) -> Job {
    let config = review(url)
    var job = Job.link(
      url, profile: config.profile, directory: config.directory, approved: approved)
    if url.requiresExtractor {
      job.rateLimit = config.rate
      job.subtitleLanguage = config.language
    }
    return job
  }
}

#if os(macOS)
  @MainActor
  extension Store {
    func listen(_ enabled: Bool, pasteboard: NSPasteboard = .general) {
      listener?.cancel()
      listener = nil
      guard enabled else { return }
      var count = pasteboard.changeCount
      listener = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
          guard let self else { return }
          guard count != pasteboard.changeCount else { continue }
          count = pasteboard.changeCount
          let skip: Set<String> = [
            "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
          ]
          if pasteboard.types?.contains(where: { skip.contains($0.rawValue) }) == true { continue }
          guard let text = pasteboard.string(forType: .string), text.utf8.count <= 65536 else {
            continue
          }
          self.collect(text)
        }
      }
    }
    func collect(_ text: String) {
      var keys = Set(inbox.map(\.mediaKey))
      var accepted = [Job]()
      for url in LinkInput.urls(text) where keys.insert(url.mediaKey).inserted {
        guard url.platform != nil || url.directMedia && library.watchDirect == true else {
          continue
        }
        let rule = library.rule(for: url)
        guard rule.accepts(url), !url.isCollection,
          !youtube(url) || url.videoID != nil,
          !url.path.isEmpty && url.path != "/"
        else { continue }
        if rule.intake == .automatic && url.scheme == "https"
          && (url.platform != nil || url.directMedia)
        {
          accepted.append(library.link(url, approved: true))
        } else {
          inbox.insert(url, at: 0)
        }
      }
      inbox = Array(inbox.prefix(100))
      if !accepted.isEmpty { add(accepted) }
    }
  }
#endif
