#if os(macOS)
  import Foundation
  import Network

  struct MediaInfo: Decodable {
    let title: String?
    let duration: Double?
    let thumbnail: String?
    let channel: String?
    let channelId: String?
    let formats: [Stream]?
    let entries: [Item]?
    struct Item: Decodable {
      var id: String?
      var url: String?
      var webpageUrl: String?
      var title: String?
      var duration: Double?
      var channelId: String?
    }
    struct Stream: Decodable {
      let formatId: String?
      let ext: String?
      let height: Double?
      let vcodec: String?
      let acodec: String?
      let filesize: Double?
      let filesizeApprox: Double?
      let fps: Double?
      let hasDrm: Bool?
      var compatibility: Int {
        let codec = vcodec?.lowercased().split(separator: ".").first
        switch codec {
        case "avc1", "avc3", "h264": return 2
        case "hvc1", "hev1", "hevc": return 1
        default: return 0
        }
      }
    }
    var choices: [Stream] {
      var byHeight = [Int: Stream]()
      for s in (formats ?? []).reversed() {
        guard let h = s.height, h > 0, h < 20000, ["mp4", "webm", "mkv"].contains(s.ext ?? ""),
          s.hasDrm != true,
          let id = s.formatId, WebMedia.validID(id), s.vcodec != "none"
        else { continue }
        let height = Int(h)
        if let previous = byHeight[height], previous.compatibility >= s.compatibility { continue }
        byHeight[height] = s
      }
      return byHeight.values.sorted { ($0.height ?? 0) > ($1.height ?? 0) }
    }
  }

  enum WebMedia {
    static let executable = "/opt/homebrew/bin/yt-dlp"
    static func validID(_ id: String) -> Bool {
      !id.isEmpty && id.count < 64
        && id.allSatisfy { $0.isASCII && ($0.isNumber || $0.isLetter || "._-".contains($0)) }
    }
    private static func requiresLogin(_ text: String) -> Bool {
      text.contains("private video") || text.contains("sign in")
        || text.contains("login required") || text.contains("logged-in") || text.contains("log in")
        || text.contains("cookies are needed") || text.contains("http error 401")
    }
    static func error(_ raw: String, code: Int32) -> Problem {
      let text = raw.lowercased()
      if requiresLogin(text) {
        return Problem("站点要求登录。请在“网络与认证”导入该站点的有效 Cookie 后重试。")
      }
      if text.contains("unavailable") || text.contains("not available") {
        return Problem("视频或所选格式不可用。请检查链接或选择最高画质。")
      }
      if text.contains("unsupported url") { return Problem("无法从此页面解析媒体，请粘贴具体视频的地址。") }
      if text.contains("no space") { return Problem("存储空间不足，请释放空间后重试。") }
      if text.contains("403") || text.contains("429") { return Problem("来源拒绝访问或请求过于频繁，请稍后重试。") }
      if text.contains("timed out") || text.contains("unable to download") {
        return Problem("无法连接媒体源，请检查网络和链接后重试。")
      }
      return Problem("媒体解析失败（\(code)）。请确认来源可访问、允许下载且格式受支持。")
    }
    static func cookieArguments(
      for url: URL, access: Access, in directory: URL, config: LocalConfig = .shared
    ) throws -> [String] {
      guard let (kind, value) = try access.credentials(url, config: config) else { return [] }
      switch kind {
      case .api, .bearer: return []
      case .cookies, .cloud:
        let file = directory.appendingPathComponent("auth.txt")
        guard
          FileManager.default.createFile(
            atPath: file.path, contents: Data(value.utf8), attributes: [.posixPermissions: 0o600])
        else { throw Problem("无法创建临时 Cookie 文件。") }
        return ["--cookies", file.path]
      }
    }
    private static func run(
      _ url: URL, _ options: [String], in directory: URL, timeout: TimeInterval,
      progress: (@Sendable (Double) -> Void)? = nil, maySync: Bool = true
    ) async throws -> Data {
      guard webURL(url.absoluteString) != nil else { throw URLError(.badURL) }
      let fm = FileManager.default
      guard fm.isExecutableFile(atPath: executable) else {
        throw Problem("未找到 Homebrew 的 yt-dlp，请安装后再试。")
      }
      let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try fm.createDirectory(
        at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? fm.removeItem(at: temp) }
      let out = temp.appendingPathComponent("result")
      let err = temp.appendingPathComponent("diagnostic")
      try Data().write(to: out)
      try Data().write(to: err)
      let output = try FileHandle(forWritingTo: out)
      let errorOutput = try FileHandle(forWritingTo: err)
      defer {
        try? output.close()
        try? errorOutput.close()
      }
      let reader = try FileHandle(forReadingFrom: out)
      defer { try? reader.close() }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: executable)
      process.currentDirectoryURL = directory
      process.environment = [
        "PATH": "/opt/homebrew/bin:/usr/bin:/bin", "HOME": temp.path, "LANG": "en_US.UTF-8",
        "TMPDIR": temp.path,
      ]
      let access = try Access.current
      let target =
        url.videoID.flatMap { URL(string: "https://www.youtube.com/watch?v=" + $0) } ?? url
      var route: [String]
      do {
        route = try cookieArguments(for: target, access: access, in: temp)
      } catch {
        guard maySync, let host = target.host?.lowercased(), access.sites[host] == .cloud,
          try await CloudSync.refresh(host, reason: .loginFailure)
        else { throw error }
        try Task.checkCancellation()
        return try await run(
          url, options, in: directory, timeout: timeout, progress: progress, maySync: false)
      }
      let input = Pipe()
      if let proxy = try access.proxyURL() {
        route += ["--config-locations", "-"]
        process.standardInput = input
        try input.fileHandleForWriting.write(contentsOf: Data("--proxy '\(proxy)'\n".utf8))
        try input.fileHandleForWriting.close()
      } else {
        process.standardInput = FileHandle.nullDevice
      }
      process.arguments =
        [
          "--ignore-config", "--no-plugin-dirs", "--no-cache-dir", "--socket-timeout", "15",
          "--retries", "2", "--extractor-retries", "2", "--retry-sleep", "http:exp=1:4",
          "--no-color", "--no-warnings",
        ] + route + options + ["--", target.absoluteString]
      process.standardOutput = output
      process.standardError = errorOutput
      try Task.checkCancellation()
      try process.run()
      let start = ContinuousClock.now
      do {
        while process.isRunning {
          try await Task.sleep(for: .milliseconds(240))
          if start.duration(to: .now) > .seconds(timeout) { throw Problem("连接超时，请检查来源后重试。") }
          if let progress, let data = try reader.read(upToCount: 65536) {
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n").reversed()
            where line.hasPrefix("OV ") {
              if let pct = Double(
                line.dropFirst(3).trimmingCharacters(in: .whitespaces).replacingOccurrences(
                  of: "%", with: ""))
              {
                progress(min(1, max(0, pct / 100)))
              }
              break
            }
          }
        }
      } catch {
        if process.isRunning { process.terminate() }
        throw error
      }
      guard process.terminationStatus == 0 else {
        let bytes = try Data(contentsOf: err)
        let diagnostic = String(decoding: bytes.suffix(4096), as: UTF8.self)
        if maySync, requiresLogin(diagnostic.lowercased()), let host = target.host?.lowercased(),
          access.sites[host] == .cloud, try await CloudSync.refresh(host, reason: .loginFailure)
        {
          try Task.checkCancellation()
          return try await run(
            url, options, in: directory, timeout: timeout, progress: progress, maySync: false)
        }
        throw error(diagnostic, code: process.terminationStatus)
      }
      return try Data(contentsOf: out, options: .mappedIfSafe)
    }
    static func metadata(_ url: URL, count: Int? = nil, offset: Int = 0) async throws -> MediaInfo {
      var flags = ["--simulate", "--dump-single-json", "--no-playlist"]
      if let count {
        flags = [
          "--simulate", "--flat-playlist", "--dump-single-json", "--yes-playlist",
          "--playlist-items",
          "\(offset + 1):\(offset + count)",
        ]
      }
      let bytes = try await run(url, flags, in: FileManager.default.temporaryDirectory, timeout: 60)
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      return try decoder.decode(MediaInfo.self, from: bytes)
    }
    static func formatOptions(_ job: Job) -> [String] {
      if job.profile == .original {
        // The highest resolution may already carry audio. Keep that track alongside the
        // best standalone audio, which comes first for playback.
        let selection: String
        if let id = job.formatID, validID(id) {
          selection = "ba+" + id + "/" + id
        } else {
          selection = "ba+bv*/b/bv"
        }
        return [
          "-f", selection, "--audio-multistreams", "--format-sort-force", "-S",
          "res,fps,hdr:12,quality,vcodec,vbr,channels,abr,asr,acodec",
        ]
      }
      if job.profile == .audio {
        return ["-f", "ba/b", "--extract-audio", "--audio-format", "m4a"]
      }
      let limit = job.profile == .mobile ? "[height<=720]" : "[height<=1080]"
      let format =
        "bv*[ext=mp4][vcodec^=avc1]" + limit + "+ba[ext=m4a]/b[ext=mp4]" + limit
        + "/bv*[ext=mp4]" + limit + "+ba[ext=m4a]/b" + limit
      return [
        "-f", format, "--merge-output-format", "mp4", "-S", "res,vcodec:h264", "--remux-video",
        "mp4",
      ]
    }
    static let videoExtensions = ["mp4", "mkv", "webm", "mov", "m4v", "ts", "flv"]
    static func original(in folder: URL) -> URL? {
      for ext in videoExtensions {
        let url = folder.appendingPathComponent("source." + ext)
        if FileManager.default.fileExists(atPath: url.path) { return url }
      }
      return nil
    }
    static func download(_ job: Job, progress: (@Sendable (Double) -> Void)? = nil) async throws
      -> String?
    {
      if youtube(job.source) {
        guard job.sourceApproved == true, job.source.videoID != nil else {
          throw Problem("请先确认此视频已获准下载。")
        }
      }
      if job.wifi {
        let isLimited = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
          let monitor = NWPathMonitor()
          monitor.pathUpdateHandler = { path in
            monitor.pathUpdateHandler = nil
            monitor.cancel()
            c.resume(returning: path.isConstrained || path.isExpensive)
          }
          monitor.start(queue: DispatchQueue(label: "OmniVideo.network"))
        }
        if isLimited { throw Problem("当前网络受限。请在非计费网络重试。") }
      }
      var flags =
        [
          "--no-playlist", "--playlist-items", "1", "--continue", "--newline", "--progress",
          "--progress-template", "download:OV %(progress._percent_str)s", "--print",
          "before_dl:TITLE %(title)s", "--no-simulate", "--no-overwrites", "-o", "page.%(ext)s",
        ] + formatOptions(job)
      if job.saveCover == true || (job.saveCover == nil && youtube(job.source)) {
        flags += ["--write-thumbnail", "--convert-thumbnails", "jpg"]
      }
      if youtube(job.source), job.markSponsors == true, job.profile != .audio {
        flags += ["--sponsorblock-mark", "sponsor", "--embed-chapters"]
      }
      if job.automaticSubtitles == true && job.subtitleLanguage != nil {
        flags.append("--write-auto-subs")
      }
      if let rate = job.rateLimit, rate > 0 { flags += ["--limit-rate", "\(rate)M"] }
      if let lang = job.subtitleLanguage, ["zh.*", "en.*", "zh.*,en.*"].contains(lang) {
        flags += [
          "--write-subs", "--sub-langs", lang, "--sub-format", "vtt/best", "--convert-subs", "srt",
        ]
      }
      let out = try await run(
        job.source, flags, in: job.workspace, timeout: 86400, progress: progress)
      try Task.checkCancellation()
      let fm = FileManager.default
      let files = try fm.contentsOfDirectory(at: job.workspace, includingPropertiesForKeys: nil)
      let extensions = job.profile == .audio ? ["m4a"] : videoExtensions
      guard
        let file = files.first(where: {
          $0.deletingPathExtension().lastPathComponent == "page"
            && extensions.contains($0.pathExtension)
        })
      else { throw Problem("未找到合并后的媒体文件，请检查所选格式和 FFmpeg。") }
      if let sub = files.first(where: {
        $0.pathExtension == "srt" && $0.lastPathComponent.hasPrefix("page.")
      }) {
        let dest = job.workspace.appendingPathComponent("字幕.srt")
        if !fm.fileExists(atPath: dest.path) { try fm.copyItem(at: sub, to: dest) }
      }
      let target =
        job.profile == .original
        ? job.workspace.appendingPathComponent("source." + file.pathExtension) : job.staging
      try fm.moveItem(at: file, to: target)
      return String(decoding: out, as: UTF8.self).split(separator: "\n").first(where: {
        $0.hasPrefix("TITLE ")
      }).map { String($0.dropFirst(6)) }
    }
  }
#endif
