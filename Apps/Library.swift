import Foundation
import SQLite3

enum Profile: String, Codable, CaseIterable, Identifiable {
  case original = "原始文件"
  case hd = "最高 1080p"
  case mobile = "最高 720p"
  case audio = "仅音频"
  var id: String { rawValue }
  var label: String {
    #if os(macOS)
      self == .original ? "最高画质" : rawValue
    #else
      rawValue
    #endif
  }
}
enum Stage: String, Codable {
  case queued = "排队中"
  case receiving = "下载中"
  case paused = "已暂停"
  case processing = "正在处理"
  case failed = "未完成"
  case ready = "已保存"
  case exporting = "待导出"
}
struct Job: Identifiable, Codable {
  var id = UUID()
  var source: URL
  var title: String
  var profile: Profile
  var directory: Data?
  var folder: String = ""
  var wifi = false
  var webpage: Bool?
  var origin: String?
  var sourceApproved: Bool?
  var subtitleLanguage: String?
  var rateLimit: Int?
  var formatID: String?
  var favorite: Bool?
  var audioType: String?
  var saveCover: Bool?
  var automaticSubtitles: Bool?
  var markSponsors: Bool?
  var customTitle: Bool?
  var stage = Stage.queued
  var detail = ""
  var attempt: UUID?
  var local: String?
  var trackSummary: String?
  var delivered: String?
  var duration = 0.0
  var file: URL? { local.map { Storage.root.appendingPathComponent($0) } }
  var workspace: URL { Storage.root.appendingPathComponent(id.uuidString) }
  var staging: URL {
    workspace.appendingPathComponent("source." + (webpage == true ? "mp4" : source.mediaExtension))
  }
}
struct BatchIndex {
  private struct Key: Hashable {
    let value: String
    let profile: Profile
    let directory: Data?
    let folder: String
    let page: Bool
    let format: String?
    let subtitles: String?
    let audio: String?
    let cover: Bool
    let autoSubs: Bool
    let sponsors: Bool
  }
  private var keys = Set<Key>()
  init(_ jobs: [Job]) { for job in jobs { _ = include(job) } }
  mutating func include(_ job: Job) -> Bool {
    func key(_ value: String) -> Key {
      Key(
        value: value, profile: job.profile, directory: job.directory, folder: job.folder,
        page: job.webpage == true, format: job.formatID, subtitles: job.subtitleLanguage,
        audio: job.audioType, cover: job.saveCover ?? youtube(job.source),
        autoSubs: job.automaticSubtitles == true, sponsors: job.markSponsors == true)
    }
    let urlKey = key(job.source.mediaKey)
    let origin = job.origin.map { key("feed:" + $0) }
    guard !keys.contains(urlKey), origin.map({ !keys.contains($0) }) ?? true else { return false }
    keys.insert(urlKey)
    if let origin { keys.insert(origin) }
    return true
  }
}
extension URL {
  var mediaExtension: String {
    let e = pathExtension.lowercased()
    return ["mp4", "mov", "mp3", "m4a", "wav", "m4v", "aac", "aiff", "caf", "flac"].contains(e)
      ? e : "mp4"
  }
}
struct Feed: Identifiable, Codable {
  var id = UUID()
  var url: URL
  var title: String
  var filter = ""
  var exclude = ""
  var minimum = 0
  var approved: Bool?
  var collection: Bool?
  var subtitleLanguage: String?
  var rateLimit: Int?
  var automatic = false
  var history = false
  var wifi = true
  var profile = Profile.original
  var interval = 30
  var directory: Data?
  var paused = false
  var checked: Date?
  var attempted: Date?
  var error = ""
  var seen = [String]()
  var updates = [Entry]()
  var schedule: FeedSchedule?
  var pendingDownloads: [Entry]?
  var lastEnqueued: Date?
  var enqueuedToday: Int?
  var rules: FeedRules { FeedRules(include: filter, exclude: exclude, minutes: minimum) }
}
struct DownloadPreset: Identifiable, Codable {
  var id = UUID()
  var name: String
  var profile: Profile
  var directory: Data?
  var rate: Int?
  var language: String?
}
struct Library: Codable {
  var jobs = [Job]()
  var feeds = [Feed]()
  var directory: Data?
  var defaultProfile = Profile.original
  var shortcut: Bool?
  var siteRules: [String: SiteRule]?
  var sharedLinks: [URL]?
  var shortcuts: [String]?
  var hideUpdates: Bool?
  var watching: Bool?
  var watchDirect: Bool?
  var concurrentLimit: Int?
  var presets: [DownloadPreset]?
}
// SQLite serializes connection access. Writes are ordered on the store’s serial queue.
final class Storage: @unchecked Sendable {
  static let root: URL = {
    #if DEBUG
      if ProcessInfo.processInfo.environment["OV_UI_TEST"] != nil
        || NSClassFromString("XCTestCase") != nil
        || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
      {
        return FileManager.default.temporaryDirectory.appendingPathComponent(
          (ProcessInfo.processInfo.environment["OV_UI_TEST"].flatMap(UUID.init(uuidString:))
            ?? UUID()).uuidString + "-Media")
      }
    #endif
    #if os(macOS)
      return URL.applicationSupportDirectory.appendingPathComponent("com.bevelic.omnivideo/Media")
    #else
      return URL.documentsDirectory.appendingPathComponent("Media")
    #endif
  }()
  private var db: OpaquePointer?
  private var failure: Problem {
    Problem(db.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开资料库")
  }
  init(url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard
      sqlite3_open_v2(
        url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        == SQLITE_OK
    else { throw failure }
    guard
      sqlite3_exec(
        db, "CREATE TABLE IF NOT EXISTS library(id INTEGER PRIMARY KEY,json BLOB NOT NULL)", nil,
        nil, nil) == SQLITE_OK
    else { throw failure }
  }
  deinit { sqlite3_close(db) }
  func load() throws -> Library {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT json FROM library WHERE id=1", -1, &stmt, nil) == SQLITE_OK
    else { throw failure }
    defer { sqlite3_finalize(stmt) }
    switch sqlite3_step(stmt) {
    case SQLITE_DONE: return Library()
    case SQLITE_ROW:
      guard let data = sqlite3_column_blob(stmt, 0) else { throw failure }
      return try JSONDecoder().decode(
        Library.self, from: Data(bytes: data, count: Int(sqlite3_column_bytes(stmt, 0))))
    default: throw failure
    }
  }
  func write(_ state: Library) throws {
    let data = try JSONEncoder().encode(state)
    var stmt: OpaquePointer?
    guard
      sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO library VALUES(1,?)", -1, &stmt, nil)
        == SQLITE_OK
    else { throw failure }
    defer { sqlite3_finalize(stmt) }
    guard data.count <= Int(Int32.max) else { throw Problem("资料库过大，未写入。") }
    try data.withUnsafeBytes { buffer in
      guard
        sqlite3_bind_blob(
          stmt, 1, buffer.baseAddress, Int32(buffer.count),
          unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
        sqlite3_step(stmt) == SQLITE_DONE
      else { throw failure }
    }
  }
}
func makeBookmark(_ url: URL) throws -> Data {
  let access = url.startAccessingSecurityScopedResource()
  defer { if access { url.stopAccessingSecurityScopedResource() } }
  #if os(macOS)
    return try url.bookmarkData(
      options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
  #else
    return try url.bookmarkData(
      options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
  #endif
}
func folderURL(_ bookmark: Data) throws -> URL {
  var stale = false
  #if os(macOS)
    let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
  #else
    let options: URL.BookmarkResolutionOptions = [.withoutUI]
  #endif
  let url = try URL(
    resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
  guard !stale else { throw Problem("目录授权已失效，请重新选择文件夹。") }
  return url
}
func deliver(_ job: Job) throws -> String {
  guard let data = job.directory, let file = job.file else { throw Problem("缺少输出文件") }
  let base = try folderURL(data)
  let scope = base.startAccessingSecurityScopedResource()
  defer { if scope { base.stopAccessingSecurityScopedResource() } }
  guard try base.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
    throw Problem("目录不可用")
  }
  let fm = FileManager.default
  let folder = job.folder.isEmpty ? base : base.appendingPathComponent(core(0, job.folder))
  if folder != base {
    if fm.fileExists(atPath: folder.path) {
      guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
        throw Problem("无法写入符号链接")
      }
    } else {
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    }
  }
  let target = folder.appendingPathComponent(
    core(0, job.title) + " [" + job.id.uuidString.prefix(8) + "]." + file.pathExtension)
  try copyOutput(file, to: target)
  let files = try fm.contentsOfDirectory(
    at: job.workspace, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
  for source in files {
    let suffix: String
    if source.lastPathComponent == "字幕.srt" {
      suffix = "srt"
    } else if source.lastPathComponent == "page.jpg" {
      suffix = "jpg"
    } else if source.lastPathComponent.hasPrefix("page."), source.pathExtension == "srt" {
      suffix = String(source.lastPathComponent.dropFirst(5))
    } else {
      continue
    }
    let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true else {
      throw Problem("附件不是普通文件。")
    }
    try copyOutput(source, to: target.deletingPathExtension().appendingPathExtension(suffix))
  }
  return target.path
}
private func copyOutput(_ file: URL, to target: URL) throws {
  let fm = FileManager.default
  let folder = target.deletingLastPathComponent()
  let tmp = folder.appendingPathComponent(".\(UUID()).part")
  if fm.fileExists(atPath: target.path),
    try target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
    fm.contentsEqual(atPath: file.path, andPath: target.path)
  {
    return
  }
  try fm.copyItem(at: file, to: tmp)
  do {
    let sizes: Set<URLResourceKey> = [.fileSizeKey]
    guard
      try tmp.resourceValues(forKeys: sizes).fileSize
        == file.resourceValues(forKeys: sizes).fileSize
    else { throw Problem("文件大小不匹配") }
    try fm.moveItem(at: tmp, to: target)
  } catch {
    try fm.removeItem(at: tmp)
    throw error
  }
}
