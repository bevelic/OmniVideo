import SwiftUI

struct Subscriptions: View {
  @Environment(Store.self) private var store
  @Binding var newFeed: Bool
  let refreshID: Int
  @SceneStorage("subscriptions.active") private var active = ""
  @State private var edit: Feed?
  @State private var remove: Feed?

  private var current: Feed? {
    store.library.feeds.first { $0.id.uuidString == active } ?? store.library.feeds.first
  }

  var body: some View {
    Group {
      if let feed = current {
        VStack(alignment: .leading, spacing: 0) {
          header(feed)
          ChannelVideos(feed: feed, refreshID: refreshID).id(feed.id)
        }
      } else {
        ContentUnavailableView {
          Label("还没有订阅", systemImage: "dot.radiowaves.left.and.right")
        } actions: {
          Button("添加订阅…") { newFeed = true }.buttonStyle(.glassProminent)
        }
      }
    }
    .onChange(of: store.library.feeds.map(\.id)) { old, ids in
      if let added = ids.first(where: { !old.contains($0) }) { active = added.uuidString }
    }
    .sheet(item: $edit) { FeedForm(existing: $0) }
    .confirmationDialog(
      "取消订阅并保留文件？",
      isPresented: Binding(
        get: { remove != nil }, set: { if !$0 { remove = nil } }), titleVisibility: .visible
    ) {
      Button("取消订阅", role: .destructive) {
        store.library.feeds.removeAll { $0.id == remove?.id }
        store.persist()
      }
    }
  }

  private func header(_ feed: Feed) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 12) {
        if let site = feed.url.platform {
          SiteIcon(site: site, size: 40)
        } else {
          Image(systemName: "dot.radiowaves.left.and.right").font(.title).foregroundStyle(.orange)
        }
        VStack(alignment: .leading, spacing: 4) {
          if store.library.feeds.count > 1 {
            Menu {
              ForEach(store.library.feeds) { candidate in
                Button {
                  active = candidate.id.uuidString
                } label: {
                  if feed.id == candidate.id {
                    Label(candidate.title, systemImage: "checkmark")
                  } else {
                    Text(candidate.title)
                  }
                }
              }
            } label: {
              HStack(spacing: 5) {
                Text(feed.title).font(.headline).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
              }
            }.menuIndicator(.hidden).buttonStyle(.plain).help("切换频道")
          } else {
            Text(feed.title).font(.headline).lineLimit(1)
          }
          HStack(spacing: 6) {
            Text(feed.paused ? "已暂停" : feed.automatic ? "自动下载 · " + feed.profile.label : "仅提醒")
            if let checked = feed.checked {
              Text("·")
              Text(checked, style: .relative)
                .help("上次检查 " + checked.formatted())
            }
          }.lineLimit(1).font(.caption).foregroundStyle(.secondary)
        }
        Spacer(minLength: 2)
        if store.checking.contains(feed.id) { ProgressView().controlSize(.small) }
        #if os(macOS)
          Button("编辑规则…", systemImage: "slider.horizontal.3") { edit = feed }
            .buttonStyle(.glass)
        #endif
        Menu {
          Button("编辑规则…", systemImage: "slider.horizontal.3") { edit = feed }
          Button("检查此订阅", systemImage: "arrow.clockwise") { store.refresh(feed.id) }
            .disabled(feed.paused || store.checking.contains(feed.id))
          Button(feed.paused ? "恢复" : "暂停", systemImage: feed.paused ? "play" : "pause") {
            var f = feed
            f.paused.toggle()
            store.saveFeed(f)
          }
          Divider()
          Button("取消订阅…", role: .destructive) { remove = feed }
        } label: {
          Image(systemName: "ellipsis.circle").font(.title3)
        }
        .menuIndicator(.hidden).buttonStyle(.plain).accessibilityLabel("订阅操作")
      }
      if let notice = store.backgroundNotice { Text(notice).font(.caption) }
      if let count = feed.pendingDownloads?.count, count > 0 {
        Text("等待按规则下载 · \(count)").font(.caption).foregroundStyle(.secondary)
      }
      if !feed.error.isEmpty {
        SourceError(source: feed.url, message: feed.error)
      }
    }.padding(.horizontal, 20).padding(.vertical, 14)
  }
}

enum VideoFilter: String, CaseIterable {
  case latest = "频道视频"
  case updates = "订阅更新"
  case missing = "未下载"
  case saved = "已保存"

  func results(
    _ entries: [Entry], rules: FeedRules, showAll: Bool = false,
    stages: [String: Stage] = [:], query: String = ""
  ) -> [Entry] {
    entries.filter { entry in
      if self == .missing || self == .saved {
        let stage = stages[entry.sourceKey]
        if self == .missing && stage != nil && stage != .failed { return false }
        if self == .saved && stage != .ready { return false }
      }
      return (showAll || rules.matches(entry))
        && (query.isEmpty || entry.title.localizedCaseInsensitiveContains(query))
    }
  }
}

