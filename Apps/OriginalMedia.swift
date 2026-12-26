#if os(macOS)
  import AVFoundation
  import Foundation

  struct OriginalMedia: Decodable {
    struct Stream: Decodable {
      let codecType: String
      let codecName: String?
      let width: Int?
      let height: Int?
    }
    struct Container: Decodable { let duration: String? }
    let streams: [Stream]
    let format: Container

    static func inspect(_ file: URL) async throws -> (duration: Double, summary: String) {
      let tool = URL(fileURLWithPath: "/opt/homebrew/bin/ffprobe")
      guard FileManager.default.isExecutableFile(atPath: tool.path) else {
        throw Problem("未找到 ffprobe，请安装 FFmpeg 后重试。")
      }
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: folder) }
      let url = folder.appendingPathComponent("streams.json")
      try Data().write(to: url)
      let log = try FileHandle(forWritingTo: url)
      defer { try? log.close() }
      let process = Process()
      process.executableURL = tool
      process.arguments = [
        "-v", "error", "-protocol_whitelist", "file", "-format_whitelist",
        "mov,matroska,webm,mpegts,flv",
        "-show_entries", "stream=codec_type,codec_name,width,height:format=duration", "-of", "json",
        file.path,
      ]
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = log
      process.standardError = FileHandle.nullDevice
      try Task.checkCancellation()
      try process.run()
      let start = ContinuousClock.now
      do {
        while process.isRunning {
          try await Task.sleep(for: .milliseconds(80))
          if start.duration(to: .now) > .seconds(25) { throw Problem("读取音视频轨道超时。") }
        }
      } catch {
        if process.isRunning { process.terminate() }
        throw error
      }
      guard process.terminationStatus == 0 else { throw Problem("无法校验下载的媒体文件，请重试。") }
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      let result = try decoder.decode(Self.self, from: Data(contentsOf: url))
      guard let duration = result.format.duration.flatMap(Double.init), duration.isFinite,
        duration > 0
      else { throw Problem("下载的媒体时长无效，请重试。") }
      var details = [String]()
      if let video = result.streams.first(where: { $0.codecType == "video" }) {
        if let w = video.width, let h = video.height { details.append("\(w)×\(h)") }
        if let codec = video.codecName { details.append(codec.uppercased()) }
      }
      if let audio = result.streams.first(where: { $0.codecType == "audio" })?.codecName {
        details.append(audio.uppercased())
      }
      guard !details.isEmpty else { throw Problem("下载的文件没有可识别的音视频轨道。") }
      return (duration, details.joined(separator: " · "))
    }

    static func needsPreview(_ url: URL) async throws -> Bool {
      if ["mkv", "webm", "flv", "ts"].contains(url.pathExtension.lowercased()) { return true }
      let asset = AVURLAsset(url: url)
      guard try await asset.load(.isPlayable) else { return true }
      for track in try await asset.load(.tracks)
      where track.mediaType == .video || track.mediaType == .audio {
        if try await !track.load(.isPlayable) { return true }
      }
      return false
    }
  }
#endif
