import AVFoundation
import SwiftUI

struct MediaThumbnail: View {
  let job: Job
  @State private var artwork: CGImage?
  var body: some View {
    Rectangle().fill(.quaternary).aspectRatio(16 / 9, contentMode: .fit)
      .overlay {
        if let artwork {
          Image(decorative: artwork, scale: 1).resizable().scaledToFill()
        } else {
          Image(systemName: job.profile == .audio ? "waveform" : "play.rectangle.fill").font(
            .title2
          ).foregroundStyle(.tint)
        }
      }.clipShape(RoundedRectangle(cornerRadius: 12))
      .task(id: job.file) {
        guard let file = job.file, job.profile != .audio else { return }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 270)
        if let frame = try? await generator.image(
          at: CMTime(seconds: min(5, job.duration / 4), preferredTimescale: 600)), !Task.isCancelled
        {
          artwork = frame.image
        }
      }
  }
}

struct Toolbox: View {
  @Environment(Store.self) var store
  let importFiles: () -> Void
  @State private var tool = 0
  @State private var selected: Job?
  var body: some View {
    VStack(spacing: 8) {
      Picker("工具", selection: $tool) {
        Text("剪辑与变速").tag(0)
        Text("字幕与转写").tag(1)
        Text("摘要与笔记").tag(2)
        Text("格式转换").tag(3)
      }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 540).controlGlass().padding()
      let jobs = store.library.jobs.filter { $0.file != nil }
      if jobs.isEmpty {
        ContentUnavailableView {
          Label(
            "选择要处理的媒体",
            systemImage: [
              "scissors", "captions.bubble", "text.alignleft", "arrow.triangle.2.circlepath",
            ][tool])
        } actions: {
          Button("导入文件…", action: importFiles).buttonStyle(.glassProminent)
        }
      } else {
        List(jobs) { job in
          Button {
            selected = job
          } label: {
            HStack(spacing: 14) {
              MediaThumbnail(job: job).frame(width: 110)
              Text(job.title).font(.headline)
              Spacer()
              Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }.padding(.vertical, 6).contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
      }
    }.sheet(item: $selected) { job in Studio(job: job, section: tool) }
  }
}