private struct ChannelVideos: View {
  @Environment(Store.self) private var store
  let feed: Feed
  let refreshID: Int
  @State private var browser = ChannelBrowser()
  @State private var filter = VideoFilter.latest
  @State private var query = ""
  @State private var review: ReviewRequest?
  @State private var authJob: Job?
  @State private var selecting = false
  @State private var picked = Set<String>()
  @State private var showAll = false
  @State private var newItems = false
  @State private var scrollReset = 0
  @AppStorage("subscriptions.list") private var list = false

  private var canSave: Bool {
    #if os(iOS)
      return !youtube(feed.url) && feed.collection != true
    #else
      return true
    #endif
  }
  private var bulk: Bool {
    canSave && (feed.approved == true || (!youtube(feed.url) && feed.collection != true))
  }
  private var grid: Bool { !list && feed.channelPage != nil && youtube(feed.url) }
  private var statuses: ([String: Stage], [String: Job]) {
    var stages = [String: Stage]()
    var loginJobs = [String: Job]()
    for job in store.library.jobs {
      let key = job.source.mediaKey
      if stages[key] == nil || job.stage == .ready {
        stages[key] = job.stage
        loginJobs[key] = job.needsLogin ? job : nil
      }
    }
    return (stages, loginJobs)
  }

  var body: some View {
    let (stages, loginJobs) = statuses
    let rules = feed.rules
    let entries = filter == .updates ? feed.updates : browser.entries
    let source =
      rules.minutes > 0
      ? store.library.timedEntries(entries, catalog: filter == .updates ? browser.entries : [])
      : entries
    let visible = filter.results(
      source, rules: rules, showAll: showAll, stages: stages, query: query)
    VStack(spacing: 0) {
      controls
      if rules.isActive {
        ruleBar(rules, visible: visible.count, total: source.count)
      }
      Divider()
      ScrollView {
        VStack(spacing: 14) {
          if !visible.isEmpty {
            rows(visible, stages: stages, loginJobs: loginJobs)
          } else if filter == .updates || !browser.loading {
            Text(source.isEmpty ? (filter == .updates ? "暂无订阅更新" : "暂无视频") : "已加载的视频中没有匹配项")
              .foregroundStyle(.secondary).padding(.vertical, 30)
          }
          if filter != .updates { footer }
        }.padding(.horizontal, 20).padding(.vertical, 16)
      }
      .id(filter)
      .id(scrollReset)
      .scrollDismissesKeyboard(.interactively)
      .safeAreaInset(edge: .bottom) {
        if selecting { selectionBar(visible, stages: stages) }
      }
    }
    .sheet(item: $authJob) { JobAuthentication(job: $0) }
    .onAppear { if !browser.loaded && !browser.loading { browser.refresh(feed) } }
    .onChange(of: refreshID) { showLatest() }
    .onChange(of: rules) {
      showAll = false
      resetSelection()
    }
    .onChange(of: feed.updates.first?.id) { _, first in
      if let first, !browser.entries.contains(where: { $0.id == first }) {
        if browser.entries.count > ChannelPage.count || selecting {
          newItems = true
        } else if !browser.loading {
          browser.refresh(feed)
        }
      }
    }
    .onDisappear { browser.cancel() }
    .sheet(item: $review) { request in DownloadReview(request: request) { job in store.add([job]) }
    }
  }

  private func resetSelection() {
    selecting = false
    picked.removeAll()
    scrollReset += 1
  }

  private func showLatest() {
    newItems = false
    resetSelection()
    browser.refresh(feed)
  }

  private func ruleBar(_ rules: FeedRules, visible: Int, total: Int) -> some View {
    HStack(spacing: 8) {
      Image(
        systemName: showAll
          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
      )
      .foregroundStyle(showAll ? Color.secondary : Color.accentColor)
      Text(showAll ? "已忽略筛选" : "按规则筛选").fontWeight(.medium).fixedSize()
      Text("\(visible) / \(total)").monospacedDigit().foregroundStyle(.secondary).fixedSize()
        .accessibilityIdentifier("ruleCount")
      #if os(macOS)
        Text(rules.summary).lineLimit(1).foregroundStyle(.secondary).help(rules.summary)
      #endif
      Spacer(minLength: 0)
      Button(showAll ? "应用规则" : "显示全部") {
        showAll.toggle()
        resetSelection()
      }.buttonStyle(.borderless).fixedSize().accessibilityIdentifier("toggleRules")
    }
    .font(.callout).padding(.horizontal, 20).padding(.bottom, 12)
  }

