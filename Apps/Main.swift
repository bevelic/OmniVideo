import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import WebKit

#if os(iOS)
  import BackgroundTasks
  final class Delegate: NSObject, UIApplicationDelegate {
    static var finish: (() -> Void)?
    func application(
      _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
      completionHandler: @escaping () -> Void
    ) { Self.finish = completionHandler }
  }
#endif
@main struct OmniVideo: App {
  @Environment(\.openWindow) var openWindow
  @State var store = Store()
  #if os(iOS)
    @UIApplicationDelegateAdaptor(Delegate.self) var delegate
  #endif
  var body: some Scene {
    WindowGroup(id: "home") {
      Home().environment(store).task {
        #if DEBUG
          if let id = ProcessInfo.processInfo.environment["OV_UI_TEST"],
            let key = UUID(uuidString: id)
          {
            await store.start(
              database: URL.temporaryDirectory.appendingPathComponent(key.uuidString))
            return
          }
          if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        #endif
        await store.start()

      }
      #if os(macOS)
        .frame(minWidth: 840, minHeight: 570)
      #endif
    }
    #if os(macOS)
      .defaultSize(width: 1100, height: 730)
    #else
      .backgroundTask(.appRefresh(Refresh.identifier)) {
        await store.refreshInBackground()
      }
    #endif
    #if os(macOS)
      Settings { Preferences().environment(store).frame(width: 520, height: 540) }
      MenuBarExtra("OmniVideo", systemImage: "arrow.down.circle") {
        Button("打开 OmniVideo") {
          NSApp.activate(ignoringOtherApps: true)
          if let main = NSApp.windows.first(where: { $0.canBecomeMain }) {
            main.makeKeyAndOrderFront(nil)
          } else {
            openWindow(id: "home")
          }
        }
        Button("检查订阅") { for f in store.library.feeds where !f.paused { store.refresh(f.id) } }
        Button("退出 OmniVideo") { NSApp.terminate(nil) }
      }
    #endif
  }
}
enum Page: String, CaseIterable, Identifiable {
  case downloads = "下载"
  case queue = "下载队列"
  case feeds = "订阅"
  case browse = "浏览器"
  case sites = "平台设置"
  case monitor = "链接监听"
  case media = "媒体库"
  case favorites = "收藏"
  case studio = "工具箱"
  var id: String { rawValue }
  var icon: String {
    switch self {
    case .downloads: "plus.circle"
    case .queue: "arrow.down.circle"
    case .feeds: "dot.radiowaves.left.and.right"
    case .browse: "safari"
    case .sites: "square.grid.2x2"
    case .monitor: "doc.on.clipboard"
    case .media: "rectangle.stack"
    case .favorites: "heart"
    case .studio: "slider.horizontal.3"
    }
  }
}
struct Home: View {
  @Environment(Store.self) var store
  @Environment(\.scenePhase) var phase
  @SceneStorage("home.section") var page: Page = .downloads
  @State var editing: Job?
  @State var preferences = false
  @State var importing = false
  @State var input = ""
  @State var batch = false
  @State var review: ReviewRequest?
  @State var feed = false
  @State var feedAddress = ""
  @State private var channelRefresh = 0
  @State var siteSheet = false
  @State private var showFavorites = false
  @State private var tabs = BrowserTabs()
  @State var collection: URL?
  @State var choices = false
  @State var playlist = false
  var body: some View {
    Group {
      #if os(macOS)
        NavigationSplitView {
          Sidebar(page: $page)
        } detail: {
          content(page)
        }
      #else
        TabView(selection: $page) {
          ForEach([Page.downloads, .queue, .browse, .feeds, .media]) { p in
            Tab(p == .queue ? "队列" : p.rawValue, systemImage: p.icon, value: p) {
              NavigationStack { content(p) }
            }
          }
        }.tabBarMinimizeBehavior(.onScrollDown)
      #endif
    }
    .disabled(store.loading && store.issue == nil)
    .sheet(isPresented: $preferences) { NavigationStack { Preferences() } }
    .sheet(isPresented: $showFavorites) {
      NavigationStack {
        Jobs(section: .favorites, editing: $editing, create: {}, importFiles: {}).navigationTitle(
          "收藏"
        )
        .toolbar { Button("完成") { showFavorites = false } }
        .sheet(item: $editing) { job in Studio(job: job) }
      }
    }
    .sheet(isPresented: $siteSheet) {
      NavigationStack {
        PlatformsView(browse: browse).navigationTitle("平台设置").toolbar {
          ToolbarItem(placement: .confirmationAction) { Button("完成") { siteSheet = false } }
        }
      }
    }
    .sheet(item: $review) { request in DownloadReview(request: request) { job in enqueue([job]) } }
    .sheet(item: $editing) { job in Studio(job: job) }
    .sheet(isPresented: $batch) {
      Batch(input: input, profile: store.library.defaultProfile) { jobs in enqueue(jobs) }
    }
    .sheet(isPresented: $feed) { FeedForm(address: feedAddress) }
    #if os(macOS)
      .confirmationDialog("处理频道或播放列表", isPresented: $choices, titleVisibility: .visible) {
        Button("选择视频下载…") { playlist = true }
        Button("添加订阅…") { subscribe(collection?.absoluteString ?? "") }
        Button("取消", role: .cancel) {}
      }
      .sheet(isPresented: $playlist) {
        if let collection { PlaylistView(url: collection, submit: enqueue) }
      }
      .onChange(of: store.shortcutURL) { _, url in
        if let url {
          store.shortcutURL = nil
          open(url)
        }
      }
    #endif
    .fileImporter(
      isPresented: $importing, allowedContentTypes: [.movie, .audio], allowsMultipleSelection: true
    ) { result in
      do {
        enqueue(
          try result.get().map { Job(source: $0, title: $0.displayTitle, profile: .original) })
      } catch { store.issue = error.localizedDescription }
    }
    .alert(
      "OmniVideo",
      isPresented: Binding(get: { store.issue != nil }, set: { if !$0 { store.issue = nil } })
    ) {
      Button("好") { store.issue = nil }
    } message: {
      Text(store.issue ?? "")
    }
    .onChange(of: phase) { _, state in
      if state == .active { store.foreground() }
      #if os(iOS)
        if state == .background { store.requestRefresh() }
      #endif
    }
  }
  @ViewBuilder func content(_ p: Page) -> some View {
    Group {
      switch p {
      case .downloads:
        Start(
          input: $input, submit: submit, options: open, batch: { batch = true },
          subscribe: { subscribe("") },
          sites: showSites, browse: browse, navigate: { page = $0 }, inspect: inspect)
      case .queue, .media, .favorites:
        Jobs(
          section: p, editing: $editing, create: { page = .downloads },
          importFiles: { importing = true })
      case .feeds:
        Subscriptions(
          newFeed: Binding(get: { feed }, set: { if $0 { subscribe("") } else { feed = false } }),
          refreshID: channelRefresh)
      case .browse:
        Browser(tabs: tabs) { url, source, title in
          if source == url && source.isCollection {
            open(source)
            return
          }
          let config = store.library.review(source)
          review = ReviewRequest(
            url: url, profile: config.profile, directory: config.directory, title: title,
            rate: config.rate, language: config.language, site: source.platform)
        }
      case .sites: PlatformsView(browse: browse)
      case .monitor:
        #if os(macOS)
          LinkMonitor(
            review: open,
            batch: {
              input = $0.map(\.absoluteString).joined(separator: "\n")
              batch = true
            })
        #endif
      case .studio: Toolbox(importFiles: { importing = true })
      }
    }.background { WorkspaceBackground() }.navigationTitle(p == .downloads ? "新建下载" : p.rawValue)
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        if p == .feeds {
          Button("刷新频道并检查订阅", systemImage: "arrow.clockwise") {
            channelRefresh += 1
            for f in store.library.feeds where !f.paused { store.refresh(f.id) }
          }.disabled(store.library.feeds.isEmpty)
          Button("添加订阅…", systemImage: "plus") { subscribe("") }
        }
        if [.downloads, .queue, .media, .studio, .favorites].contains(p) {
          Button("导入文件…", systemImage: "folder.badge.plus") { importing = true }.keyboardShortcut(
            "o"
          ).help("导入文件")
          #if os(macOS)
            Button("批量添加…", systemImage: "plus") {
              input = ""
              batch = true
            }.keyboardShortcut("n").help("批量添加")
          #endif
        }
        #if os(iOS)
          if p == .media { Button("收藏", systemImage: "heart") { showFavorites = true } }
          Button("设置", systemImage: "gearshape") { preferences = true }
        #endif
      }
  }
  func browse(_ url: URL) {
    siteSheet = false
    tabs.open(url)
    page = .browse
  }
  func showSites() {
    #if os(macOS)
      page = .sites
    #else
      siteSheet = true
    #endif
  }
  func enqueue(_ jobs: [Job]) {
    let keys = Set(jobs.map { $0.source.mediaKey })
    store.add(jobs)
    store.inbox.removeAll { keys.contains($0.mediaKey) }
    input = ""
    page = .queue
  }
  func inspect(_ feed: Feed, _ item: Entry) {
    guard let url = item.enclosure ?? item.link else {
      page = .feeds
      return
    }
    review = ReviewRequest(
      url: url, profile: feed.profile, directory: feed.directory, title: item.title,
      folder: feed.title, origin: feed.url.absoluteString + "#" + item.id,
      approval: feed.approved == true, rate: feed.rateLimit, language: feed.subtitleLanguage,
      wifi: feed.wifi)
  }
  func subscribe(_ address: String) {
    feedAddress = address
    page = .feeds
    feed = true
  }
  func open(_ url: URL) {
    if url.isCollection {
      #if os(macOS)
        collection = url
        choices = true
      #else
        subscribe(url.absoluteString)
      #endif
    } else {
      review = store.library.review(url)
    }
  }
  func submit() {
    if input.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("@")
      && !input.contains("://")
    {
      subscribe(input)
      return
    }
    let urls = LinkInput.urls(input)
    guard let url = urls.first else {
      store.issue = "没有找到视频链接。请粘贴 http 或 https 地址。"
      return
    }
    if urls.count > 1 {
      input = urls.map(\.absoluteString).joined(separator: "\n")
      batch = true
      return
    }
    if ["rss", "atom", "xml"].contains(url.pathExtension.lowercased()) {
      subscribe(url.absoluteString)
      return
    }
    #if os(iOS)
      if !url.directMedia && !youtube(url)
        && (url.platform != nil || ["html", "htm"].contains(url.pathExtension.lowercased()))
      {
        input = ""
        browse(url)
        return
      }
    #endif
    if url.directMedia && !youtube(url) { enqueue([store.library.link(url)]) } else { open(url) }
  }
}
private struct TransferProgress: View {
  @Environment(Store.self) var store
  let token: UUID
  var body: some View {
    if let value = store.progress[token] {
      HStack {
        ProgressView(value: value)
        Text(value, format: .percent.precision(.fractionLength(0))).font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
    } else {
      ProgressView().controlSize(.small)
    }
  }
}
struct Jobs: View {
  @Environment(Store.self) var store
  let section: Page
  @Binding var editing: Job?
  let create: () -> Void
  let importFiles: () -> Void
  var media: Bool { section != .queue }
  @State var filter = QueueGroup.all
  @State private var authJob: Job?
  @State var search = ""
  @State var remove: Job?
  func toggleFavorite(_ job: Job) {
    var updated = job
    updated.favorite = job.favorite != true
    store.update(updated)
  }
  @State var redirect: Job?
  var body: some View {
    let jobs = store.library.jobs.filter {
      (!media || $0.local != nil)
        && (section != .favorites || $0.favorite == true)
        && (filter == .all || filter == $0.queueGroup)
        && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search))
    }
    Group {
      if media {
        ScrollView {
          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 158, maximum: 280), spacing: 18)],
            alignment: .leading, spacing: 22
          ) {
            ForEach(jobs) { j in
              VStack(alignment: .leading, spacing: 7) {
                MediaThumbnail(job: j).overlay(alignment: .bottomTrailing) {
                  Text(Duration.seconds(j.duration).formatted(.time(pattern: .minuteSecond))).font(
                    .caption.monospacedDigit()
                  ).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.72), in: Capsule()).padding(7)
                }
                Text(j.title).font(.headline).lineLimit(2)
                HStack {
                  Text(j.platform?.name ?? j.source.host ?? "本地文件").lineLimit(1)
                  Spacer()
                  Button(
                    j.favorite == true ? "取消收藏" : "收藏",
                    systemImage: j.favorite == true ? "heart.fill" : "heart"
                  ) { toggleFavorite(j) }.labelStyle(.iconOnly).buttonStyle(.glass).controlSize(
                    .small)
                }.font(.caption).foregroundStyle(.secondary)
              }.contentShape(Rectangle()).onTapGesture { editing = j }
                .contextMenu {
                  Button("播放与编辑") { editing = j }
                  Button(j.favorite == true ? "取消收藏" : "收藏") { toggleFavorite(j) }
                  if let file = j.file {
                    ShareLink(item: file)
                    #if os(macOS)
                      Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    #endif
                  }
                  if j.stage == .ready {
                    Button("另存到…") {
                      redirect = j
                    }
                  }
                  Button("移除记录…") { remove = j }
                }
            }
          }.padding(20)
        }
      } else {
        VStack(spacing: 0) {
          HStack {
            Picker("显示", selection: $filter) {
              ForEach(QueueGroup.allCases, id: \.self) { Text($0.rawValue) }
            }.labelsHidden()
              #if os(macOS)
                .pickerStyle(.segmented).frame(maxWidth: 390).controlGlass()
              #else
                .pickerStyle(.menu).controlGlass()
              #endif
            Spacer()
            Menu {
              Button("全部暂停", systemImage: "pause") {
                for j in jobs
                where [.receiving, .queued].contains(j.stage)
                  || (j.stage == .processing && j.webpage == true)
                { store.pause(j) }
              }
              Button("全部继续", systemImage: "play") {
                for j in jobs where j.stage == .paused { store.retry(j) }
              }
              Button("重试失败任务", systemImage: "arrow.clockwise") {
                for j in jobs where j.stage == .failed { store.retry(j) }
              }
            } label: {
              Image(systemName: "ellipsis.circle")
            }.menuStyle(.borderlessButton).fixedSize().padding(7).glassEffect().accessibilityLabel(
              "队列操作")
          }.padding(.horizontal, 18).padding(.vertical, 10)
          List(jobs) { j in
            HStack(spacing: 12) {
              if j.file != nil {
                MediaThumbnail(job: j).frame(width: 76).onTapGesture { editing = j }
              } else if let site = j.platform {
                SiteIcon(site: site)
              } else {
                Image(systemName: "arrow.down.circle").font(.title2).foregroundStyle(.tint)
              }
              VStack(alignment: .leading, spacing: 5) {
                Text(j.title.isEmpty ? j.source.host ?? "媒体" : j.title).lineLimit(2).onTapGesture {
                  if j.file != nil { editing = j }
                }
                Text(
                  [
                    j.stage.rawValue, j.trackSummary ?? j.profile.label,
                    j.platform?.name ?? j.source.host ?? "本地",
                    j.duration > 0
                      ? Duration.seconds(j.duration).formatted(.time(pattern: .minuteSecond)) : nil,
                  ].compactMap { $0 }.joined(separator: " · ")
                ).font(.caption).foregroundStyle(.secondary)
                if let token = j.attempt, j.stage == .receiving || j.stage == .processing {
                  TransferProgress(token: token)
                }
                if j.needsLogin {
                  AuthenticationAction(source: j.source, previous: true) { authJob = j }
                } else if !j.detail.isEmpty {
                  Text(j.detail).foregroundStyle(.orange).font(.caption)
                }
                if let dest = j.delivered {
                  Text(dest).lineLimit(1).truncationMode(.middle).font(.caption2).foregroundStyle(
                    .secondary)
                }
              }
              Spacer()
              if [.receiving, .queued].contains(j.stage)
                || (j.webpage == true && j.stage == .processing)
              {
                Button("暂停", systemImage: "pause") { store.pause(j) }
              }
              if j.stage == .failed || j.stage == .paused
                || (j.stage == .exporting && !j.detail.isEmpty)
              {
                Button(
                  j.stage == .paused ? "继续" : "重试",
                  systemImage: j.stage == .paused ? "play" : "arrow.clockwise"
                ) { store.retry(j) }
              }
              if let file = j.file {
                #if os(macOS)
                  Button("在访达中显示", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                  }
                #else
                  ShareLink(item: file)
                #endif
                Button("播放与编辑", systemImage: "play.fill") { editing = j }
              }
            }.padding(.vertical, 8).labelStyle(.iconOnly).buttonStyle(.borderless)
              .contentShape(Rectangle())
              .contextMenu {
                if j.stage == .failed && !j.source.isFileURL {
                  Button("检查网络与认证") { authJob = j }
                }
                if j.file != nil {
                  Button("打开工作室") { editing = j }
                  if j.stage == .ready || (j.stage == .exporting && !j.detail.isEmpty) {
                    Button("另存到…") {
                      redirect = j
                    }
                  }
                }
                if ![Stage.receiving, .processing, .exporting].contains(j.stage)
                  || (j.stage == .exporting && !j.detail.isEmpty)
                {
                  Button("移除记录…") { remove = j }
                }
              }
          }.listStyle(.inset).scrollContentBackground(.hidden)
        }
      }
    }
    .sheet(item: $authJob) { j in
      JobAuthentication(job: j)
    }
    .onChange(of: section) {
      filter = .all
      search = ""
    }
    .sheet(item: $redirect) { selected in
      DestinationPicker(current: selected.directory) { data in
        var job = selected
        job.directory = data
        job.delivered = nil
        store.retry(job)
      }
    }
    .searchable(text: $search, prompt: "搜索标题")
    .overlay {
      if jobs.isEmpty {
        if search.isEmpty && filter == .all {
          ContentUnavailableView {
            Label(
              section == .favorites ? "还没有收藏" : media ? "媒体库为空" : "队列为空", systemImage: section.icon)
          } actions: {
            if section != .favorites {
              Button(media ? "导入文件…" : "新建下载") { if media { importFiles() } else { create() } }
                .buttonStyle(.glassProminent)
            }
          }
        } else {
          ContentUnavailableView.search(text: search.isEmpty ? filter.rawValue : search)
        }
      }
    }
    .confirmationDialog(
      "移除记录并保留文件？",
      isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
      titleVisibility: .visible
    ) {
      Button("移除记录", role: .destructive) { if let item = remove { store.remove(item) } }
    }
  }
}
