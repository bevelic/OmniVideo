import SwiftUI
import WebKit

@MainActor final class WebPolicy: WebPage.NavigationDeciding {
  let login: Bool
  weak var page: WebPage?
  var newWindow: ((URL) -> Void)?
  init(login: Bool = false) { self.login = login }
  func decidePolicy(
    for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences
  ) async -> WKNavigationActionPolicy {
    guard let url = action.request.url else { return .cancel }
    if url.absoluteString == "about:blank" { return .allow }
    guard webURL(url.absoluteString) != nil, !login || url.scheme == "https" else { return .cancel }
    if action.target == nil {
      if let newWindow { newWindow(url) } else { page?.load(action.request) }
      return .cancel
    }
    if login && action.target?.isMainFrame == true && action.navigationType == .linkActivated {
      page?.load(action.request)
      return .cancel
    }
    if !login && action.target?.isMainFrame == true { await LoginSession.restoreIfNeeded(url) }
    return .allow
  }
}

@MainActor @Observable final class BrowserTab: Identifiable {
  let id = UUID()
  var address = ""
  let page: WebPage
  let policy: WebPolicy
  init(store: WKWebsiteDataStore, login: Bool = false, newWindow: ((URL) -> Void)? = nil) {
    var config = WebPage.Configuration()
    config.websiteDataStore = store
    policy = WebPolicy(login: login)
    policy.newWindow = newWindow
    page = WebPage(configuration: config, navigationDecider: policy)
    policy.page = page
  }
}

@MainActor @Observable final class BrowserTabs {
  private(set) var items: [BrowserTab] = []
  private(set) var active: BrowserTab
  private let store: WKWebsiteDataStore
  init() {
    store = LoginSession.browser
    active = BrowserTab(store: store)
    items = [active]
    active.policy.newWindow = { [weak self] url in self?.open(url) }
  }
  func select(_ tab: BrowserTab) {
    guard tab !== active, items.contains(where: { $0 === tab }) else { return }
    Task { [page = active.page] in await page.pauseAllMediaPlayback() }
    active = tab
  }
  func open(_ url: URL? = nil) {
    if url == nil || active.page.url != nil || !active.address.isEmpty {
      let tab = BrowserTab(store: store, newWindow: { [weak self] url in self?.open(url) })
      items.append(tab)
      select(tab)
    }
    if let url {
      active.address = url.absoluteString
      active.page.load(URLRequest(url: url))
    }
  }
  func close(_ tab: BrowserTab) {
    guard let i = items.firstIndex(where: { $0 === tab }) else { return }
    tab.page.stopLoading()
    items.remove(at: i)
    if items.isEmpty { open() } else if active === tab { select(items[min(i, items.count - 1)]) }
  }
}

struct Browser: View {
  let tabs: BrowserTabs
  let download: (URL, URL, String?) -> Void
  var body: some View {
    TabContent(tab: tabs.active, tabs: tabs, download: download).id(tabs.active.id)
  }
}

private struct TabContent: View {
  @Bindable var tab: BrowserTab
  let tabs: BrowserTabs
  let download: (URL, URL, String?) -> Void
  private var page: WebPage { tab.page }
  private var address: String {
    get { tab.address }
    nonmutating set { tab.address = newValue }
  }
  @State private var media = [URL]()
  @State private var source: URL?
  @State private var title: String?
  @State private var titlesByURL = [URL: String]()
  @State private var picking = false
  @State private var inspecting = false
  @State private var inspection: Task<Void, Never>?
  @State private var listing = false
  @State private var notice = ""

