import AVFoundation
import Foundation

enum ExportFormat: String, CaseIterable, Identifiable {
  case mp4, m4a
  #if os(macOS)
    case mp3, wav, flac, opus, mov, mkv, webm
  #endif
  var id: String { rawValue }

  func convert(_ source: URL, to dest: URL) async throws {
    guard source.isFileURL, dest.isFileURL, !FileManager.default.fileExists(atPath: dest.path)
    else { throw Problem("请换用空闲的输出位置。") }
    try Task.checkCancellation()
    if self == .mp4 || self == .m4a {
      try await render(source, to: dest, profile: self == .mp4 ? .original : .audio)
      _ = try await probe(dest)
      return
    }
    #if os(macOS)
      let args: [String]
      switch self {
      case .mp3: args = ["-vn", "-c:a", "libmp3lame", "-q:a", "2"]
      case .wav: args = ["-vn", "-c:a", "pcm_s16le"]
      case .flac: args = ["-vn", "-c:a", "flac"]
      case .opus: args = ["-vn", "-c:a", "libopus", "-b:a", "160k"]
      case .mov:
        args = ["-c:v", "libx264", "-preset", "fast", "-c:a", "aac", "-movflags", "+faststart"]
      case .webm:
        args = [
          "-c:v", "libvpx-vp9", "-cpu-used", "5", "-crf", "31", "-b:v", "0", "-c:a", "libopus",
        ]
      case .mkv: args = ["-c", "copy"]
      case .mp4, .m4a: return
      }
      try await Self.runFFmpeg(source, to: dest, options: args)
    #endif
  }
  #if os(macOS)
    static func compatibleCopy(_ source: URL, destination: URL? = nil) async throws -> URL {
      let output =
        destination
        ?? source.deletingLastPathComponent().appendingPathComponent(
          UUID().uuidString + ".mp4")
      try await runFFmpeg(
        source, to: output,
        options: [
          "-map", "0:V:0", "-map", "0:a:0?", "-c:v", "libx264", "-preset", "veryfast",
          "-crf", "19", "-threads", "4", "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2",
          "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart",
        ], mediaOnly: true)
      return output
    }
    private static func runFFmpeg(
      _ source: URL, to dest: URL, options: [String], mediaOnly: Bool = false
    ) async throws {
      try Task.checkCancellation()
      let exe = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
      guard FileManager.default.isExecutableFile(atPath: exe.path) else {
        throw Problem("未找到 FFmpeg。请在 Mac 安装后重试。")
      }
      let temp = dest.deletingLastPathComponent().appendingPathComponent(
        UUID().uuidString + "." + dest.pathExtension)
      defer { try? FileManager.default.removeItem(at: temp) }
      let p = Process()
      p.executableURL = exe
      var input = ["-nostdin", "-n", "-loglevel", "error", "-protocol_whitelist", "file"]
      if mediaOnly { input += ["-format_whitelist", "mov,matroska,webm,mpegts,flv"] }
      p.arguments = input + ["-i", source.path, "-map_metadata", "-1"] + options + [temp.path]
      p.standardInput = FileHandle.nullDevice
      p.standardError = FileHandle.nullDevice
      p.standardOutput = FileHandle.nullDevice
      try p.run()
      do {
        while p.isRunning { try await Task.sleep(for: .milliseconds(160)) }
      } catch {
        if p.isRunning { p.terminate() }
        throw error
      }
      try Task.checkCancellation()
      guard p.terminationStatus == 0,
        (try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0
      else { throw Problem("转换失败（\(p.terminationStatus)），请检查源文件是否包含所需音视频轨道。") }
      try FileManager.default.moveItem(at: temp, to: dest)
    }
  #endif
}
