import SwiftUI

struct BrandMark: View {
  var body: some View {
    ZStack {
      ForEach(["Base", "Fold", "Crest"], id: \.self) { layer in
        Image("site-" + layer).resizable().scaledToFit()
      }
    }.shadow(color: .blue.opacity(0.2), radius: 9, y: 6).accessibilityHidden(true)
  }
}

struct SiteIcon: View {
  let site: Platform
  var size: CGFloat = 36
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: size * 0.29, style: .continuous).fill(.white)
        .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
      if let icon = site.icon {
        Image("site-" + icon).resizable().scaledToFit().frame(
          width: size * 0.63, height: size * 0.63)
      } else {
        let color: Color =
          switch site.id {
          case "xiaohongshu.com", "weibo.com": .red
          case "soundcloud.com": .orange
          case "vimeo.com": .cyan
          case "pinterest.com": .red
          default: .blue
          }
        RoundedRectangle(cornerRadius: size * 0.29, style: .continuous).fill(color.gradient)
        Text(site.id == "xiaohongshu.com" ? "小红书" : String(site.name.prefix(1))).font(
          .system(
            size: size * (site.id == "xiaohongshu.com" ? 0.27 : 0.52), weight: .heavy,
            design: .rounded)
        ).foregroundStyle(.white)
      }
    }.frame(width: size, height: size).accessibilityHidden(true)
  }
}

struct PlatformsView: View {
  @Environment(Store.self) var store
  let browse: (URL) -> Void
  @State private var query = ""
  @State private var editing: Platform?
  var body: some View {
    let sites = Platform.catalog.filter {
      query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
        || $0.domains.contains(where: { $0.localizedCaseInsensitiveContains(query) })
    }
    ScrollView {
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: 275, maximum: 460), spacing: 16)], spacing: 16
      ) {
        ForEach(sites) { site in
          let rule = store.library.rule(for: site.home)
          VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
              SiteIcon(site: site, size: 42)
              VStack(alignment: .leading, spacing: 3) {
                Text(site.name).font(.headline)
                Text(site.host).foregroundStyle(.secondary).font(.caption)
              }
              Spacer()
              let pinned = store.library.homeSites.contains(site)
              let action = pinned ? "从首页移除" : "固定到首页"
              Button(action, systemImage: pinned ? "pin.fill" : "pin") {
                store.library.toggleHomeSite(site)
                store.persist()
              }.labelStyle(.iconOnly).buttonStyle(.borderless)
                .accessibilityLabel(action + site.name).help(action)
              Button("打开网站", systemImage: "safari") { browse(site.home) }
                .labelStyle(.iconOnly).buttonStyle(.glass).help("在浏览器中打开")
            }
            HStack {
              Text(rule.profile?.label ?? "默认格式").lineLimit(1)
              #if os(macOS)
                Text("·")
                Text(rule.intake.rawValue).lineLimit(1)
              #endif
              Spacer()
              Button("配置…") { editing = site }.buttonStyle(.bordered)
            }.font(.callout).foregroundStyle(.secondary)
          }.padding(18).background(.background, in: RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).stroke(.quaternary, lineWidth: 0.6) }
        }
      }.padding(22)
      if sites.isEmpty { ContentUnavailableView.search(text: query) }
      #if os(iOS)
        Text("iPhone 可浏览网站、保存公开媒体直链和订阅附件。站点专用解析在 Mac 上运行。").font(.footnote).foregroundStyle(
          .secondary
        ).padding(.horizontal)
      #endif
    }.searchable(text: $query, prompt: "搜索平台或域名")
      .sheet(item: $editing) { site in
        SiteEditor(site: site, rule: store.library.rule(for: site.home))
      }
  }
}

