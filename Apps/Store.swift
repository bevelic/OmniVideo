import SwiftUI
import UserNotifications

@MainActor @Observable
final class Store {
  var library = Library()
  var issue: String?
  var loading = true
  var inbox = [URL]()
  var shortcutURL: URL?
  @ObservationIgnored var listener: Task<Void, Never>?
  var backgroundNotice: String?
  func flush() async {
    await withCheckedContinuation { continuation in io.async { continuation.resume() } }
  }
  var checking = Set<UUID>()
  var progress = [UUID: Double]()
  private var disk: Storage?
  private let io = DispatchQueue(label: "OmniVideo.storage")
  private let transfer = Transfer()
  private var suspended = [UUID: URLSessionDownloadTask]()
  private var tasks = [UUID: URLSessionDownloadTask]()
  private var workers = [UUID: Task<Void, Never>]()
  private var halted = false
  private var running = false
  private var pending = Set<URL>()
  func start(database: URL? = nil) async {
    guard !running else { return }
    running = true
    do {
      let db = try await Task.detached {
        try FileManager.default.createDirectory(at: Storage.root, withIntermediateDirectories: true)
        let db = try Storage(
          url: database
            ?? URL.applicationSupportDirectory.appendingPathComponent(
              "com.bevelic.omnivideo/queue.sqlite"))
        return (db, try db.load())
      }.value
      disk = db.0
      library = db.1
      transfer.event = { [weak self] token, error, filename in
        self?.received(token, error, filename)
      }
      transfer.progress = { [weak self] token, value in
        if self?.library.jobs.contains(where: { $0.attempt == token && $0.stage == .receiving })
          == true
        {
          self?.progress[token] = value
        }
      }
      let live = await transfer.session.allTasks
      for i in library.jobs.indices {
        let job = library.jobs[i]
        if job.stage == .paused, let token = job.attempt,
          let task = live.first(where: { $0.taskDescription == token.uuidString })
            as? URLSessionDownloadTask
        {
          suspended[job.id] = task
          continue
        }
        guard
          [.receiving, .processing].contains(job.stage)
            || (job.stage == .exporting && job.detail.isEmpty)
        else { continue }
        if let token = job.attempt,
          let t = live.first(where: { $0.taskDescription == token.uuidString })
            as? URLSessionDownloadTask
        {
          tasks[job.id] = t
          t.resume()
        } else if let token = job.attempt,
          FileManager.default.fileExists(atPath: Transfer.staged(token).path)
        {
          received(token, nil)
        } else {
          library.jobs[i].stage = .queued
        }
      }
      loading = false
      persist()
      if database != nil { return }
      #if os(macOS)
        listen(library.watching == true)
        if library.shortcut == true { setShortcut(true) }
      #endif
      foreground()
      Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(60)) } catch { return }
          guard let self else { return }
          self.checkDue()
        }
      }
    } catch {
      issue = error.localizedDescription
      halted = true
    }
  }
  #if os(macOS)
    func setShortcut(_ active: Bool) {
      do {
        try HotKey.shared.configure(active, store: self)
        library.shortcut = active
      } catch {
        library.shortcut = false
        issue = error.localizedDescription
      }
      persist()
    }
  #endif
  func foreground() {
    guard !loading else { return }
    #if os(iOS)
      if let dir = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.com.bevelic.omnivideo")
      {
        do {
          for file in try FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)
          where file.pathExtension == "pending" && !pending.contains(file) {
            guard let url = webURL(try String(contentsOf: file, encoding: .utf8)) else { continue }
            pending.insert(file)
            if url.directMedia && !youtube(url) {
              add([library.link(url)])
            } else {
              var shared = library.sharedLinks ?? []
              if !shared.contains(url) { shared.insert(url, at: 0) }
              library.sharedLinks = shared
            }
            persist {
              do {
                try FileManager.default.removeItem(at: file)
                self.pending.remove(file)
              } catch { self.issue = error.localizedDescription }
            }
          }
        } catch { issue = error.localizedDescription }
      }
    #endif
    checkDue()
  }
  func persist(_ done: (@MainActor () -> Void)? = nil) {
    guard let disk, !halted else { return }
    let snapshot = library
    io.async {
      do {
        try disk.write(snapshot)
        Task { @MainActor in
          guard !self.halted else { return }
          done?()
          self.schedule()
        }
      } catch {
        Task { @MainActor in
          self.halted = true
          self.issue = "无法保存队列，已停止调度。" + error.localizedDescription
        }
      }
    }
  }
  func add(_ jobs: [Job], saveWhenEmpty: Bool = false) {
    var batch = BatchIndex(library.jobs)
    var accepted = [Job]()
    for job in jobs {
      if youtube(job.source) {
        #if os(macOS)
          guard job.sourceApproved == true, job.source.videoID != nil, job.webpage == true else {
            issue = "请在下载面板中确认视频地址和来源授权。"
            continue
          }
        #else
          issue = "iPhone 支持获准保存的媒体直链，网页视频请在 Mac 上打开。"
          continue
        #endif
      }
      guard batch.include(job) else {
        if jobs.count == 1 && job.origin == nil { issue = "已存在 · " + job.title }
        continue
      }
      accepted.append(job)
    }
    if !accepted.isEmpty {
      library.jobs.insert(contentsOf: accepted.reversed(), at: 0)
    }
    if !accepted.isEmpty || saveWhenEmpty { persist() }
  }
  func update(_ job: Job) {
    guard let i = library.jobs.firstIndex(where: { $0.id == job.id }) else { return }
    library.jobs[i] = job
    persist()
  }
  func remove(_ job: Job) {
    guard tasks[job.id] == nil, workers[job.id] == nil else { return }
    suspended.removeValue(forKey: job.id)?.cancel()
    library.jobs.removeAll { $0.id == job.id }
    persist()
  }
  func pause(_ job: Job) {
    if let worker = workers[job.id] {
      worker.cancel()
      return
    }
    var j = job
    if let t = tasks.removeValue(forKey: j.id) {
      t.suspend()
      suspended[j.id] = t
      j.stage = .paused
      j.detail = ""
      update(j)
      return
    }
    if let token = j.attempt { progress.removeValue(forKey: token) }
    j.attempt = nil
    j.stage = .paused
    j.detail = ""
    update(j)
  }
  func retry(_ job: Job) {
    guard workers[job.id] == nil, tasks[job.id] == nil else { return }
    var j = job
    j.stage = .queued
    j.detail = ""
    update(j)
  }
  private func schedule() {
    guard !loading, !halted else { return }
    while tasks.count + workers.count < min(6, max(1, library.concurrentLimit ?? 2)),
      let i = library.jobs.lastIndex(where: { $0.stage == .queued })
    {
      var job = library.jobs[i]
      do {
        try FileManager.default.createDirectory(
          at: job.workspace, withIntermediateDirectories: true)
        if let task = suspended.removeValue(forKey: job.id), task.state == .suspended {
          tasks[job.id] = task
          job.stage = .receiving
          library.jobs[i] = job
          let id = job.id
          persist { if self.tasks[id] === task { task.resume() } }
          continue
        }
        let token = UUID()
        job.attempt = token
        if job.webpage == true || job.source.isFileURL
          || FileManager.default.fileExists(atPath: job.staging.path)
          || job.local != nil
        {
          job.stage = .processing
          library.jobs[i] = job
          process(job)
        } else {
          let t = try transfer.download(job.source, wifi: job.wifi)
          t.taskDescription = token.uuidString
          tasks[job.id] = t
          job.stage = .receiving
          library.jobs[i] = job
          persist { if self.tasks[job.id] === t { t.resume() } }
        }
      } catch {
        job.stage = .failed
        job.detail = error.localizedDescription
        update(job)
      }
    }
  }
  private func received(_ token: UUID, _ error: String?, _ filename: String? = nil) {
    progress[token] = nil
    guard
      var job = library.jobs.first(where: {
        $0.attempt == token && [.receiving, .paused, .queued].contains($0.stage)
      })
    else { return }
    suspended[job.id] = nil
    tasks[job.id] = nil
    do {
      if let error { throw Problem(error) }
      if job.customTitle != true, job.title == job.source.displayTitle,
        let title = MediaName.clean(filename, site: job.platform)
      {
        job.title = title
      }
      try FileManager.default.moveItem(at: Transfer.staged(token), to: job.staging)
      job.stage = .processing
      update(job)
      process(job)
    } catch {
      job.stage = .failed
      job.detail = error.localizedDescription
      update(job)
    }
  }
  private func process(_ job: Job) {
    workers[job.id] = Task { [self] in
      var j = job
      do {
        j = try await prepare(job) { [weak self] value in
          Task { @MainActor in
            guard let token = job.attempt, let self, self.workers[job.id] != nil else { return }
            self.progress[token] = value
          }
        }
        if j.directory != nil {
          j.stage = .exporting
          update(j)
          let frozen = j
          if let id = WebDAVTarget.id(j.directory) {
            j.delivered = try await WebDAVTarget.find(id).upload(frozen)
          } else {
            j.delivered = try await Task.detached { try deliver(frozen) }.value
          }
          j.stage = .ready
        }
      } catch {
        j.stage = Task.isCancelled ? .paused : (j.local == nil ? .failed : .exporting)
        j.detail = error.localizedDescription
      }
      if let token = job.attempt { progress[token] = nil }
      workers[j.id] = nil
      update(j)
    }
  }
  func checkDue() {
    CloudSync.checkDue()
    let now = Date()
    var jobs = [Job]()
    var changed = false
    for i in library.feeds.indices where library.feeds[i].pendingDownloads != nil {
      let previous = library.feeds[i].pendingDownloads?.count
      jobs += library.feeds[i].releasePending(at: now)
      if previous != library.feeds[i].pendingDownloads?.count { changed = true }
    }
    if changed { add(jobs, saveWhenEmpty: true) }
    for f in library.feeds
    where !f.paused && now.timeIntervalSince(f.attempted ?? .distantPast) >= Double(f.interval * 60)
    { refresh(f.id) }
  }
  func saveFeed(_ f: Feed) {
    if let index = library.feeds.firstIndex(where: { $0.id == f.id }) {
      var edited = f
      let current = library.feeds[index]
      edited.seen = current.seen
      edited.checked = current.checked
      edited.attempted = current.attempted
      edited.updates = current.updates
      edited.pendingDownloads = edited.automatic ? current.pendingDownloads : nil
      edited.enqueuedToday = current.enqueuedToday
      edited.lastEnqueued = current.lastEnqueued
      library.feeds[index] = edited
    } else if library.feeds.contains(where: { $0.url == f.url }) {
      issue = "已经订阅此来源"
      return
    } else {
      library.feeds.append(f)
    }
    persist()
    if !f.paused { refresh(f.id) }
  }
  func refresh(_ id: UUID) {
    guard let f = library.feeds.first(where: { $0.id == id }), checking.insert(id).inserted else {
      return
    }
    Task {
      defer { checking.remove(id) }
      let result = await Task { try await f.items() }.result
      guard let i = library.feeds.firstIndex(where: { $0.id == id }), !library.feeds[i].paused
      else { return }
      library.feeds[i].attempted = Date()
      switch result {
      case .success(let entries):
        let previous = library.feeds[i].updates.first?.id
        let jobs = library.feeds[i].ingest(entries)
        add(jobs, saveWhenEmpty: true)
        if let item = library.feeds[i].updates.first, item.id != previous,
          library.feeds[i].schedule?.isQuiet(at: Date(), calendar: .current) != true
        {
          let content = UNMutableNotificationContent()
          content.title = f.title
          content.body = item.title
          let center = UNUserNotificationCenter.current()
          if await center.notificationSettings().authorizationStatus == .authorized {
            do {
              try await center.add(
                UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil))
            } catch { issue = error.localizedDescription }
          }
        }
      case .failure(let error):
        library.feeds[i].error = error.localizedDescription
        persist()
      }
    }
  }
}