  private var controls: some View {
    HStack(spacing: 10) {
      Picker("显示", selection: $filter) {
        ForEach(
          VideoFilter.allCases.filter { canSave || $0 == .latest || $0 == .updates }, id: \.self
        ) { item in
          Text(item.rawValue).tag(item)
        }
      }.labelsHidden()
        #if os(macOS)
          .pickerStyle(.segmented).fixedSize().controlGlass()
        #else
          .pickerStyle(.menu).controlGlass()
        #endif
      if newItems && !selecting {
        Button("查看新视频") {
          filter = .latest
          showLatest()
        }.buttonStyle(.borderless)
      } else if filter == .latest && browser.loaded && !feed.rules.isActive {
        Text("已加载 \(browser.entries.count)").font(.caption.monospacedDigit())
          .foregroundStyle(.secondary).lineLimit(1).accessibilityIdentifier("catalogCount")
      }
      Spacer(minLength: 2)
      #if os(macOS)
        TextField("搜索已加载视频", text: $query).textFieldStyle(.roundedBorder)
          .frame(maxWidth: 190)
      #endif
      if feed.channelPage != nil && youtube(feed.url) {
        Button(list ? "网格视图" : "列表视图", systemImage: list ? "square.grid.2x2" : "list.bullet") {
          list.toggle()
        }.labelStyle(.iconOnly).buttonStyle(.borderless).help(list ? "网格视图" : "列表视图")
      }
      if bulk {
        Button(selecting ? "取消" : "选择") {
          picked.removeAll()
          selecting.toggle()
        }.buttonStyle(.borderless)
      }
    }.padding(.horizontal, 20).padding(.bottom, 12)
  }

  @ViewBuilder
  private func rows(_ entries: [Entry], stages: [String: Stage], loginJobs: [String: Job])
    -> some View
  {
    #if os(macOS)
      let minimum: CGFloat = 208
    #else
      let minimum: CGFloat = 148
    #endif
    let columns =
      grid
      ? [GridItem(.adaptive(minimum: minimum, maximum: 330), spacing: 16, alignment: .top)]
      : [GridItem(.flexible())]
    let trigger = entries[entries.count - min(6, max(1, entries.count / 4))].id
    LazyVGrid(columns: columns, alignment: .leading, spacing: grid ? 20 : 10) {
      ForEach(entries) { entry in
        let stage = stages[entry.sourceKey]
        let selectable = selecting && eligible(entry, stage: stage)
        VideoTile(
          entry: entry, grid: grid, stage: stage,
          login: loginJobs[entry.sourceKey].map { job in { authJob = job } },
          actionable: canSave && (feed.channelPage != nil || entry.enclosure != nil),
          selecting: selecting, selectable: selectable, picked: picked.contains(entry.id)
        ) {
          if selecting {
            guard selectable else { return }
            if !picked.insert(entry.id).inserted { picked.remove(entry.id) }
          } else {
            download(entry)
          }
        }
        .onScrollVisibilityChange(threshold: 0.1) { showing in
          if showing && entry.id == trigger && filter == .latest && query.isEmpty
            && browser.issue == nil
          {
            browser.next(feed)
          }
        }
      }
    }
  }

  @ViewBuilder private var footer: some View {
    HStack {
      if let issue = browser.issue {
        SourceError(source: feed.url, message: issue)
        Button("重试") { browser.retry(feed) }
      } else if browser.loading {
        ProgressView().controlSize(.small)
        Text(browser.loaded ? "正在加载更多…" : "正在读取最新视频…")
      } else if browser.more {
        Text("已加载 \(browser.entries.count) 个视频").foregroundStyle(.secondary)
        Button("加载更多") { browser.next(feed) }.buttonStyle(.glass).accessibilityIdentifier(
          "moreVideos")
      } else if browser.loaded && !browser.entries.isEmpty {
        Text("已显示来源提供的 \(browser.entries.count) 项").foregroundStyle(.secondary)
      }
    }.font(.callout).frame(maxWidth: .infinity).padding(.vertical, 12)
  }