  private var tabList: some View {
    NavigationStack {
      List {
        ForEach(tabs.items) { item in
          HStack {
            Button {
              listing = false
              tabs.select(item)
            } label: {
              HStack {
                if let site = item.page.url?.platform {
                  SiteIcon(site: site, size: 32)
                } else {
                  Image(systemName: "globe").frame(width: 32)
                }
                VStack(alignment: .leading) {
                  Text(item.page.title.isEmpty ? item.page.url?.host ?? "新标签页" : item.page.title)
                    .lineLimit(1)
                  if let host = item.page.url?.host {
                    Text(host).font(.caption).foregroundStyle(.secondary)
                  }
                }
                Spacer()
                if item === tabs.active { Image(systemName: "checkmark").foregroundStyle(.tint) }
              }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button("关闭标签页", systemImage: "xmark.circle.fill") { tabs.close(item) }
              .buttonStyle(.borderless).labelStyle(.iconOnly).accessibilityIdentifier("closeWebTab")
          }
        }
      }.navigationTitle("标签页")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("完成") { listing = false } }
          ToolbarItem(placement: .primaryAction) {
            Button("新标签页", systemImage: "plus") {
              listing = false
              tabs.open()
            }.accessibilityIdentifier("newWebTab")
          }
          #if os(iOS)
            ToolbarItem(placement: .bottomBar) {
              Button("前进", systemImage: "chevron.right") {
                if let next = page.backForwardList.forwardList.first { page.load(next) }
                listing = false
              }.disabled(page.backForwardList.forwardList.isEmpty)
            }
          #endif
        }
    }
    #if os(macOS)
      .frame(width: 450, height: 390)
    #else
      .presentationDetents([.medium, .large])
    #endif
  }

  private func mediaLabel(_ url: URL) -> String {
    if source?.platform?.id == "x.com",
      let size = url.pathComponents.first(where: { $0.wholeMatch(of: /\d+x\d+/) != nil })
    {
      return "X · \(size) · MP4"
    }
    if media.count > 1, let label = titlesByURL[url] {
      return String(label.prefix(60)) + " · " + url.pathExtension.uppercased()
    }
    return (url.host ?? "") + " · " + String(url.lastPathComponent.prefix(64))
  }
  private func choose(_ url: URL) {
    guard let source, source == page.url, tab === tabs.active else { return }
    let selected = media.count > 1 ? titlesByURL[url] ?? title : title ?? titlesByURL[url]
    download(url, source, selected)
  }
  private func inspect() {
    guard let url = page.url, webURL(url.absoluteString) != nil else { return }
    if url.directMedia {
      download(url, url, nil)
      return
    }
    inspecting = true
    inspection = Task {
      defer { inspecting = false }
      do {
        var result = try await BrowserMedia.inspect(page, source: url)
        if url.platform?.id == "x.com" && url.path.contains("/status/") {
          for _ in 0..<14 where result.urls.isEmpty {
            try await Task.sleep(for: .seconds(1))
            guard page.url == url, tab === tabs.active else { return }
            result = try await BrowserMedia.inspect(page, source: url)
          }
        }
        try Task.checkCancellation()
        guard page.url == url, tab === tabs.active else { return }
        source = url
        title = result.title
        titlesByURL = result.titlesByURL
        media = result.urls
        if youtube(url) {
          choose(url)
        } else if media.isEmpty {
          #if os(macOS)
            choose(url)
          #else
            notice =
              url.platform?.id == "x.com"
              ? "未找到当前帖子的 MP4。请打开单条帖子，播放视频后重试。" : "未找到可保存的媒体直链。请先播放视频，再重试。"
          #endif
        } else {
          picking = true
        }
      } catch is CancellationError { return } catch { notice = error.localizedDescription }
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
        Button(
          "标签页",
          systemImage: tabs.items.count > 50 ? "square.on.square" : "\(tabs.items.count).square"
        ) { listing = true }
        .accessibilityIdentifier("webTabs")
        Button("后退", systemImage: "chevron.left") {
          if let last = page.backForwardList.backList.last { page.load(last) }
        }.disabled(page.backForwardList.backList.isEmpty)
        #if os(macOS)
          Button("前进", systemImage: "chevron.right") {
            if let next = page.backForwardList.forwardList.first { page.load(next) }
          }.disabled(page.backForwardList.forwardList.isEmpty)
        #endif
        HStack {
          TextField("输入网址", text: $tab.address).textFieldStyle(.plain).onSubmit(load)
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
        ).disabled(page.url == nil || page.isLoading || inspecting).help("选择页面中的视频")
          .accessibilityIdentifier(
            "inspectWeb"
          )
          .confirmationDialog("选择媒体", isPresented: $picking, titleVisibility: .visible) {
            ForEach(media, id: \.self) { url in
              Button(mediaLabel(url)) { choose(url) }
            }
            #if os(macOS)
              Button("解析整个页面…") { if let source { choose(source) } }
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
      if inspecting { ProgressView("正在识别当前视频").controlSize(.small) }
      if page.isLoading { ProgressView(value: page.estimatedProgress).progressViewStyle(.linear) }
      WebView(page).id(tab.id).overlay {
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
      }.onChange(of: page.url) { address = page.url?.absoluteString ?? "" }
    }
    .sheet(isPresented: $listing) { tabList }
    .onDisappear {
      inspection?.cancel()
      Task { [page] in await page.pauseAllMediaPlayback() }
    }
  }
}
