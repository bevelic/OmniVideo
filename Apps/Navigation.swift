import SwiftUI

extension View {
  func controlGlass() -> some View {
    padding(.horizontal, 8).padding(.vertical, 6)
      .glassEffect(.regular, in: .rect(cornerRadius: 18))
  }
}

struct WorkspaceBackground: View {
  @Environment(\.accessibilityReduceTransparency) private var solid
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Rectangle().fill(.background).overlay {
      if !solid {
        LinearGradient(
          colors: [
            .accentColor.opacity(scheme == .dark ? 0.08 : 0.055), .clear, .indigo.opacity(0.025),
          ],
          startPoint: .topLeading, endPoint: .bottomTrailing
        )
      }
    }.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
  }
}

#if os(macOS)
  struct Sidebar: View {
    @Environment(Store.self) private var store
    @Binding var page: Page

    var body: some View {
      let counts = store.library.jobs.reduce(into: (active: 0, failed: 0)) { result, job in
        switch job.queueGroup {
        case .running: result.active += 1
        case .failed: result.failed += 1
        default: break
        }
      }
      List(selection: $page) {
        Section("下载") {
          row(.downloads, color: .blue)
          row(.queue, color: .blue, count: counts.active, failures: counts.failed)
          row(.browse, color: .cyan)
        }
        Section("资料库") {
          row(.media, color: .indigo)
          row(.favorites, color: .pink)
          row(.studio, color: .purple)
        }
        Section("自动化") {
          row(.feeds, color: .orange, count: store.library.feeds.count)
          row(.monitor, color: .teal, count: store.inbox.count)
        }
      }
      .listStyle(.sidebar)
      .navigationTitle("OmniVideo")
      .navigationSplitViewColumnWidth(min: 202, ideal: 226, max: 300)
      .safeAreaInset(edge: .bottom, spacing: 0) {
        GlassEffectContainer(spacing: 8) {
          HStack(spacing: 8) {
            Button {
              page = .sites
            } label: {
              Label("平台设置", systemImage: Page.sites.icon).frame(maxWidth: .infinity)
            }
            .foregroundStyle(page == .sites ? Color.accentColor : Color.primary)
            SettingsLink { Label("设置", systemImage: "gearshape") }
              .accessibilityLabel("设置")
          }
          .labelStyle(.titleAndIcon).controlSize(.large).buttonStyle(.glass)
        }
        .padding(.horizontal, 12).padding(.vertical, 14)
      }
    }

    private func row(_ destination: Page, color: Color, count: Int = 0, failures: Int = 0)
      -> some View
    {
      HStack(spacing: 8) {
        Image(systemName: destination.icon)
          .font(.system(size: 16, weight: .medium)).foregroundStyle(color)
          .frame(width: 21).accessibilityHidden(true)
        Text(destination == .downloads ? "新建下载" : destination.rawValue)
          .fontWeight(page == destination ? .semibold : .regular).lineLimit(1).layoutPriority(1)
        Spacer(minLength: 0)
        if destination == .monitor && store.library.watching == true {
          Image(systemName: "waveform").foregroundStyle(.green).accessibilityLabel("正在监听")
        }
        if count > 0 {
          Text(count.formatted()).monospacedDigit().foregroundStyle(.secondary)
            .help(destination == .queue ? "进行中 \(count) 项" : "\(count) 项")
            .accessibilityLabel(destination == .queue ? "进行中 \(count) 项" : "\(count) 项")
        }
        if failures > 0 {
          Label(failures.formatted(), systemImage: "exclamationmark.circle.fill")
            .font(.caption.weight(.medium)).labelStyle(.titleAndIcon).foregroundStyle(.orange)
            .accessibilityLabel("异常 \(failures) 项").help("异常 \(failures) 项")
        }
      }
      .padding(.vertical, 6).contentShape(Rectangle()).tag(destination)
    }
  }
#endif

enum QueueGroup: String, CaseIterable {
  case all = "全部"
  case running = "进行中"
  case paused = "已暂停"
  case saved = "已保存"
  case failed = "异常"
}

extension Job {
  var queueGroup: QueueGroup {
    switch stage {
    case .ready: .saved
    case .paused: .paused
    case .failed: .failed
    case .exporting where !detail.isEmpty: .failed
    default: .running
    }
  }
  var needsLogin: Bool {
    stage == .failed && !source.isFileURL && needsAuthentication(detail)
  }
}

func needsAuthentication(_ reason: String) -> Bool {
  [
    "要求登录", "请登录", "未登录", "重新登录", "需要登录", "有效 Cookie", "认证文件", "有效的 Cookie", "HTTP 401", "sign in",
    "login required",
  ].contains {
    reason.localizedCaseInsensitiveContains($0)
  }
}

struct AuthenticationAction: View {
  let source: URL
  var previous = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        Image(systemName: "person.crop.circle.badge.exclamationmark")
        let name = source.platform.map { " " + $0.name + " " } ?? ""
        Text((previous ? "上次下载需要登录" : "需要登录") + " · 检查" + name + "认证")
        Image(systemName: "chevron.right").font(.caption2)
      }.font(.callout.weight(.medium))
        .foregroundStyle(.orange).multilineTextAlignment(.leading)
        .padding(.vertical, 4).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityIdentifier("configureAuthentication")
  }
}

struct JobAuthentication: View {
  @Environment(Store.self) private var store
  let job: Job

  var body: some View {
    NetworkSettings(siteName: job.source.authHost) {
      if let current = store.library.jobs.first(where: { $0.id == job.id }),
        current.stage == .failed
      {
        store.retry(current)
      }
    }
  }
}

struct SourceError: View {
  let source: URL
  let message: String
  @State private var configure = false

  var body: some View {
    if needsAuthentication(message) {
      AuthenticationAction(source: source) { configure = true }
        .sheet(isPresented: $configure) { NetworkSettings(siteName: source.authHost) }
    } else {
      Text(message).foregroundStyle(.orange).font(.callout).lineLimit(3)
    }
  }
}
