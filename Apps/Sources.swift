import Foundation

extension URL {
  var videoID: String? {
    guard youtube(self) else { return nil }
    let query = URLComponents(url: self, resolvingAgainstBaseURL: false)?.queryItems
    let parts = pathComponents
    let token: String?
    if host?.lowercased() == "youtu.be" {
      token = parts.dropFirst().first
    } else if path == "/watch" {
      token = query?.first(where: { $0.name == "v" })?.value
    } else if parts.count >= 3, ["shorts", "live", "embed"].contains(parts[1]) {
      token = parts[2]
    } else {
      return nil
    }
    guard let token, token.count == 11,
      token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    else { return nil }
    return token
  }

  var authHost: String {
    youtube(self) ? "www.youtube.com" : host?.lowercased() ?? ""
  }

  var mediaKey: String { videoID.map { "youtube:" + $0 } ?? absoluteString }

  var requiresExtractor: Bool {
    #if os(macOS)
      if isFileURL { return false }
      return youtube(self) || !directMedia
    #else
      return false
    #endif
  }

  var displayTitle: String {
    if let videoID { return "YouTube · " + videoID }
    let title = deletingPathExtension().lastPathComponent
    return title.isEmpty || title == "/" ? host ?? "视频" : title
  }
}

extension Job {
  static func link(
    _ url: URL, profile: Profile, directory: Data?, title: String? = nil, approved: Bool = false
  ) -> Job {
    var job = Job(
      source: url, title: title ?? url.displayTitle, profile: profile, directory: directory,
      webpage: url.requiresExtractor)
    job.sourceApproved = approved
    return job
  }
}

extension Feed {
  func download(for entry: Entry) -> Job? {
    var job: Job
    if collection == true && !youtube(url) {
      #if os(macOS)
        guard approved == true, let source = entry.link, let site = url.platform,
          source.platform == site
        else { return nil }
        job = .link(
          source, profile: profile, directory: directory, title: entry.title, approved: true)
      #else
        return nil
      #endif
    } else if youtube(url) {
      #if os(macOS)
        guard approved == true, let source = entry.link, source.videoID != nil else { return nil }
        job = .link(
          source, profile: profile, directory: directory, title: entry.title, approved: true)
      #else
        return nil
      #endif
    } else {
      guard let file = entry.enclosure, !youtube(file) else { return nil }
      job = Job(source: file, title: entry.title, profile: profile, directory: directory)
    }
    job.folder = title
    job.wifi = wifi
    job.origin = url.absoluteString + "#" + entry.id
    job.subtitleLanguage = subtitleLanguage
    job.rateLimit = rateLimit
    return job
  }
}
