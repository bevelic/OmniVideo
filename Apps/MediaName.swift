import Foundation

enum MediaName {
  static func clean(_ text: String?, site: Platform?) -> String? {
    guard var value = text.map({ String($0.prefix(1500)) }) else { return nil }
    for _ in 0..<2 {
      guard let decoded = value.removingPercentEncoding, decoded != value else { break }
      value = decoded
    }
    for (entity, symbol) in [
      ("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&lt;", "<"),
      ("&gt;", ">"),
    ] {
      value = value.replacingOccurrences(of: entity, with: symbol)
    }
    value = value.precomposedStringWithCanonicalMapping
      .replacing(/(?i)https?:\/\/\S+|www\.\S+/, with: "")
      .replacing(/[\u{200B}\u{200E}\u{200F}\u{202A}-\u{202E}\u{2066}-\u{2069}\u{FEFF}]/, with: "")
      .replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    switch site?.id {
    case "youtube.com":
      value = value.replacing(/^\(\d+\)\s+/, with: "").replacing(
        /(?i)\s+[-–—|·]\s*YouTube(?: Music)?$/, with: "")
    case "bilibili.com":
      value = value.replacing(/(?i)[_ \-]*哔哩哔哩(?:_bilibili)?$|(?i)[_ \-]+bilibili$/, with: "")
    case "x.com":
      value = value.replacing(/(?i)\s*\/\s*(?:X|Twitter)$/, with: "")
        .replacing(/^X 上的 .{1,60}?[:：]\s*/, with: "")
        .replacing(/^.{1,70}?(?: on X| on Twitter|在 X 上|在 X 發文|在 X 上的帖子)[:：]\s*/, with: "")
        .trimmingCharacters(in: CharacterSet(charactersIn: "“”\" "))
      if value.count > 55, let sentence = value.firstMatch(of: /^.{8,70}?[。！？!?]/) {
        value = String(sentence.output)
      }
    case "instagram.com":
      value = value.replacing(/^.{1,60}? on Instagram:\s*/, with: "").trimmingCharacters(
        in: CharacterSet(charactersIn: "“”\" "))
    case "tiktok.com":
      value = value.replacing(/(?i)\s*[-|]\s*TikTok\s*$/, with: "")
      if let boundary = value.range(of: " #"), boundary.lowerBound != value.startIndex {
        value = String(value[..<boundary.lowerBound])
      }
    case "facebook.com":
      value = value.replacing(/(?i)^[\d., ]+.{0,18}?(?:次播放|views).{0,32}?\|\s*/, with: "")
    case "dailymotion.com":
      value = value.replacing(/(?i)\s*[─—-]\s*(?:影片|视频|video)\s+Dailymotion$/, with: "")
    case "youku.com":
      value = value.replacing(/(?:-[^\-]{1,8})?-高清完整正版视频在线观看-优酷$/, with: "")
    case "vimeo.com": value = value.replacing(/(?i)\s+on Vimeo$/, with: "")
    case "soundcloud.com":
      value = value.replacing(/^Stream\s+/, with: "").replacing(
        /(?i) \| Listen online for free on SoundCloud$/, with: "")
    case "reddit.com": value = value.replacing(/(?i)\s*[:|–-]\s*r\/\w+$/, with: "")
    case "pinterest.com": value = value.replacing(/^\[(?:视频|影片|Video|Видео)\]\s*/, with: "")
    default: break
    }
    if let site {
      let suffix = NSRegularExpression.escapedPattern(for: site.name)
      value = value.replacingOccurrences(
        of: "(?i)\\s*[-–—_·|｜/]\\s*" + suffix + "$", with: "", options: .regularExpression)
    }
    value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = value.lowercased()
    let generic: Set<String> = [
      "", "home", "login", "log in", "sign in", "登录", "请登录", "untitled", "video", "视频", "watch",
      "index", "undefined", "null", "blob", "sina visitor system", "tiktok - make your day",
      "微博正文", "抱歉，我们找不到该页面", "页面不存在", "page not found", "404 not found", "小红书 - 你访问的页面不见了",
      "just a moment...", "access denied", "twitter", "小红书 - 你的生活兴趣社区", "_",
    ]
    guard !generic.contains(lower), lower != site?.name.lowercased(),
      !value.contains("\u{FFFD}"),
      !value.contains(/(?:%[0-9a-fA-F]{2}){3,}/),
      !(value.contains(/^[A-Za-z0-9_\-=]{20,}$/) && value.contains(/\d/)),
      !value.contains(/^\d{9,}$/)
    else { return nil }
    return value
  }

  static func fallback(_ url: URL) -> String {
    if let id = url.videoID { return "YouTube · " + id }
    let stem = url.deletingPathExtension().lastPathComponent
    if ["download", "stream", "file", "media", "play", "videoplayback", "watch", "index"].contains(
      stem.lowercased()) || stem == "/"
    {
      return "视频"
    }
    if let value = clean(stem, site: url.platform), !value.isEmpty { return value }
    return "视频"
  }

  static func stem(title: String, source: URL, site: Platform?, custom: Bool) -> String {
    if custom { return core(0, title) }
    let id = source.videoID
    let shortName =
      site?.name
      ?? source.host?.lowercased().split(separator: ".").first(where: {
        $0 != "www" && !$0.allSatisfy(\.isNumber)
      }).map(String.init)
    var base = clean(title, site: site) ?? "视频"
    if let id {
      if base == "YouTube · " + id || base == id { base = "视频" }
      if base.hasSuffix(" [" + id + "]") { base.removeLast(id.count + 3) }
    }
    var suffix = shortName.map { " · " + String($0.prefix(28)) } ?? ""
    if let id { suffix += " [" + id + "]" }
    return core(0, base) + suffix
  }
}

extension Job {
  var platform: Platform? {
    if let sourceSite { return Platform.catalog.first { $0.id == sourceSite } }
    return source.platform
  }
  var fileStem: String {
    var name = title
    if let ext = file?.pathExtension, !ext.isEmpty,
      name.lowercased().hasSuffix("." + ext.lowercased()), name.count > ext.count + 1
    {
      name.removeLast(ext.count + 1)
    }
    return MediaName.stem(title: name, source: source, site: platform, custom: customTitle == true)
  }
}