struct SiteEditor: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  let site: Platform
  @State var rule: SiteRule
  @State private var auth = false
  @State private var consent = false
  var body: some View {
    NavigationStack {
      Form {
        Section {
          HStack(spacing: 12) {
            SiteIcon(site: site, size: 44)
            VStack(alignment: .leading) {
              Text(site.name).font(.headline)
              Text(site.host).foregroundStyle(.secondary)
            }
          }
          Button("站点认证与代理…", systemImage: "key") { auth = true }
        }
        Section("下载偏好") {
          Picker("格式", selection: $rule.profile) {
            Text("跟随全局设置").tag(nil as Profile?)
            ForEach(Profile.allCases) { Text($0.label).tag(Optional($0)) }
          }
          FolderPicker(directory: $rule.directory, fallback: "跟随全局设置")
          #if os(macOS)
            WebsiteOptions(language: $rule.language, rate: $rule.rate)
          #endif
        }
        #if os(macOS)
          Section {
            Picker("发现链接时", selection: $rule.intake) {
              ForEach(Intake.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }
            if rule.intake != .ignore {
              TextField("链接包含", text: $rule.include, prompt: Text("不限"))
              TextField("排除链接", text: $rule.exclude, prompt: Text("不限"))
            }
            if rule.intake == .automatic {
              Toggle("我有权自动保存匹配的视频", isOn: $consent)
            }
          } header: {
            Text("剪贴板监听")
          } footer: {
            Text(store.library.watching == true ? "仅处理新复制的链接，频道和播放列表不会自动下载。" : "在侧栏的“链接监听”中开启后生效。")
          }
        #endif
      }.formStyle(.grouped).scrollContentBackground(.hidden).background { WorkspaceBackground() }
        .navigationTitle("平台设置")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("保存") {
              var rules = store.library.siteRules ?? [:]
              rules[site.id] = rule
              store.library.siteRules = rules
              store.persist()
              dismiss()
            }.disabled(rule.intake == .automatic && !consent)
          }
        }
    }.sheet(isPresented: $auth) { NetworkSettings(siteName: site.host) }
      .onAppear { if store.library.rule(for: site.home).intake == .automatic { consent = true } }
      #if os(macOS)
        .frame(width: 510, height: 590)
      #endif
  }
}

#if os(macOS)
  struct LinkMonitor: View {
    @Environment(Store.self) var store
    @State private var selected: Platform?
    let review: (URL) -> Void
    let batch: ([URL]) -> Void
    var body: some View {
      Form {
        Section {
          Toggle(
            isOn: Binding(
              get: { store.library.watching == true },
              set: { enabled in
                store.library.watching = enabled
                store.listen(enabled)
                store.persist()
              })
          ) {
            Label("监听剪贴板", systemImage: "doc.on.clipboard").font(.headline)
          }
          Toggle(
            "同时收集其他网站的媒体直链",
            isOn: Binding(
              get: { store.library.watchDirect == true },
              set: {
                store.library.watchDirect = $0
                store.persist()
              }))
        } footer: {
          Text("开启后，Mac 在应用运行时检查新复制的链接。待确认列表仅保存在内存中，最多 100 条。")
        }
        if !store.inbox.isEmpty {
          Section {
            ForEach(store.inbox, id: \.mediaKey) { url in
              HStack {
                if let site = url.platform { SiteIcon(site: site, size: 28) }
                Text(url.host.map { $0 + url.path } ?? url.displayTitle).lineLimit(1)
                  .truncationMode(.middle)
                Spacer()
                Button("下载…") { review(url) }
                Button("忽略", systemImage: "xmark") { store.inbox.removeAll { $0 == url } }
                  .labelStyle(.iconOnly)
              }
            }
          } header: {
            HStack {
              Text("待确认 · \(store.inbox.count)")
              Spacer()
              Button("清空") { store.inbox = [] }
            }
          }
        }
        Section("平台规则") {
          ForEach(Platform.catalog) { site in
            Button {
              selected = site
            } label: {
              HStack(spacing: 12) {
                SiteIcon(site: site, size: 29)
                Text(site.name)
                Spacer()
                Text(store.library.rule(for: site.home).intake.rawValue).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
              }.contentShape(Rectangle())
            }.buttonStyle(.plain)
          }
        }
      }.formStyle(.grouped).scrollContentBackground(.hidden)
        .toolbar {
          if !store.inbox.isEmpty {
            Button("批量选择…", systemImage: "checklist") { batch(store.inbox) }
          }
        }
        .sheet(item: $selected) { site in
          SiteEditor(site: site, rule: store.library.rule(for: site.home))
        }
    }
  }
#endif