  private func eligible(_ entry: Entry, stage: Stage?) -> Bool {
    stage == nil && feed.download(for: entry) != nil
  }
  private func selectionBar(_ visible: [Entry], stages: [String: Stage]) -> some View {
    HStack {
      Button("选择当前结果") {
        picked.formUnion(visible.filter { eligible($0, stage: stages[$0.sourceKey]) }.map(\.id))
      }
      Button("清空") { picked.removeAll() }
      Spacer()
      Button("加入队列（\(picked.count)）") {
        var added = Set<String>()
        let jobs = (browser.entries + feed.updates).compactMap { entry -> Job? in
          guard picked.contains(entry.id), stages[entry.sourceKey] == nil,
            added.insert(entry.id).inserted
          else { return nil }
          return feed.download(for: entry)
        }
        if !jobs.isEmpty { store.add(jobs) }
        picked.removeAll()
        selecting = false
      }.buttonStyle(.glassProminent).disabled(picked.isEmpty)
    }.padding(12).glassEffect(in: .rect(cornerRadius: 22)).padding(12)
  }
  private func download(_ item: Entry) {
    if feed.channelPage != nil, let url = item.link {
      review = ReviewRequest(
        url: url, profile: feed.profile, directory: feed.directory, title: item.title,
        folder: feed.title, origin: feed.url.absoluteString + "#" + item.id,
        approval: feed.approved == true, rate: feed.rateLimit,
        language: feed.subtitleLanguage, wifi: feed.wifi)
    } else if let job = feed.download(for: item) {
      store.add([job])
    }
  }
}

extension FeedRules {
  fileprivate var summary: String {
    var parts = [String]()
    if !include.isEmpty { parts.append("包含 " + include.joined(separator: "、")) }
    if !exclude.isEmpty { parts.append("排除 " + exclude.joined(separator: "、")) }
    if minutes > 0 { parts.append("至少 \(minutes) 分钟") }
    return parts.joined(separator: " · ")
  }
}

private struct VideoTile: View {
  let entry: Entry
  let grid: Bool
  let stage: Stage?
  let login: (() -> Void)?
  let actionable: Bool
  let selecting: Bool
  let selectable: Bool
  let picked: Bool
  let action: () -> Void
  @Environment(\.openURL) private var openURL

  var body: some View {
    Group {
      if grid {
        VStack(alignment: .leading, spacing: 9) {
          artwork
          HStack(alignment: .top, spacing: 8) {
            title
            Spacer(minLength: 0)
            controls
          }
        }
      } else {
        HStack(spacing: 12) {
          if entry.link?.videoID != nil { artwork.frame(width: 106) }
          title
          Spacer(minLength: 0)
          controls
        }.padding(.vertical, 4)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
      .contextMenu {
        if let link = entry.link {
          Button("打开原网页", systemImage: "safari") { openURL(link) }
        }
        if actionable && !selecting && stage == nil {
          Button("下载…", systemImage: "arrow.down.circle", action: action)
        }
      }
  }

  private var artwork: some View {
    Button(action: activate) {
      EntryArtwork(entry: entry)
        .overlay(alignment: .bottomTrailing) {
          if let time = entry.seconds {
            Text(
              Duration.seconds(time).formatted(
                .time(pattern: time >= 3600 ? .hourMinuteSecond : .minuteSecond))
            )
            .font(.caption2.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 3)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5)).padding(7)
          }
        }
        .overlay {
          if picked { RoundedRectangle(cornerRadius: 12).strokeBorder(.tint, lineWidth: 3) }
        }
    }.buttonStyle(.plain).accessibilityLabel(entry.title)
  }
  @ViewBuilder private var title: some View {
    if entry.link != nil || selecting {
      Button(action: activate) {
        Text(entry.title).font(.body.weight(.medium)).foregroundStyle(.primary)
          .multilineTextAlignment(.leading).lineLimit(2).fixedSize(
            horizontal: false, vertical: true)
      }.buttonStyle(.plain)
    } else {
      Text(entry.title).lineLimit(2)
    }
  }
  private func activate() {
    if selecting { if selectable { action() } } else if let link = entry.link { openURL(link) }
  }

  @ViewBuilder private var controls: some View {
    if selecting && selectable {
      Button(
        picked ? "取消选择" : "选择视频", systemImage: picked ? "checkmark.circle.fill" : "circle",
        action: action
      )
      .buttonStyle(.borderless).labelStyle(.iconOnly).font(.title3)
    } else if let login, !selecting {
      Button("检查登录状态", systemImage: "person.crop.circle.badge.exclamationmark", action: login)
        .labelStyle(.iconOnly).buttonStyle(.borderless).font(.title3).foregroundStyle(.orange)
        .help("上次下载需要登录，点击检查认证")
    } else if let stage {
      let symbol =
        switch stage {
        case .ready: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle"
        case .paused: "pause.circle"
        case .queued: "clock"
        default: "arrow.down.circle.dotted"
        }
      Image(systemName: symbol).font(.title3)
        .foregroundStyle(
          stage == .ready ? Color.green : stage == .failed ? Color.orange : Color.secondary
        )
        .help(stage.rawValue).accessibilityLabel(stage.rawValue)
    } else if actionable && !selecting {
      Button("下载…", systemImage: "arrow.down.circle", action: action)
        .font(.title3).labelStyle(.iconOnly).buttonStyle(.borderless).help("下载…")
    }
  }
}
