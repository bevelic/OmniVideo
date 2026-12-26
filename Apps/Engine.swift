import AVFoundation
import Foundation

func core(_ mode: Int32, _ a: String, _ b: String = "") -> String {
  let p = ov(mode, a, b)
  defer { ov_free(p) }
  return String(cString: p)
}
struct Problem: LocalizedError {
  var errorDescription: String?
  init(_ reason: String) { errorDescription = reason }
}
func webURL(_ text: String) -> URL? {
  guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
    ["https", "http"].contains(url.scheme?.lowercased()), url.host != nil, url.user == nil,
    url.password == nil
  else { return nil }
  return url
}
func youtube(_ url: URL) -> Bool {
  let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
  return ["youtube.com", "youtu.be", "youtube-nocookie.com", "googlevideo.com"].contains {
    host == $0 || host.hasSuffix("." + $0)
  }
}
struct UnplayableMedia: LocalizedError {
  var errorDescription: String? { "系统无法播放此编码，请选择其他画质或格式。" }
}
func probe(_ file: URL) async throws -> Double {
  let asset = AVURLAsset(url: file)
  let seconds = try await asset.load(.duration).seconds
  guard seconds.isFinite, seconds > 0 else {
    throw Problem("无法读取媒体时长。请检查文件是否完整。")
  }
  guard try await asset.load(.isPlayable) else { throw UnplayableMedia() }
  return seconds
}
