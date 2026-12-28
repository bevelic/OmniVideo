import AVFoundation
import Foundation

func render(
  _ url: URL, to dest: URL, profile: Profile, range: ClosedRange<Double>? = nil, speed: Double = 1
)
  async throws
{
  let source = AVURLAsset(url: url)
  let asset: AVAsset
  if speed == 1 {
    asset = source
  } else {
    guard speed.isFinite, (0.25...4).contains(speed) else { throw Problem("不支持此倍速。") }
    let start = range?.lowerBound ?? 0
    let duration = try await source.load(.duration)
    let end = range?.upperBound ?? duration.seconds
    guard start >= 0, end > start, end <= duration.seconds + 0.001 else { throw Problem("剪辑区间无效。") }
    let selected = CMTimeRange(
      start: CMTime(seconds: start, preferredTimescale: 60000),
      duration: CMTime(seconds: end - start, preferredTimescale: 60000))
    let composition = AVMutableComposition()
    try await composition.insertTimeRange(selected, of: source, at: .zero)
    if let video = try await source.loadTracks(withMediaType: .video).first,
      let output = try await composition.loadTracks(withMediaType: .video).first
    {
      output.preferredTransform = try await video.load(.preferredTransform)
    }
    composition.scaleTimeRange(
      CMTimeRange(start: .zero, duration: selected.duration),
      toDuration: CMTimeMultiplyByFloat64(selected.duration, multiplier: 1 / speed))
    asset = composition
  }
  let preset: String
  switch profile {
  case .original: preset = AVAssetExportPresetHighestQuality
  case .hd: preset = AVAssetExportPreset1920x1080
  case .mobile: preset = AVAssetExportPreset1280x720
  case .audio: preset = AVAssetExportPresetAppleM4A
  }
  guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
    throw Problem("不支持所选格式")
  }
  if speed != 1 {
    session.audioTimePitchAlgorithm = .timeDomain
    session.timeRange = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
  }
  if speed == 1, let r = range {
    session.timeRange = CMTimeRange(
      start: CMTime(seconds: r.lowerBound, preferredTimescale: 60000),
      end: CMTime(seconds: r.upperBound, preferredTimescale: 60000))
  }
  try await session.export(to: dest, as: profile == .audio ? .m4a : .mp4)
}
func prepare(_ job: Job, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Job {
  guard job.file == nil else {
    var saved = job
    saved.stage = .ready
    saved.detail = ""
    return saved
  }
  var result = try await assemble(job, progress: progress)
  guard let file = result.file else { throw Problem("下载的媒体文件不存在。") }
  if job.customTitle != true {
    if result.title == job.source.displayTitle,
      let metadata = try? await AVURLAsset(url: file).load(.commonMetadata),
      let item = AVMetadataItem.metadataItems(
        from: metadata, filteredByIdentifier: .commonIdentifierTitle
      ).first,
      let embedded = try? await item.load(.stringValue),
      let title = MediaName.clean(embedded, site: job.platform)
    {
      result.title = title
    }
    result.title = MediaName.clean(result.title, site: job.platform) ?? job.source.displayTitle
  }
  let named = job.workspace.appendingPathComponent(result.fileStem + "." + file.pathExtension)
  if file != named {
    try FileManager.default.moveItem(at: file, to: named)
    result.local = job.id.uuidString + "/" + named.lastPathComponent
  }
  return result
}

private func assemble(_ job: Job, progress: (@Sendable (Double) -> Void)?) async throws -> Job {
  var result = job
  var source = job.staging
  try Task.checkCancellation()
  if !FileManager.default.fileExists(atPath: source.path), job.source.isFileURL {
    let granted = job.source.startAccessingSecurityScopedResource()
    defer { if granted { job.source.stopAccessingSecurityScopedResource() } }
    try FileManager.default.copyItem(at: job.source, to: source)
  }
  #if os(macOS)
    if job.webpage == true, job.profile == .original {
      if WebMedia.original(in: job.workspace) == nil {
        if let title = try await WebMedia.download(job, progress: progress),
          job.customTitle != true
        {
          result.title = title
        }
      }
      guard let original = WebMedia.original(in: job.workspace) else {
        throw Problem("找不到下载的原始文件。")
      }
      let info = try await OriginalMedia.inspect(original)
      result.trackSummary = info.summary
      result.duration = info.duration
      result.local = job.id.uuidString + "/" + original.lastPathComponent
      result.stage = .ready
      result.detail = ""
      return result
    }
    if job.webpage == true && !FileManager.default.fileExists(atPath: source.path) {
      if let title = try await WebMedia.download(job, progress: progress), job.customTitle != true {
        result.title = title
      }
    }
  #endif
  do { result.duration = try await probe(source) } catch {
    try Task.checkCancellation()
    #if os(macOS)
      if job.webpage == true && job.profile != .audio && error is UnplayableMedia {
        // Keep the downloaded original if AVFoundation cannot decode its video track.
        let copy = try await ExportFormat.compatibleCopy(source)
        result.duration = try await probe(copy)
        source = copy
      } else {
        try rejectInvalidSource(job, source: source, reason: error)
      }
    #else
      try rejectInvalidSource(job, source: source, reason: error)
    #endif
  }
  if job.profile == .audio || (job.profile != .original && job.webpage != true) {
    let audio = job.profile == .audio ? ExportFormat(rawValue: job.audioType ?? "m4a") : nil
    let next = job.workspace.appendingPathComponent(
      UUID().uuidString + "." + (audio?.rawValue ?? "mp4"))
    if let audio {
      try await audio.convert(source, to: next)
    } else {
      try await render(source, to: next, profile: job.profile)
    }
    result.duration = try await probe(next)
    source = next
  }
  result.local = job.id.uuidString + "/" + source.lastPathComponent
  result.stage = .ready
  result.detail = ""
  return result
}
private func rejectInvalidSource(_ job: Job, source: URL, reason: Error) throws -> Never {
  // An incomplete transfer must not become the input to every subsequent retry.
  if !job.source.isFileURL {
    try FileManager.default.moveItem(
      at: source, to: job.workspace.appendingPathComponent(UUID().uuidString + ".invalid"))
  }
  throw reason
}

final class Transfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  var event: (@MainActor (UUID, String?, String?) -> Void)?
  var progress: (@MainActor (UUID, Double) -> Void)?
  private let sessionID: String
  override init() {
    #if DEBUG
      if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
        sessionID = "com.bevelic.omnivideo.tests." + UUID().uuidString
      } else {
        sessionID = "com.bevelic.omnivideo.downloads"
      }
    #else
      sessionID = "com.bevelic.omnivideo.downloads"
    #endif
    super.init()
  }
  private let callbacks: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    return queue
  }()
  func download(_ url: URL, wifi: Bool) throws -> URLSessionDownloadTask {
    let access = try Access.current
    var request = try access.request(url)
    request.allowsCellularAccess = !wifi
    request.allowsExpensiveNetworkAccess = !wifi
    if access.mode == .system && access.sites[url.host?.lowercased() ?? ""] == nil {
      return session.downloadTask(with: request)
    }
    let isolated = URLSession(
      configuration: try access.configuration(), delegate: self, delegateQueue: callbacks)
    let task = isolated.downloadTask(with: request)
    isolated.finishTasksAndInvalidate()
    return task
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(RedirectGuard.checked(task, request)) }
  lazy var session: URLSession = {
    #if os(iOS)
      let config = URLSessionConfiguration.background(
        withIdentifier: sessionID)
    #else
      let config = URLSessionConfiguration.default
    #endif
    config.urlCredentialStorage = nil
    config.httpCookieStorage = nil
    config.httpMaximumConnectionsPerHost = 2
    return URLSession(configuration: config, delegate: self, delegateQueue: callbacks)
  }()
  static func staged(_ id: UUID) -> URL {
    Storage.root.appendingPathComponent(id.uuidString + ".transfer")
  }
  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    guard let token = downloadTask.taskDescription, let id = UUID(uuidString: token) else { return }
    do {
      guard let r = downloadTask.response as? HTTPURLResponse, r.statusCode == 200, let url = r.url,
        !youtube(url), !(r.mimeType ?? "").hasPrefix("text/")
      else {
        throw Problem(
          "HTTP \((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0)。请使用允许保存的媒体文件直链。")
      }
      try FileManager.default.moveItem(at: location, to: Self.staged(id))
      let title =
        r.value(forHTTPHeaderField: "Content-Disposition") == nil
        ? nil
        : r.suggestedFilename.map {
          URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
        }
      Task { @MainActor in self.event?(id, nil, title) }
    } catch { Task { @MainActor in self.event?(id, error.localizedDescription, nil) } }
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    last[ObjectIdentifier(task)] = nil
    guard let error, let token = task.taskDescription, let id = UUID(uuidString: token) else {
      return
    }
    Task { @MainActor in self.event?(id, error.localizedDescription, nil) }
  }
  private var last = [ObjectIdentifier: Date]()
  func urlSession(
    _ session: URLSession, downloadTask task: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    guard totalBytesExpectedToWrite > 0, let id = UUID(uuidString: task.taskDescription ?? ""),
      Date().timeIntervalSince(last[ObjectIdentifier(task)] ?? .distantPast) > 0.25
    else { return }
    last[ObjectIdentifier(task)] = Date()
    let value = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
    Task { @MainActor in self.progress?(id, value) }
  }
  #if os(iOS)
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
      Task { @MainActor in
        Delegate.finish?()
        Delegate.finish = nil
      }
    }
  #endif
}
