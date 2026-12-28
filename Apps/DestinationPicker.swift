import SwiftUI
import UniformTypeIdentifiers

struct FolderPicker: View {
  @Binding var directory: Data?
  var fallback = "应用资料库"
  @State private var show = false
  @State private var label = ""
  @State private var refresh = 0
  var body: some View {
    Button {
      show = true
    } label: {
      HStack {
        Label("保存位置", systemImage: "folder")
        Spacer(minLength: 8)
        Text(label).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
      }.contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityIdentifier("destinationPicker")
      .onChange(of: directory) { refresh += 1 }
      .task(id: refresh) {
        guard let directory else {
          label = fallback
          return
        }
        let name = await Task.detached {
          if let id = WebDAVTarget.id(directory) {
            return (try? WebDAVTarget.find(id).name) ?? "重新配置 WebDAV"
          }
          return (try? folderURL(directory).lastPathComponent) ?? "重新授权文件夹"
        }.value
        if !Task.isCancelled { label = name }
      }
      .onChange(of: show) { if !show { refresh += 1 } }
      .sheet(isPresented: $show) {
        DestinationPicker(current: directory, fallback: fallback) { directory = $0 }
      }
  }
}

struct DestinationPicker: View {
  @Environment(\.dismiss) private var dismiss
  let current: Data?
  var fallback = "应用资料库"
  let select: (Data?) -> Void
  @State private var importing = false
  @State private var editing: WebDAVTarget?
  @State private var targets = [WebDAVTarget]()
  @State private var error = ""
  private func choose(_ data: Data?) {
    select(data)
    dismiss()
  }
  private func reload() {
    do { targets = try WebDAVTarget.all() } catch { self.error = error.localizedDescription }
  }
  var body: some View {
    NavigationStack {
      Form {
        Section {
          Button {
            choose(nil)
          } label: {
            HStack {
              Label(fallback, systemImage: "internaldrive")
              Spacer()
              if current == nil { Image(systemName: "checkmark") }
            }
          }.accessibilityIdentifier("keepLocal")
          Button("选择文件夹…", systemImage: "folder.badge.plus") { importing = true }
        } footer: {
          #if os(iOS)
            Text("在“文件”中连接 SMB 服务器或启用网盘后，可选择允许写入的文件夹。")
          #else
            Text("在访达中按 ⌘K 连接 SMB 服务器，也可选择 iCloud 云盘或已同步的网盘文件夹。")
          #endif
        }
        Section {
          ForEach(targets) { target in
            HStack {
              Button {
                choose(target.reference)
              } label: {
                HStack {
                  Label(target.name, systemImage: "externaldrive.connected.to.line.below")
                  Spacer()
                  if target.reference == current { Image(systemName: "checkmark") }
                }.contentShape(Rectangle())
              }.buttonStyle(.plain)
              Button("编辑", systemImage: "info.circle") { editing = target }.labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
          }
          Button("添加 WebDAV…", systemImage: "plus") { editing = WebDAVTarget() }
            .accessibilityIdentifier("addWebDAV")
        } header: {
          Text("NAS 与网盘")
        } footer: {
          Text("下载完成后保留本机文件，并将副本写入所选位置。WebDAV 上传期间请保持应用在前台。")
        }
        if !error.isEmpty { Text(error).foregroundStyle(.orange) }
      }.formStyle(.grouped).navigationTitle("保存位置")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }
    .onAppear(perform: reload)
    .sheet(item: $editing) { item in
      WebDAVEditor(target: item, exists: targets.contains(where: { $0.id == item.id })) { removed in
        editing = nil
        reload()
        if removed {
          if current == item.reference { select(nil) }
        } else {
          choose(item.reference)
        }
      }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
      do { choose(try makeBookmark(result.get())) } catch CocoaError.userCancelled { return } catch
      { self.error = error.localizedDescription }
    }
    #if os(macOS)
      .frame(width: 490, height: 410)
    #endif
  }
}

private struct WebDAVEditor: View {
  @Environment(\.dismiss) private var dismiss
  @State var target: WebDAVTarget
  let exists: Bool
  let finish: (Bool) -> Void
  @State private var message = ""
  @State private var checking = false
  @State private var removing = false
  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("名称", text: $target.name, prompt: Text("家庭 NAS"))
          TextField(
            "文件夹地址", text: Binding(get: { target.address }, set: { target.changeAddress(to: $0) }),
            prompt: Text("https://nas.example.org/dav/视频/")
          )
          #if os(iOS)
            .keyboardType(.URL)
          #endif
          TextField("用户名", text: $target.username)
          SecureField("密码或应用专用密码", text: $target.password)
          Button("检查连接") {
            checking = true
            message = ""
            Task {
              defer { checking = false }
              do {
                try await target.test()
                message = "已确认文件夹可访问，未写入文件。"
              } catch { message = error.localizedDescription }
            }
          }
          if checking { ProgressView() }
          if !message.isEmpty { Text(message).font(.callout) }
        } footer: {
          Text("使用 HTTPS 和 Basic 认证。凭据仅保存在本机配置文件中。")
        }
        if exists { Button("移除此位置", role: .destructive) { removing = true } }
      }.formStyle(.grouped).autocorrectionDisabled()
        #if os(iOS)
          .textInputAutocapitalization(.never)
        #endif
        .navigationTitle("WebDAV").disabled(checking)
        .onChange(of: target.address) { message = "" }
        .onChange(of: target.username) { message = "" }
        .onChange(of: target.password) { message = "" }
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("保存并使用") {
              target.name = target.name.trimmingCharacters(in: .whitespacesAndNewlines)
              target.address = target.address.trimmingCharacters(in: .whitespacesAndNewlines)
              do {
                try target.save()
                finish(false)
              } catch { message = error.localizedDescription }
            }.disabled(checking)
          }
        }
    }
    .confirmationDialog(
      "移除后，使用该位置的任务需重新选择目录。远程文件将保留。", isPresented: $removing, titleVisibility: .visible
    ) {
      Button("移除", role: .destructive) {
        do {
          try target.save(removing: true)
          finish(true)
        } catch { message = error.localizedDescription }
      }
    }
    #if os(macOS)
      .frame(width: 480, height: 390)
    #endif
  }
}
