#if os(macOS)
  import SwiftUI

  enum ChannelList {
    static func entries(_ info: MediaInfo, source: URL) throws -> [Entry] {
      var known = Set<String>()
      let rows = (info.entries ?? []).compactMap { item -> Entry? in
        let url: URL?
        if youtube(source), let id = item.id, WebMedia.validID(id) {
          url = URL(string: "https://www.youtube.com/watch?v=" + id)
        } else {
          url = item.webpageUrl.flatMap(webURL) ?? item.url.flatMap(webURL)
        }
        guard let url, let platform = source.platform, url.platform == platform, !url.isCollection,
          !youtube(source) || url.videoID != nil
        else { return nil }
        let id =
          youtube(source) ? "yt:video:" + (url.videoID ?? "") : (item.id ?? url.absoluteString)
        guard !id.isEmpty, known.insert(id).inserted else { return nil }
        return Entry(
          id: id, title: item.title ?? url.displayTitle, link: url,
          seconds: item.duration.flatMap { $0 > 0 && $0 < 1e8 ? Int($0) : nil })
      }
      guard !rows.isEmpty else { throw Problem("未读取到同站点的视频列表，请检查链接和站点登录状态。") }
      return rows
    }
    static func load(_ url: URL, count: Int) async throws -> [Entry] {
      var page = url
      if youtube(url), url.pathComponents.dropFirst().first?.hasPrefix("@") == true,
        url.pathComponents.count == 2
      {
        page = url.appendingPathComponent("videos")
      }
      return try entries(try await WebMedia.metadata(page, count: count), source: url)
    }
  }

  struct PlaylistView: View {
    @Environment(Store.self) var store
    @Environment(\.dismiss) var dismiss
    let url: URL
    let submit: ([Job]) -> Void
    @State private var entries = [Entry]()
    @State private var picked = Set<String>()
    @State private var overrides = [String: Profile]()
    @State private var query = ""
    @State private var approval = false
    @State private var busy = true
    @State private var error = ""
    @State private var directory: Data?
    @State private var profile = Profile.original
    @State private var rate: Int?
    @State private var language: String?
    @State private var attempt = 0
    @State private var network = false
    private var visible: [Entry] {
      entries.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
      NavigationStack {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            TextField("筛选视频", text: $query).textFieldStyle(.roundedBorder)
            Button("全选") { picked.formUnion(visible.map(\.id)) }
            Button("取消选择") { picked.subtract(visible.map(\.id)) }
          }
          if busy {
            ProgressView("正在读取列表…").frame(maxWidth: .infinity, maxHeight: .infinity)
          } else if !error.isEmpty {
            ContentUnavailableView {
              Label("无法读取列表", systemImage: "exclamationmark.triangle")
            } description: {
              if !needsAuthentication(error) { Text(error) }
            } actions: {
              if needsAuthentication(error) {
                AuthenticationAction(source: url) { network = true }
              } else {
                Button("检查网络") { network = true }
              }
              Button("重试") { attempt += 1 }
            }
          } else {
            List(visible) { entry in
              HStack {
                Toggle(
                  entry.title,
                  isOn: Binding(
                    get: { picked.contains(entry.id) },
                    set: { if $0 { picked.insert(entry.id) } else { picked.remove(entry.id) } })
                ).toggleStyle(.checkbox)
                Spacer()
                if let seconds = entry.seconds {
                  Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
                    .monospacedDigit().foregroundStyle(.secondary)
                }
                Picker(
                  "单项格式",
                  selection: Binding(
                    get: { overrides[entry.id] }, set: { overrides[entry.id] = $0 })
                ) {
                  Text("跟随批量").tag(nil as Profile?)
                  ForEach(Profile.allCases) { p in Text(p.label).tag(Optional(p)) }
                }.labelsHidden().frame(width: 132)
              }.padding(.vertical, 5)
            }.listStyle(.inset)
          }
          if !entries.isEmpty {
            HStack {
              Picker("输出", selection: $profile) {
                ForEach(Profile.allCases) { Text($0.label).tag($0) }
              }.fixedSize()
              Spacer()
              FolderPicker(directory: $directory)
            }
            HStack { WebsiteOptions(language: $language, rate: $rate) }
            Toggle("已获准保存所选视频", isOn: $approval)
          }
        }.padding().navigationTitle("选择视频 · \(entries.count)")
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
              Button("下载 \(picked.count) 项") { enqueue() }.disabled(
                !approval || picked.isEmpty || busy)
            }
          }
      }.frame(width: 690, height: 564)
        .sheet(isPresented: $network, onDismiss: { attempt += 1 }) {
          NetworkSettings(siteName: url.authHost)
        }
        .task(id: attempt) {
          busy = true
          defer { busy = false }
          let rule = store.library.review(url)
          directory = rule.directory
          profile = rule.profile
          rate = rule.rate
          language = rule.language
          do {
            entries = try await ChannelList.load(url, count: 250)
            error = ""
          } catch { self.error = error.localizedDescription }
        }
    }
    private func enqueue() {
      let jobs = entries.compactMap { entry -> Job? in
        guard picked.contains(entry.id), let source = entry.link else { return nil }
        var job = Job.link(
          source, profile: overrides[entry.id] ?? profile, directory: directory, title: entry.title,
          approved: true)
        job.rateLimit = rate
        job.subtitleLanguage = language
        return job
      }
      submit(jobs)
      dismiss()
    }
  }
#endif
