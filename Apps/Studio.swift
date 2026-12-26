import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct Studio: View {
  let job: Job
  @Environment(\.dismiss) var dismiss
  @State var player = AVPlayer()
  @State private var playback: URL?
  @State private var preparingPreview = false
  @State var speed = 1.0
  @State var start = 0.0
  @State var end = 0.0
  @State var format = Profile.hd
  @State var subtitles = ""
  @State var notes = ""
  @State private var highlights = [Intelligence.Highlight]()
  @State private var stale = false
  @State var timeline = [Cue]()
  @State var find = ""
  @State var sidecar: URL?
  @State var prompt = ""
  @State var notice = ""
  @State var importing = false
  @State var second = false
  @State var output: URL?
  @State var busy = false
  @State var speech = Dictation()
  @State var section = 0
  @State private var exportFormat = ExportFormat.m4a
  @State var work: Task<Void, Never>?
  var srt: URL { job.workspace.appendingPathComponent("字幕.srt") }
  var memo: URL { job.workspace.appendingPathComponent("笔记.md") }
  var body: some View {
    NavigationStack {
      VStack(spacing: 12) {
        VideoPlayer(player: player).aspectRatio(16 / 9, contentMode: .fit).frame(maxHeight: 320)
          .background(Color.black)
          .clipShape(RoundedRectangle(cornerRadius: 12))
          .overlay {
            if preparingPreview {
              ProgressView("正在生成兼容预览…").colorScheme(.dark)
            }
          }
        Picker("工具", selection: $section) {
          Text("剪辑").tag(0)
          Text("字幕").tag(1)
          Text("摘要与笔记").tag(2)
          Text("转换").tag(3)
        }.pickerStyle(.segmented).labelsHidden().controlGlass()
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            if section == 0 { clip }
            if section == 3 { conversion }
            if section == 1 { captions }
            if section == 2 {
              HStack {
                Button("提取章节原句") { summarize(model: false) }
                if Intelligence.available { Button("用本机模型摘要") { summarize(model: true) } }
              }
              if stale { Text("字幕已更改，请重新生成摘要。").foregroundStyle(.secondary) }
              ForEach(highlights) { item in
                Button {
                  seek(item.start)
                  player.play()
                } label: {
                  Text(stamp(item.start) + "  " + item.text).multilineTextAlignment(.leading)
                }
              }
              TextEditor(text: $notes).frame(minHeight: 165)
              Button("保存笔记") { save(notes, to: memo) }
              if !timeline.isEmpty && highlights.isEmpty {
                Text("章节原句").font(.headline)
                ForEach(Cue.chapters(timeline)) { cue in
                  Button {
                    seek(cue.start)
                  } label: {
                    Text(stamp(cue.start) + "  " + cue.text).multilineTextAlignment(.leading)
                  }
                }
              }
            }
          }.frame(maxWidth: .infinity, alignment: .leading).disabled(busy || preparingPreview)
        }
        if busy {
          HStack {
            ProgressView()
            Button("取消处理") {
              work?.cancel()
              speech.task?.cancel()
              busy = false
            }
          }
        }
        if !notice.isEmpty { Text(notice).font(.callout).textSelection(.enabled) }
        if let sidecar {
          ShareLink(item: sidecar) { Label("片段字幕", systemImage: "captions.bubble") }
        }
        if let output {
          HStack {
            ShareLink(item: output) { Label("分享副本", systemImage: "square.and.arrow.up") }
            #if os(macOS)
              Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
            #endif
          }
        }
      }.padding().navigationTitle(job.title)
        #if os(iOS)
          .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar { Button("完成") { dismiss() } }
    }
    .task(id: job.file) {
      guard let original = job.file else { return }
      var url = original
      #if os(macOS)
        if job.trackSummary != nil {
          do {
            let preview = job.workspace.appendingPathComponent("preview.mp4")
            if FileManager.default.fileExists(atPath: preview.path) {
              url = preview
            } else if try await OriginalMedia.needsPreview(original) {
              preparingPreview = true
              defer { preparingPreview = false }
              url = try await ExportFormat.compatibleCopy(original, destination: preview)
            }
            if url != original { notice = "正在使用兼容预览，下载目录保留原始音视频。" }
          } catch {
            if !Task.isCancelled { notice = "原始文件已保存，无法准备预览。" + error.localizedDescription }
            return
          }
        }
      #endif
      guard !Task.isCancelled else { return }
      playback = url
      player = AVPlayer(url: url)
    }
    .onAppear {
      end = job.duration
      do {
        if FileManager.default.fileExists(atPath: srt.path) {
          subtitles = try String(contentsOf: srt, encoding: .utf8)
        }
        if FileManager.default.fileExists(atPath: memo.path) {
          notes = try String(contentsOf: memo, encoding: .utf8)
        }
      } catch { notice = error.localizedDescription }
    }.task(id: subtitles) {
      let raw = subtitles
      if !highlights.isEmpty {
        stale = true
        highlights = []
      }
      timeline = []
      guard !raw.isEmpty else { return }
      do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
      let cues = await Task.detached { Cue.parse(raw) }.value
      if !Task.isCancelled { timeline = cues }
    }.onDisappear {
      player.pause()
      speech.task?.cancel()
      work?.cancel()
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { r in
      do {
        let url = try r.get()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let raw = try String(contentsOf: url, encoding: .utf8)
        let parsed = core(1, raw)
        guard !parsed.isEmpty else { throw Problem("未识别到字幕时间码") }
        subtitles = second ? core(2, subtitles, parsed) : parsed
      } catch { notice = error.localizedDescription }
    }
    #if os(macOS)
      .frame(minWidth: 700, minHeight: 650)
    #endif
  }
  var conversion: some View {
    VStack(alignment: .leading, spacing: 16) {
      Picker("转换为", selection: $exportFormat) {
        ForEach(ExportFormat.allCases) { choice in Text(choice.rawValue.uppercased()).tag(choice) }
      }.pickerStyle(.menu)
      Button("转换并另存副本", systemImage: "arrow.triangle.2.circlepath") {
        run {
          let needsNative = exportFormat == .mp4 || exportFormat == .m4a
          guard let file = needsNative ? playback : job.file else { throw Problem("源文件不可用。") }
          let result = job.workspace.appendingPathComponent(
            "转换-" + UUID().uuidString + "." + exportFormat.rawValue)
          try await exportFormat.convert(file, to: result)
          output = result
          sidecar = nil
          notice = "已导出 " + exportFormat.rawValue.uppercased()
        }
      }.buttonStyle(.glassProminent)
    }.padding(.vertical)
  }
  var clip: some View {
    Group {
      HStack {
        TextField("如：截取前 30 秒", text: $prompt)
        Button("生成方案") {
          run {
            let cut = try await Intelligence.plan(prompt, duration: job.duration)
            start = cut.start
            end = cut.end
            format = cut.audio ? .audio : .hd
          }
        }.disabled(prompt.isEmpty)
      }
      HStack {
        Button("设为起点") {
          let t = player.currentTime().seconds
          if t.isFinite && t < end { start = max(0, t) }
        }
        Slider(value: $start, in: 0...max(0.001, end - 0.001))
        Text(stamp(start)).font(.caption.monospacedDigit())
      }
      HStack {
        Button("设为终点") {
          let t = player.currentTime().seconds
          if t.isFinite && t > start { end = min(job.duration, t) }
        }
        Slider(value: $end, in: min(start + 0.001, job.duration)...job.duration)
        Text(stamp(end)).font(.caption.monospacedDigit())
      }
      HStack {
        Text("起点（秒）")
        TextField("起点", value: $start, format: .number)
        Button("定位") { seek(start) }
      }
      HStack {
        Text("终点（秒）")
        TextField("终点", value: $end, format: .number)
        Button("定位") { seek(end) }
      }
      LabeledContent("导出速度") {
        Picker("导出速度", selection: $speed) {
          ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { value in
            Text(value.formatted() + "×").tag(value)
          }
        }
        .labelsHidden()
      }
      LabeledContent("输出") {
        Picker("输出", selection: $format) {
          ForEach([Profile.hd, .mobile, .audio]) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
      }
      Button("导出副本") {
        run {
          guard let file = playback, start >= 0, end <= job.duration, end > start else {
            throw Problem("请检查起止时间。")
          }
          let dest = job.workspace.appendingPathComponent(
            "剪辑-" + UUID().uuidString + (format == .audio ? ".m4a" : ".mp4"))
          try await render(file, to: dest, profile: format, range: start...end, speed: speed)
          let length = try await probe(dest)
          output = dest
          sidecar = nil
          let raw = subtitles
          let cues = await Task.detached { Cue.parse(raw) }.value
          let trimmed = Cue.trim(cues, from: start, to: end, speed: speed)
          if !trimmed.isEmpty {
            let track = dest.deletingPathExtension().appendingPathExtension("srt")
            try trimmed.write(to: track, atomically: true, encoding: .utf8)
            sidecar = track
          }
          notice = "已导出 " + stamp(length)
        }
      }.buttonStyle(.glassProminent)
    }.textFieldStyle(.roundedBorder)
  }
  var captions: some View {
    Group {
      HStack {
        Button("导入…") {
          second = false
          importing = true
        }
        Button("合并双语…") {
          second = true
          importing = true
        }.disabled(subtitles.isEmpty)
        Button("本机转写") {
          guard let file = playback else { return }
          busy = true
          speech.start(file) { result in
            Task { @MainActor in
              busy = false
              do { subtitles = try result.get() } catch { notice = error.localizedDescription }
            }
          }
        }
      }
      TextEditor(text: $subtitles).frame(minHeight: 115)
      HStack {
        Button("保存字幕") { save(subtitles, to: srt) }
        Button("更新索引") { refreshIndex() }
      }
      if !timeline.isEmpty {
        TextField("查找原句", text: $find).textFieldStyle(.roundedBorder)
        LazyVStack(alignment: .leading, spacing: 10) {
          ForEach(
            timeline.filter { find.isEmpty || $0.text.localizedCaseInsensitiveContains(find) }
          ) { cue in
            HStack {
              Button {
                seek(cue.start)
              } label: {
                Text(stamp(cue.start)).monospacedDigit().font(.caption)
              }
              Text(cue.text)
              Spacer()
              Button("选段", systemImage: "scissors") {
                start = cue.start
                end = min(cue.end, job.duration)
                section = 0
                seek(start)
              }.labelStyle(.iconOnly).disabled(cue.start >= job.duration)
            }
          }
        }
      }
    }
  }
  func summarize(model: Bool) {
    run {
      let raw = subtitles
      let cues = await Task.detached { Cue.parse(raw) }.value
      let items = try await Intelligence.highlights(cues, model: model)
      try Task.checkCancellation()
      guard raw == subtitles else { throw Problem("字幕已更新，请重试。") }
      stale = false
      highlights = items
      notes +=
        (notes.isEmpty ? "" : "\n\n") + (model ? "章节摘要" : "章节原句") + "\n"
        + items.map { stamp($0.start) + " " + $0.text }.joined(separator: "\n")
    }
  }
  func refreshIndex() {
    let raw = subtitles
    run {
      timeline = await Task.detached { Cue.parse(raw) }.value
      if timeline.isEmpty { throw Problem("请检查字幕时间码。") }
    }
  }
  func seek(_ seconds: Double) {
    guard seconds >= 0, seconds <= job.duration else { return }
    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 60000))
  }
  func save(_ text: String, to file: URL) {
    do {
      try text.write(to: file, atomically: true, encoding: .utf8)
      output = file
      notice = "已保存"
    } catch { notice = error.localizedDescription }
  }
  func run(_ body: @escaping @MainActor () async throws -> Void) {
    busy = true
    notice = ""
    work = Task {
      defer { busy = false }
      do { try await body() } catch { notice = error.localizedDescription }
    }
  }
}
