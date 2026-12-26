import SwiftUI
import UserNotifications
import WebKit

struct FolderPicker: View {
  @Binding var directory: Data?
  var fallback = "应用资料库"
  @State var show = false
  @State var error = ""
  var body: some View {
    HStack {
      Button("保存位置…", systemImage: "folder") { show = true }
      Spacer()
      Text(directory.map { (try? folderURL($0).lastPathComponent) ?? "需重新授权" } ?? fallback)
        .foregroundStyle(.secondary)
      if directory != nil { Button("还原") { directory = nil } }
    }
    .fileImporter(isPresented: $show, allowedContentTypes: [.folder]) { r in
      do {
        directory = try makeBookmark(r.get())
        error = ""
      } catch { self.error = error.localizedDescription }
    }
    if !error.isEmpty { Text(error).foregroundStyle(.orange) }
  }
}
struct Preferences: View {
  @State private var network = false
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  @State var status = ""
  var body: some View {
    @Bindable var s = store
    Form {
      Section {
        Button {
          network = true
        } label: {
          HStack(spacing: 12) {
            Image(systemName: "globe").font(.title2).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
              Text("网络与认证").font(.headline)
              Text("站点登录、CookieCloud 与代理").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
          }.padding(.vertical, 5).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("networkSettings")
      }
      Section("下载") {
        Picker("默认格式", selection: $s.library.defaultProfile) {
          ForEach(Profile.allCases) { Text($0.label).tag($0) }
        }
        FolderPicker(directory: $s.library.directory)
        Stepper(
          "同时下载 \(s.library.concurrentLimit ?? 2) 项",
          value: Binding(
            get: { store.library.concurrentLimit ?? 2 },
            set: {
              store.library.concurrentLimit = $0
              store.persist()
            }), in: 1...6)
        #if os(macOS)
          Toggle(
            "用 ⌘⇧D 添加剪贴板链接",
            isOn: Binding(get: { store.library.shortcut == true }, set: { store.setShortcut($0) }))
        #endif
      }
      Section("首页") {
        Toggle(
          "显示订阅更新",
          isOn: Binding(
            get: { store.library.hideUpdates != true },
            set: {
              store.library.hideUpdates = !$0
              store.persist()
            }))
        if store.library.shortcuts != nil {
          Button("还原默认平台") {
            store.library.shortcuts = nil
            store.persist()
          }
        }
      }
      if let presets = store.library.presets, !presets.isEmpty {
        Section("下载预设") {
          ForEach(presets) { item in
            HStack {
              Text(item.name)
              Spacer()
              Text(item.profile.label).foregroundStyle(.secondary)
              Button("移除", role: .destructive) {
                store.library.presets?.removeAll { $0.id == item.id }
                store.persist()
              }
            }
          }
        }
      }
      Button("允许订阅通知…") {
        Task {
          do {
            status =
              try await UNUserNotificationCenter.current().requestAuthorization(options: [
                .alert, .sound,
              ]) ? "已开启通知" : "通知已关闭"
          } catch { status = error.localizedDescription }
        }
      }
      if !status.isEmpty { Text(status) }
      Text("OmniVideo v0.1.0").foregroundStyle(.secondary)
    }.formStyle(.grouped).scrollContentBackground(.hidden).background { WorkspaceBackground() }
      .navigationTitle("设置")
      .sheet(isPresented: $network) { NetworkSettings() }
      .onChange(of: s.library.defaultProfile) { store.persist() }
      .onChange(of: s.library.directory) { store.persist() }
      .toolbar { Button("完成") { dismiss() } }
  }
}
struct Batch: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  @State var input: String
  @State var profile: Profile
  var submit: ([Job]) -> Void
  @State var approved = false
  func supported(_ url: URL) -> Bool {
    #if os(macOS)
      return !url.isCollection && (!youtube(url) || url.videoID != nil)
    #else
      return !youtube(url) && !url.isCollection && (url.platform == nil || url.directMedia)
    #endif
  }
  @State var rate: Int?
  @State var language: String?
  @State var siteDefaults = false
  @State var overrides = [String: Profile]()
  @State var excluded = Set<String>()
  @State var directory: Data?
  var body: some View {
    let lines = LinkInput.urls(input).map(\.absoluteString)
    let jobs = lines.compactMap { line -> Job? in
      guard let u = webURL(line), supported(u), !excluded.contains(line) else { return nil }
      if siteDefaults {
        var job = store.library.link(u, approved: approved)
        job.profile = overrides[line] ?? job.profile
        return job
      }
      var job = Job.link(
        u, profile: overrides[line] ?? profile, directory: directory, approved: approved)
      if u.requiresExtractor {
        job.rateLimit = rate
        job.subtitleLanguage = language
      }
      return job
    }
    NavigationStack {
      Form {
        Section("每行一个获准下载的链接") { TextEditor(text: $input).frame(minHeight: 92) }
        if jobs.contains(where: { youtube($0.source) }) {
          Toggle("已获准保存所选视频", isOn: $approved)
        }
        if !input.isEmpty && lines.isEmpty { Text("没有识别到链接").foregroundStyle(.secondary) }
        if store.library.siteRules?.isEmpty == false { Toggle("按各平台配置下载", isOn: $siteDefaults) }
        if !siteDefaults {
          PresetMenu(profile: $profile, directory: $directory, rate: $rate, language: $language)
          #if os(macOS)
            if jobs.contains(where: { $0.webpage == true }) {
              WebsiteOptions(language: $language, rate: $rate)
            }
          #endif
          Picker("批量格式", selection: $profile) {
            ForEach(Profile.allCases) { Text($0.label).tag($0) }
          }
          FolderPicker(directory: $directory)
        }
        ForEach(lines, id: \.self) { line in
          if let url = webURL(line), supported(url) {
            Toggle(
              (url.platform?.name ?? url.host ?? "") + " · " + url.displayTitle,
              isOn: Binding(
                get: { !excluded.contains(line) },
                set: { if $0 { excluded.remove(line) } else { excluded.insert(line) } }))
            Picker(
              "单项格式", selection: Binding(get: { overrides[line] }, set: { overrides[line] = $0 })
            ) {
              Text("继承").tag(nil as Profile?)
              ForEach(Profile.allCases) { Text($0.label).tag(Optional($0)) }
            }
          } else {
            Text("跳过无效或受限来源").foregroundStyle(.orange)
          }
        }
      }.formStyle(.grouped).navigationTitle("批量添加")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("添加 \(jobs.count) 项") {
              submit(jobs)
              dismiss()
            }.disabled(jobs.isEmpty || (!approved && jobs.contains(where: { youtube($0.source) })))
          }
        }
    }.onAppear { directory = store.library.directory }
      #if os(macOS)
        .frame(minWidth: 580, minHeight: 520)
      #endif
  }
}
private struct FeedScheduleEditor: View {
  @Binding var policy: FeedSchedule
  var body: some View {
    Section {
      Stepper(
        policy.dailyLimit == 0 ? "每日不限" : "每天最多 \(policy.dailyLimit) 条",
        value: $policy.dailyLimit, in: 0...250)
      Toggle("设置静默时段", isOn: $policy.quiet)
      if policy.quiet {
        Picker("开始", selection: $policy.startHour) { hours }
        Picker("结束", selection: $policy.endHour) { hours }
        if policy.startHour == policy.endHour {
          Text("请选择不同的开始和结束时间").foregroundStyle(.orange)
        }
      }
    } header: {
      Text("自动下载安排")
    } footer: {
      Text("按设备当地时间计算。静默期间不通知，超出上限或处于静默期的新视频会延后加入队列。已开始的任务不受影响。")
    }
  }
  private var hours: some View {
    ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
  }
}
struct FeedForm: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  var existing: Feed?
  @State var address = ""
  @State var feed = Feed(url: URL.documentsDirectory, title: "")
  @State private var policy = FeedSchedule()
  @State var preview: [Entry]?
  @State var error = ""
  @State var busy = false
  var source: URL? { channelAddress(address) }
  var isChannel: Bool {
    guard let source else { return false }
    return youtube(source) || source.isCollection || existing?.collection == true
  }
  func inherit() {
    guard existing == nil else { return }
    let rule = source.map { store.library.rule(for: $0) } ?? SiteRule()
    feed.directory = rule.directory ?? store.library.directory
    feed.profile = rule.profile ?? store.library.defaultProfile
    feed.rateLimit = rule.rate
    feed.subtitleLanguage = rule.language
  }
  func decision(for e: Entry, rules: FeedRules) -> String {
    if let reason = rules.rejection(e) { return "跳过 · " + reason }
    if existing == nil && !feed.history || feed.seen.contains(e.id) { return "已在列表" }
    return feed.automatic
      && (isChannel
        ? feed.approved == true && e.link != nil : e.enclosure != nil)
      ? "自动下载" : "提醒"
  }
  var body: some View {
    NavigationStack {
      Form {
        Section("来源") {
          TextField("频道、播放列表或 RSS 地址", text: $address).disabled(existing != nil)
            .accessibilityIdentifier("feedURL").autocorrectionDisabled()
            #if os(iOS)
              .textInputAutocapitalization(.never).keyboardType(.URL)
            #endif
          TextField("订阅名称", text: $feed.title)
          if isChannel {
            #if os(macOS)
              Toggle(
                "已获准保存此来源的视频",
                isOn: Binding(
                  get: { feed.approved == true },
                  set: {
                    feed.approved = $0
                    if !$0 { feed.automatic = false }
                  }))
              Toggle("自动下载匹配的新视频", isOn: $feed.automatic).disabled(feed.approved != true)
            #else
              Text("iPhone 显示频道更新并打开原站。")
            #endif
          } else {
            Toggle("自动下载获授权的媒体附件", isOn: $feed.automatic)
          }
          if existing == nil { Toggle("包含当前列表的历史条目", isOn: $feed.history) }
        }
        Section {
          TextField("标题包含", text: $feed.filter, prompt: Text("例如 Official"))
            .accessibilityIdentifier("includeKeywords")
          TextField("排除关键词", text: $feed.exclude, prompt: Text("例如 花絮/VLOG"))
            .accessibilityIdentifier("excludeKeywords")
          Stepper("最短 \(feed.minimum) 分钟", value: $feed.minimum, in: 0...600)
        } header: {
          Text("筛选")
        } footer: {
          VStack(alignment: .leading, spacing: 4) {
            Text("用 /、逗号或顿号分隔多个词，忽略大小写。包含词匹配任一即可，排除词优先。")
            if existing != nil {
              Text("保存后立即筛选列表。已有任务和文件不受影响。")
            }
          }
        }
        Section("检查与保存") {
          Picker("检查间隔", selection: $feed.interval) {
            ForEach([15, 30, 60, 180, 720, 1440], id: \.self) { Text("\($0) 分钟").tag($0) }
          }
          if !isChannel || feed.approved == true {
            Toggle("仅非计费网络下载", isOn: $feed.wifi)
            PresetMenu(
              profile: $feed.profile, directory: $feed.directory, rate: $feed.rateLimit,
              language: $feed.subtitleLanguage)
            Picker("输出", selection: $feed.profile) {
              ForEach(Profile.allCases) { Text($0.label).tag($0) }
            }
            FolderPicker(directory: $feed.directory)
            #if os(macOS)
              if isChannel {
                WebsiteOptions(language: $feed.subtitleLanguage, rate: $feed.rateLimit)
              }
            #endif
          }
        }
        if feed.automatic { FeedScheduleEditor(policy: $policy) }
        Button("预演规则") {
          Task {
            busy = true
            defer { busy = false }
            do {
              guard let source else { throw URLError(.badURL) }
              let resolved = try await resolveFeed(source)
              var rule = feed
              rule.url = resolved.0
              rule.collection = isChannel && !youtube(source)
              let results = try await rule.items()
              guard self.source == source else { return }
              preview = results
              if feed.title.isEmpty, let name = resolved.1 { feed.title = name }
              error = ""
            } catch { self.error = error.localizedDescription }
          }
        }.disabled(busy || source == nil)
        if busy { ProgressView().controlSize(.small) }
        if let preview {
          if existing == nil && !feed.history {
            Text("从下一次更新开始。当前条目不下载、不提醒。").foregroundStyle(.secondary)
          }
          let rules = feed.rules
          let items = store.library.timedEntries(preview)
          Text("符合筛选条件 \(items.filter(rules.matches).count) / \(items.count)")
          ForEach(items.prefix(20)) { e in
            Text(e.title + " · " + decision(for: e, rules: rules))
          }
        }
        if !error.isEmpty { Text(error).foregroundStyle(.orange) }
      }.formStyle(.grouped).navigationTitle("订阅规则")
        .onAppear {
          if let existing {
            feed = existing
            policy = existing.schedule ?? FeedSchedule()
            address = existing.url.absoluteString
          } else {
            inherit()
          }
        }
        .onChange(of: address) { preview = nil }
        .onChange(of: source?.platform?.id) {
          guard existing == nil else { return }
          feed.automatic = false
          feed.approved = false
          inherit()
        }
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("保存") {
              guard let source else { return }
              busy = true
              Task {
                defer { busy = false }
                do {
                  let resolved = try await resolveFeed(source)
                  guard self.source == source else { return }
                  feed.url = resolved.0
                  feed.collection = isChannel && !youtube(source)
                  if isChannel && feed.approved != true { feed.automatic = false }
                  if feed.title.isEmpty { feed.title = resolved.1 ?? source.host ?? "频道" }
                  feed.schedule = feed.automatic ? policy : nil
                  store.saveFeed(feed)
                  dismiss()
                } catch { self.error = error.localizedDescription }
              }
            }.disabled(
              source == nil || busy
                || (feed.automatic && policy.quiet && policy.startHour == policy.endHour))
          }
        }
    }
    #if os(macOS)
      .frame(minWidth: 560, minHeight: 580)
    #endif
  }
}
struct Browser: View {
  let download: (URL) -> Void
  var initial: URL?
  @State var address = ""
  @State private var page: WebPage = {
    var config = WebPage.Configuration()
    config.websiteDataStore = .nonPersistent()
    return WebPage(configuration: config)
  }()
  @State private var media = [URL]()
  @State private var picking = false
  @State private var notice = ""
  private func inspect() {
    guard let source = page.url, webURL(source.absoluteString) != nil else { return }
    if youtube(source)
      || ["mp4", "m4a", "mov", "mp3", "wav", "m4v"].contains(source.pathExtension.lowercased())
    {
      download(source)
      return
    }
    Task {
      do {
        let items =
          try await page.callJavaScript(
            """
            const media = Array.from(document.querySelectorAll('video,audio,video source,audio source'))
              .map(node => node.currentSrc || node.src);
            const meta = Array.from(document.querySelectorAll('meta[property="og:video:url"],meta[property="og:video:secure_url"],meta[property="og:audio"]'))
              .map(node => node.content).filter(url => /[.](mp4|mov|m4a|mp3|m4v)([?#]|$)/i.test(url));
            return [...new Set([...media, ...meta].filter(src => /^https?:/.test(src)))].slice(0,50);
            """, contentWorld: .defaultClient) as? [String] ?? []
        guard page.url == source else { return }
        media = items.compactMap(webURL).filter {
          !youtube($0) && !["m3u8", "mpd"].contains($0.pathExtension.lowercased())
        }
        if media.isEmpty {
          #if os(macOS)
            download(source)
          #else
            notice = "未找到可直接保存的视频或音频。请打开含媒体直链的页面。"
          #endif
        } else {
          picking = true
        }
      } catch { notice = error.localizedDescription }
    }
  }
  private func load() {
    let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, let url = webURL(text.contains("://") ? text : "https://" + text) else {
      notice = "网址无效，请输入站点域名或完整网址。"
      return
    }
    page.load(URLRequest(url: url))
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Button("后退", systemImage: "chevron.left") {
          if let last = page.backForwardList.backList.last { page.load(last) }
        }.disabled(page.backForwardList.backList.isEmpty)
        Button("前进", systemImage: "chevron.right") {
          if let next = page.backForwardList.forwardList.first { page.load(next) }
        }.disabled(page.backForwardList.forwardList.isEmpty)
        HStack {
          TextField("输入网址", text: $address).textFieldStyle(.plain).onSubmit(load)
            .autocorrectionDisabled()
            #if os(iOS)
              .textInputAutocapitalization(.never).keyboardType(.URL).submitLabel(.go)
            #endif
          Button(
            page.isLoading ? "停止" : "打开",
            systemImage: page.isLoading
              ? "xmark" : page.url?.absoluteString == address ? "arrow.clockwise" : "arrow.right"
          ) {
            if page.isLoading {
              page.stopLoading()
            } else if page.url?.absoluteString == address {
              page.reload()
            } else {
              load()
            }
          }.buttonStyle(.plain)
        }.padding(.horizontal, 14).padding(.vertical, 9).glassEffect(.regular, in: .capsule)
        Button("下载当前页…", systemImage: "arrow.down.to.line", action: inspect).buttonStyle(
          .glassProminent
        ).disabled(page.url == nil || page.isLoading).help("选择页面中的视频").accessibilityIdentifier(
          "inspectWeb"
        )
        .confirmationDialog("选择媒体", isPresented: $picking, titleVisibility: .visible) {
          ForEach(media, id: \.self) { url in
            Button((url.host ?? "") + " · " + url.lastPathComponent) { download(url) }
          }
          #if os(macOS)
            Button("解析整个页面…") { if let url = page.url { download(url) } }
          #endif
        }
        .alert(
          "网页媒体", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })
        ) {
          Button("好") { notice = "" }
        } message: {
          Text(notice)
        }
      }.labelStyle(.iconOnly).buttonStyle(.borderless).padding()
      if page.isLoading { ProgressView(value: page.estimatedProgress).progressViewStyle(.linear) }
      WebView(page).overlay {
        if page.url == nil && !page.isLoading {
          ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 90, maximum: 136))], spacing: 25) {
              ForEach(Platform.catalog) { site in
                Button {
                  address = site.home.absoluteString
                  load()
                } label: {
                  VStack(spacing: 8) {
                    SiteIcon(site: site, size: 50)
                    Text(site.name).lineLimit(1).font(.callout)
                  }.frame(maxWidth: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain)
              }
            }.frame(maxWidth: 695).padding(24).frame(maxWidth: .infinity)
          }.background(.background)
        }
      }.onAppear {
        if page.url == nil, let initial { page.load(URLRequest(url: initial)) }
      }.onChange(of: page.url) { address = page.url?.absoluteString ?? "" }
    }
  }
}
