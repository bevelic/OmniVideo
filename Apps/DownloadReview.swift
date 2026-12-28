import SwiftUI

struct ReviewRequest: Identifiable {
  let id = UUID()
  let url: URL
  let profile: Profile
  var directory: Data?
  var title: String?
  var folder = ""
  var origin: String?
  var approval = false
  var rate: Int?
  var language: String?
  var wifi = false
  var site: Platform?
}

struct WebsiteOptions: View {
  @Binding var language: String?
  @Binding var rate: Int?
  var body: some View {
    Picker("随片字幕", selection: $language) {
      Text("不下载").tag(nil as String?)
      Text("中文").tag(Optional("zh.*"))
      Text("英文").tag(Optional("en.*"))
      Text("中文和英文").tag(Optional("zh.*,en.*"))
    }
    Picker("限速", selection: $rate) {
      Text("不限").tag(nil as Int?)
      ForEach([1, 2, 5, 10, 20, 50], id: \.self) { Text("\($0) MB/s").tag(Optional($0)) }
    }
  }
}

struct DownloadReview: View {
  @Environment(\.dismiss) var dismiss
  let request: ReviewRequest
  let submit: (Job) -> Void
  @State private var profile = Profile.original
  @State private var directory: Data?
  @State private var title = ""
  @State private var approval = false
  @State private var format: String?
  @State private var rate: Int?
  @State private var language: String?
  @State private var error = ""
  @State private var busy = false
  @State private var direct = false
  @State private var saveCover = false
  @State private var markSponsors = false
  @State private var automaticSubtitles = false
  @State private var audioType = "m4a"
  @State private var rename = ""
  @State private var network = false
  @State private var attempt = 0
  #if os(macOS)
    @State private var info: MediaInfo?
  #endif
  var body: some View {
    NavigationStack {
      Form {
        Section {
          HStack(spacing: 14) {
            #if os(macOS)
              if let thumbnail = info?.thumbnail, let url = webURL(thumbnail), url.scheme == "https"
              {
                AsyncImage(url: url) { image in
                  image.resizable().scaledToFill()
                } placeholder: {
                  Color.secondary.opacity(0.08)
                }
                .frame(width: 126, height: 72).clipShape(RoundedRectangle(cornerRadius: 10))
              }
            #endif
            VStack(alignment: .leading, spacing: 5) {
              Text(title).font(.headline).lineLimit(3)
              Text(request.site?.name ?? request.url.platform?.name ?? request.url.host ?? "")
                .foregroundStyle(.secondary)
              #if os(macOS)
                if let info {
                  Text(
                    [
                      info.channel,
                      info.duration.map {
                        Duration.seconds($0).formatted(.time(pattern: .minuteSecond))
                      },
                    ].compactMap { $0 }.joined(separator: " · ")
                  ).font(.caption)
                }
              #endif
            }
            if busy { ProgressView().controlSize(.small) }
          }
          if !error.isEmpty {
            if needsAuthentication(error) {
              AuthenticationAction(source: request.url) { network = true }
            } else {
              Text(error).foregroundStyle(.orange).textSelection(.enabled)
              Button("检查网络") { network = true }.buttonStyle(.borderless)
            }
            Button("重新解析") { attempt += 1 }.buttonStyle(.glass)
          }
        }
        #if os(iOS)
          if youtube(request.url) {
            Text("此链接是视频网页。iPhone 本机支持直链下载。")
            Link("打开原站", destination: request.url)
          } else {
            formatSection
          }
        #else
          if request.url.requiresExtractor && !youtube(request.url) {
            Toggle("作为媒体直链下载", isOn: $direct)
          }
          if youtube(request.url) && request.url.videoID == nil {
            Text("请粘贴单个视频地址。频道和播放列表可在订阅页添加。")
          } else {
            formatSection
            if youtube(request.url) { Toggle("已获准保存此视频", isOn: $approval) }
          }
        #endif
      }.formStyle(.grouped).navigationTitle("下载选项")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("开始下载") { enqueue() }.disabled(blocked)
          }
        }
    }
    .sheet(isPresented: $network, onDismiss: { attempt += 1 }) {
      NetworkSettings(siteName: request.url.authHost)
    }
    .onAppear {
      profile = request.profile
      saveCover = youtube(request.url)
      directory = request.directory
      title =
        MediaName.clean(request.title, site: request.site ?? request.url.platform)
        ?? request.url.displayTitle
      approval = request.approval
      rate = request.rate
      language = request.language
    }
    .task(id: attempt) {
      error = ""
      #if os(macOS)
        if request.url.requiresExtractor && (!youtube(request.url) || request.url.videoID != nil) {
          busy = true
          defer { busy = false }
          do {
            let response = try await WebMedia.metadata(request.url)
            try Task.checkCancellation()
            info = response
            title = MediaName.clean(response.title, site: request.url.platform) ?? title
          } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
      #endif
    }
    #if os(macOS)
      .frame(width: 590, height: 610)
    #endif
  }
  var blocked: Bool {
    #if os(macOS)
      youtube(request.url) && (!approval || request.url.videoID == nil)
    #else
      youtube(request.url)
    #endif
  }
  var formatSection: some View {
    Section {
      PresetMenu(profile: $profile, directory: $directory, rate: $rate, language: $language)
      Picker("输出", selection: $profile) { ForEach(Profile.allCases) { Text($0.label).tag($0) } }
        .onChange(of: profile) { format = nil }
      #if os(macOS)
        if profile == .audio {
          Picker("音频格式", selection: $audioType) {
            ForEach(["m4a", "mp3", "flac", "wav"], id: \.self) { Text($0.uppercased()).tag($0) }
          }
        }
        if request.url.requiresExtractor && !direct {
          if let info, !info.choices.isEmpty, profile == .original {
            Picker("画质", selection: $format) {
              Text("自动 · 最佳视频和音频").tag(nil as String?)
              ForEach(info.choices, id: \.formatId) { choice in
                Text(label(choice)).tag(choice.formatId)
              }
            }
          }
          if profile == .original && format == nil {
            Text("优先下载最高分辨率的视频和最佳音轨，保留原始编码。文件格式取决于来源。")
              .foregroundStyle(.secondary).font(.caption)
          }
          WebsiteOptions(language: $language, rate: $rate)
          if language != nil { Toggle("包含自动生成的字幕", isOn: $automaticSubtitles) }
          Toggle("保存封面", isOn: $saveCover)
          if youtube(request.url) && profile != .audio {
            Toggle("用 SponsorBlock 标记赞助章节", isOn: $markSponsors)
          }
        }
      #endif
      TextField(
        "文件名", text: $rename,
        prompt: Text(
          MediaName.stem(
            title: title, source: request.url, site: request.site ?? request.url.platform,
            custom: false)))
      FolderPicker(directory: $directory)
      if !request.folder.isEmpty {
        Text("子目录 · " + core(0, request.folder)).foregroundStyle(.secondary)
      }
    }
  }
  #if os(macOS)
    func label(_ f: MediaInfo.Stream) -> String {
      let height = Int(f.height ?? 0)
      let rate = f.fps.map { String(format: "%.0f fps", $0) }
      let size = (f.filesize ?? f.filesizeApprox).map { String(format: "约 %.1f MB", $0 / 1e6) }
      return ["\(height)p", rate, f.vcodec?.components(separatedBy: ".").first, size].compactMap {
        $0
      }.joined(separator: " · ")
    }
  #endif
  func enqueue() {
    var job = Job.link(
      request.url, profile: profile, directory: directory, title: title, approved: approval)
    job.sourceSite = request.site?.id
    let name = rename.trimmingCharacters(in: .whitespacesAndNewlines)
    if !name.isEmpty {
      job.title = name
      job.customTitle = true
    }
    if profile == .audio && audioType != "m4a" { job.audioType = audioType }
    job.folder = request.folder
    job.wifi = request.wifi
    job.origin = request.origin
    if direct { job.webpage = false }
    if job.webpage == true {
      job.saveCover = saveCover
      job.markSponsors = markSponsors && profile != .audio
      job.automaticSubtitles = automaticSubtitles && language != nil
      job.rateLimit = rate
      job.subtitleLanguage = language
      job.formatID = profile == .original ? format : nil
    }
    submit(job)
    dismiss()
  }
}
