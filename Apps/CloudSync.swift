import Foundation

struct CloudPlan: Codable, Equatable, Sendable {
  var id = UUID()
  var minutes: Int
  var lastSuccess = Date()
  var failure: String?
  var attempted: Date?
  var verification: SiteCheck?

  func due(at now: Date, onLoginFailure: Bool = false) -> Bool {
    guard minutes > 0 else { return false }
    let delay = onLoginFailure ? 300 : TimeInterval(minutes) * 60
    return now.timeIntervalSince(attempted ?? lastSuccess) >= delay
  }
}

@MainActor
enum CloudSync {
  private static var tasks = [String: Task<Bool, Error>]()

  static func checkDue() {
    do {
      let access = try Access.current
      for (host, plan) in access.cloudPlans ?? [:]
      where plan.due(at: Date()) && tasks[host] == nil && access.sites[host] == .cloud {
        Task {
          do { _ = try await refresh(host, reason: .scheduled) } catch { report(error, host: host) }
        }
      }
    } catch { report(error, host: nil) }
  }

  private static func report(_ error: Error, host: String?) {
    // Background failures are surfaced on the site row, never in a log containing the URL.
    NotificationCenter.default.post(
      name: .cloudStatusChanged, object: nil,
      userInfo: ["message": host == nil ? "无法读取同步设置。" : "CookieCloud 同步失败，请检查站点设置。"])
  }

  enum Reason { case scheduled, loginFailure, manual }

  static func enable(_ host: String, minutes: Int) async throws -> Int {
    let host = try Access.domain(host)
    let account = try CookieCloud.saved()
    let access = try Access.current
    let jar = try await account.pull(host: host, using: access)
    try Task.checkCancellation()
    var latest = try Access.current
    guard latest.sites[host] == access.sites[host],
      latest.cloudPlans?[host]?.id == access.cloudPlans?[host]?.id,
      try CookieCloud.saved() == account
    else { throw Problem("配置已修改，请重试。") }
    let plan = CloudPlan(minutes: minutes)
    var plans = latest.cloudPlans ?? [:]
    plans[host] = plan
    latest.cloudPlans = plans
    latest.sites[host] = .cloud
    latest.browserLogins?.remove(host)
    try LocalConfig.shared.save(jar, as: "site/" + host)
    try latest.persist()
    try await verify(host, using: latest, plan: plan)
    return CookieImport.count(jar)
  }

  private static func verify(_ host: String, using access: Access, plan: CloudPlan) async throws {
    guard host == "www.youtube.com" else { return }
    let result = try await SiteCheck.run(host, using: access)
    var latest = try Access.current
    guard latest.cloudPlans?[host]?.id == plan.id,
      latest.cloudPlans?[host]?.lastSuccess == plan.lastSuccess
    else { return }
    latest.cloudPlans?[host]?.verification = result
    try latest.persist()
  }

  static func refresh(_ host: String, reason: Reason) async throws -> Bool {
    if let task = tasks[host] { return try await task.value }
    let access = try Access.current
    guard access.sites[host] == .cloud, let plan = access.cloudPlans?[host],
      reason == .manual || plan.due(at: Date(), onLoginFailure: reason == .loginFailure)
    else { return false }

    let task = Task { @MainActor in
      defer {
        tasks[host] = nil
        NotificationCenter.default.post(name: .cloudStatusChanged, object: nil)
      }
      var result = plan
      result.attempted = Date()
      do {
        let account = try CookieCloud.saved()
        let jar = try await account.pull(host: host, using: access)
        // Discard an old response if the user replaced or removed this account meanwhile.
        var latest = try Access.current
        guard latest.cloudPlans?[host]?.id == plan.id, latest.sites[host] == .cloud else {
          return false
        }
        let changed = try LocalConfig.shared.value("site/" + host) != jar
        if changed { try LocalConfig.shared.save(jar, as: "site/" + host) }
        result.failure = nil
        result.lastSuccess = Date()
        result.verification = nil
        result.minutes = latest.cloudPlans?[host]?.minutes ?? plan.minutes
        latest.cloudPlans?[host] = result
        try latest.persist()
        try await verify(host, using: latest, plan: result)
        return changed
      } catch {
        var latest = try Access.current
        if latest.cloudPlans?[host]?.id == plan.id {
          result.failure = (error as? Problem)?.errorDescription ?? "同步失败，请重试。"
          latest.cloudPlans?[host]?.failure = result.failure
          latest.cloudPlans?[host]?.attempted = result.attempted
          try latest.persist()
        }
        throw error
      }
    }
    tasks[host] = task
    return try await task.value
  }
}

extension Notification.Name {
  static let cloudStatusChanged = Notification.Name("OmniVideo.cloudStatusChanged")
}
