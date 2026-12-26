#if os(iOS)
  import BackgroundTasks
  import Foundation
  enum Refresh { static let identifier = "com.bevelic.omnivideo.refresh" }
  extension Store {
    func requestRefresh() {
      let scheduler = BGTaskScheduler.shared
      scheduler.cancel(taskRequestWithIdentifier: Refresh.identifier)
      guard library.feeds.contains(where: { !$0.paused }) else { return }
      let request = BGAppRefreshTaskRequest(identifier: Refresh.identifier)
      request.earliestBeginDate = Date(timeIntervalSinceNow: 900)
      do { try scheduler.submit(request) } catch {
        backgroundNotice = "后台刷新暂不可用。打开应用后补查。"
        return
      }
      backgroundNotice = nil
    }
    func refreshInBackground() async {
      await start()
      requestRefresh()
      checkDue()
      while !checking.isEmpty && !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      }
      await flush()
    }
  }
#endif
