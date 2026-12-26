import SwiftUI

struct PresetMenu: View {
  @Environment(Store.self) private var store
  @Binding var profile: Profile
  @Binding var directory: Data?
  @Binding var rate: Int?
  @Binding var language: String?
  @State private var naming = false
  @State private var name = ""
  var presets: [DownloadPreset] { store.library.presets ?? [] }
  var body: some View {
    HStack {
      Menu("应用预设") {
        ForEach(presets) { preset in
          Button(preset.name + " · " + preset.profile.label) {
            profile = preset.profile
            directory = preset.directory
            rate = preset.rate
            language = preset.language
          }
        }
      }.disabled(presets.isEmpty)
      Spacer()
      Button("存为预设…") {
        name = ""
        naming = true
      }
      .alert("保存下载预设", isPresented: $naming) {
        TextField("预设名称", text: $name)
        Button("取消", role: .cancel) {}
        Button("保存") {
          store.library.presets =
            presets + [
              DownloadPreset(
                name: clean, profile: profile, directory: directory, rate: rate, language: language)
            ]
          store.persist()
        }.disabled(clean.isEmpty || presets.contains { $0.name == clean })
      } message: {
        Text("保存格式、目录和网页下载参数。单个视频的轨道与授权独立设置。")
      }
    }.buttonStyle(.borderless)
  }
  var clean: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
}
