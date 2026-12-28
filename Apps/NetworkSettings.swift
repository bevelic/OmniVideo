import SwiftUI
import UniformTypeIdentifiers

struct NetworkSettings: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase
  @State private var saved = Access()
  @State private var draft = Access()
  @State private var selected: String
  @State private var custom: String
  @State private var kind = Access.Kind.cookies
  @State private var token = ""
  @State private var username = ""
  @State private var password = ""
  @State private var importing = false
  @State private var status = ""
  @State private var ready = false
  @State private var busy = false
  @State private var proxy = false
  @State private var cloudServer = ""
  @State private var uuid = ""
  @State private var cloudPassword = ""
  @State private var minutes = 0
  @State private var configured = false
  @State private var disconnect = false
  @State private var jar = ""
  @State private var check: SiteCheck?
  @State private var replacing = false
  @State private var removing = false
  @State private var loginHost: String?
  @State private var showingLogin = false

  private let retryHost: String
  private let retry: (() -> Void)?

  init(siteName: String = "", retry: (() -> Void)? = nil) {
    self.retryHost = siteName.lowercased()
    self.retry = retry
    let home = siteName.isEmpty ? "www.youtube.com" : siteName.lowercased()
    let preset = Platform.catalog.first { $0.host == home }
    _selected = State(initialValue: preset?.host ?? "")
    _custom = State(initialValue: preset == nil ? home : "")
  }

  private var site: String {
    selected.isEmpty
      ? custom.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : selected
  }
  private var platform: Platform? { Platform.catalog.first { $0.host == selected } }
  private var isYouTube: Bool {
    guard let url = URL(string: "https://" + site) else { return false }
    return youtube(url)
  }
  private var kinds: [Access.Kind] { isYouTube ? [.cookies, .cloud] : Access.Kind.allCases }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        Picker("设置", selection: $proxy) {
          Text("站点认证").tag(false)
          Text("网络代理").tag(true)
        }.pickerStyle(.segmented).labelsHidden().controlGlass().padding(.horizontal).padding(
          .top, 12)
        Form {
          if proxy {
            proxySection
          } else {
            siteSection
            if saved.sites[site] != nil { diagnostics }
            credentials
            if saved.sites[site] == nil { diagnostics }
            if !saved.sites.isEmpty { accounts }
          }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
        if busy { ProgressView().controlSize(.small).padding(8) }
        if !status.isEmpty {
          Text(status).font(.callout).padding(.horizontal).padding(.vertical, 10)
            .accessibilityIdentifier("authStatus")
        }
      }
      .background { WorkspaceBackground() }
      .disabled(!ready || busy)
      .navigationTitle("网络与认证")
      .toolbar {
        if let retry, !proxy, site == retryHost {
          ToolbarItem(placement: .primaryAction) {
            Button("重试此任务") {
              dismiss()
              retry()
            }.disabled(busy || !ready)
          }
        }
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(busy) }
      }
    }
    .interactiveDismissDisabled(busy)
    #if os(macOS)
      .frame(minWidth: 540, idealWidth: 580, minHeight: 540, idealHeight: 650)
    #endif
    .onAppear {
      do {
        saved = try Access.current
        draft = saved
        configured = try LocalConfig.shared.value(CookieCloud.configName) != nil
        resetSite()
        ready = true
      } catch { status = error.localizedDescription }
    }
    .onChange(of: site) { resetSite() }
    .onChange(of: kind) { if !showingLogin { clearInput() } }
    .onChange(of: proxy) { status = "" }
    .sheet(
      isPresented: $showingLogin,
      onDismiss: {
        if isYouTube && saved.sites[site] == .cloud && !busy { sync(site) }
      }
    ) {
      #if os(iOS)
        if isYouTube, let url = try? LoginSession.entry(site) {
          SystemLogin(url: url).ignoresSafeArea()
        } else {
          loginWindow
        }
      #else
        loginWindow
      #endif
    }
    .onChange(of: scenePhase) { _, phase in
      guard phase == .active, let host = loginHost else { return }
      loginHost = nil
      if site == host && !busy && saved.sites[host] == .cloud { sync(host) }
    }
    .onReceive(NotificationCenter.default.publisher(for: .cloudStatusChanged)) { note in
      do {
        let next = try Access.current
        if next.cloudPlans?[site] != saved.cloudPlans?[site] { check = nil }
        saved = next
        if let message = note.userInfo?["message"] as? String { status = message }
      } catch { status = error.localizedDescription }
    }
    .confirmationDialog("替换 \(site) 的现有凭据？", isPresented: $replacing, titleVisibility: .visible) {
      Button("替换", role: .destructive) { save() }
    } message: {
      Text("每个站点保留一种凭据。新凭据通过格式检查后才会替换。")
    }
    .confirmationDialog("移除 \(site) 的本机凭据？", isPresented: $removing, titleVisibility: .visible) {
      Button("移除", role: .destructive) { remove() }
    }
    .confirmationDialog("移除本机 CookieCloud 服务？", isPresented: $disconnect, titleVisibility: .visible)
    {
      Button("移除服务", role: .destructive) { removeService() }
    } message: {
      Text("停止所有站点的同步，已导入的 Cookie 保留为手动凭据。")
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
      do {
        let url = try result.get()
        perform {
          let imported = try await Self.readFile(url, host: site)
          preview(imported)
        }
      } catch CocoaError.userCancelled { return } catch { status = "无法选择文件，请重试。" }
    }
  }

  private var siteSection: some View {
    Section {
      Picker("平台", selection: $selected) {
        ForEach(Platform.catalog) { Text($0.name).tag($0.host) }
        Text("自定义站点").tag("")
      }.accessibilityIdentifier("authPlatform")
      if let platform {
        HStack {
          SiteIcon(site: platform, size: 28)
          Text(platform.host).foregroundStyle(.secondary)
          Spacer()
          loginButton
        }
      } else {
        TextField("完整域名", text: $custom, prompt: Text("media.example.org"))
          .autocorrectionDisabled()
          #if os(iOS)
            .textInputAutocapitalization(.never).keyboardType(.URL)
          #endif
      }
      if platform == nil { loginButton }
      if let current = saved.sites[site] {
        LabeledContent("已保存", value: label(current))
        if let plan = saved.cloudPlans?[site] {
          LabeledContent(
            "上次同步", value: plan.lastSuccess.formatted(date: .abbreviated, time: .shortened))
          if let message = plan.failure { Text(message).font(.caption).foregroundStyle(.orange) }
          HStack {
            Picker("同步间隔", selection: Binding(get: { plan.minutes }, set: updateInterval)) {
              intervals
            }
            Button("立即同步") { sync(site) }.buttonStyle(.borderless)
          }
        }
      }
    } footer: {
      if isYouTube {
        Text(
          saved.sites[site] == .cloud
            ? "关闭登录页后会从 CookieCloud 同步。请在安装了同步插件的浏览器完成登录和上传。"
            : "YouTube 登录使用系统浏览器，应用无法读取其中的 Cookie。请通过 CookieCloud 或手动导入。")
      } else {
        Text("在应用内登录后，点“保存并关闭”仅保存本站 Cookie。已有标签页刷新后生效。")
      }
    }
  }

  private var loginButton: some View {
    Button("浏览器登录…", systemImage: "person.crop.circle") {
      do {
        let url = try LoginSession.entry(site)
        #if os(macOS)
          if isYouTube {
            if saved.sites[site] == .cloud { loginHost = site }
            openURL(url)
            return
          }
        #endif
        #if os(iOS)
          guard url.scheme == "https" else { return }
        #endif
        showingLogin = true
      } catch { status = error.localizedDescription }
    }.buttonStyle(.borderless).disabled(site.isEmpty).accessibilityIdentifier("siteLogin")
  }

  private var loginWindow: some View {
    LoginWindow(host: site, replacing: saved.sites[site] != nil) { value in
      let name = try Access.domain(site)
      try storeCredential(value, name: name, method: .cookies, browser: true)
      kind = .cookies
      status = "已保存本站会话，账号权限尚未验证。"
    }
  }

  private func label(_ method: Access.Kind) -> String {
    method == .cookies ? "Cookie" : method.rawValue
  }
  private var intervals: some View {
    Group {
      Text("手动").tag(0)
      ForEach([15, 30, 60], id: \.self) { Text("\($0) 分钟").tag($0) }
    }
  }

  private var credentials: some View {
    Section {
      Picker("认证方式", selection: $kind) {
        ForEach(kinds, id: \.self) { Text(label($0)).tag($0) }
      }.accessibilityIdentifier("authMethod")
      switch kind {
      case .cookies:
        HStack {
          PasteButton(payloadType: String.self) { values in
            guard let value = values.first else { return }
            jar = ""
            perform { preview(try await Self.parse(value, host: site)) }
          }.accessibilityLabel("粘贴 Cookie")
          Button("导入 Cookie 文件…", systemImage: "doc.badge.plus") { importing = true }
            .buttonStyle(.borderless)
        }.disabled(site.isEmpty)
        if !jar.isEmpty {
          LabeledContent("待保存", value: "\(CookieImport.count(jar)) 条 · \(site)")
          saveButton
        }
      case .cloud:
        if configured {
          LabeledContent("CookieCloud", value: "已配置 · 本地文件")
          if saved.sites[site] != .cloud {
            Picker("同步间隔", selection: $minutes) { intervals }
            saveButton
          }
          Button("移除同步服务…", role: .destructive) { disconnect = true }.buttonStyle(.borderless)
        } else {
          TextField("服务地址", text: $cloudServer, prompt: Text("https://cloud.example.org"))
            .autocorrectionDisabled()
            #if os(iOS)
              .textInputAutocapitalization(.never).keyboardType(.URL)
            #endif
          SecureField("UUID", text: $uuid)
          SecureField("加密密码", text: $cloudPassword)
          Button("保存服务到本地", action: saveService)
            .disabled(cloudServer.isEmpty || uuid.isEmpty || cloudPassword.isEmpty)
        }
      case .api, .bearer:
        SecureField("密钥或令牌", text: $token)
        saveButton.disabled(token.isEmpty)
      }
    } header: {
      Text(saved.sites[site] == nil ? "添加凭据" : "更新凭据")
    } footer: {
      switch kind {
      case .cookies:
        Text("支持粘贴 Cookie 请求头，或导入 Chrome 扩展导出的 JSON 和 Netscape 文件。只保存本站 Cookie，未标注域名的内容绑定到所选站点。")
      case .cloud:
        Text("在本机解密，仅保存本站 Cookie。凭据以明文保存在本机配置文件，自动同步需要应用运行。")
        if isYouTube { Text("同步后会向 www.youtube.com 验证网页登录状态。") }
      case .api, .bearer:
        Text("仅用于支持该请求头的 HTTPS 直链和订阅。网页解析使用 Cookie。")
      }
    }
  }

  private var saveButton: some View {
    Button(kind == .cloud ? "同步并保存" : "保存到本地") {
      if saved.sites[site] == nil { save() } else { replacing = true }
    }.disabled(site.isEmpty)
  }

  private var diagnostics: some View {
    Section {
      HStack {
        Button("检查连接与登录", systemImage: "checkmark.shield") {
          perform {
            let result = try await SiteCheck.run(site, using: Access.current)
            if saved.cloudPlans?[site] != nil {
              var next = try Access.current
              next.cloudPlans?[site]?.verification = result
              try next.persist()
              saved = next
            }
            check = result
          }
        }.disabled(site.isEmpty).buttonStyle(.borderless).accessibilityIdentifier("checkAuth")
        Spacer()
        if saved.sites[site] != nil {
          Button("移除凭据…", role: .destructive) { removing = true }.buttonStyle(.borderless)
        }
      }
      if let check = check ?? saved.cloudPlans?[site]?.verification {
        LabeledContent("网络", value: check.network)
        LabeledContent("本机凭据", value: check.credentials)
        LabeledContent("登录状态", value: check.session)
      }
    } footer: {
      if check != nil || saved.cloudPlans?[site]?.verification != nil {
        Text("检查使用已保存的凭据，不验证具体视频的访问权限。")
      }
    }
  }

  private var accounts: some View {
    Section("已配置站点") {
      ForEach(saved.sites.keys.sorted(), id: \.self) { host in
        Button {
          if Platform.catalog.contains(where: { $0.host == host }) {
            selected = host
          } else {
            custom = host
            selected = ""
          }
        } label: {
          HStack {
            Text(host)
            Spacer()
            if let kind = saved.sites[host] { Text(label(kind)).foregroundStyle(.secondary) }
            if site == host { Image(systemName: "checkmark").foregroundStyle(.tint) }
          }
        }.buttonStyle(.plain)
      }
    }
  }

  private var proxySection: some View {
    Section {
      Picker("代理", selection: $draft.mode) {
        ForEach(Access.Mode.allCases, id: \.self) { Text($0.rawValue) }
      }
      if draft.custom {
        TextField("主机", text: $draft.host)
        TextField("端口", text: $draft.port)
        Toggle("代理需要认证", isOn: $draft.authenticated)
        if draft.authenticated {
          TextField("用户名", text: $username)
          SecureField("密码", text: $password)
        }
      }
      Button("应用代理设置", action: apply)
    } footer: {
      Text("新设置用于后续下载和订阅检查。内置浏览器使用系统网络。iPhone 的自定义网络和认证下载需保持应用在前台。")
    }
  }

  private func resetSite() {
    clearInput()
    let old = saved.sites[site]
    kind = old.flatMap { kinds.contains($0) ? $0 : nil } ?? (configured ? .cloud : .cookies)
    minutes = saved.cloudPlans?[site]?.minutes ?? 0
    loginHost = nil
  }

  private func clearInput() {
    token = ""
    jar = ""
    cloudServer = ""
    uuid = ""
    cloudPassword = ""
    status = ""
    check = nil
  }

  private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    status = ""
    check = nil
    Task { @MainActor in
      defer { busy = false }
      do { try await operation() } catch {
        status = (error as? Problem)?.errorDescription ?? "操作失败，请检查配置或文件后重试。"
      }
    }
  }

  private nonisolated static func parse(_ text: String, host: String) async throws -> String {
    try CookieImport.parse(text, host: host)
  }

  private nonisolated static func readFile(_ file: URL, host: String) async throws -> String {
    let scoped = file.startAccessingSecurityScopedResource()
    defer { if scoped { file.stopAccessingSecurityScopedResource() } }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    guard let data = try handle.read(upToCount: CookieImport.limit + 1),
      data.count <= CookieImport.limit, let text = String(data: data, encoding: .utf8)
    else {
      throw Problem("请使用不超过 4 MB 的 UTF-8 Cookie 文件。")
    }
    return try CookieImport.parse(text, host: host)
  }

  private func preview(_ imported: String) {
    jar = imported
    status = "已识别 \(CookieImport.count(imported)) 条 Cookie，请确认站点后保存。"
  }

  private func saveService() {
    perform {
      let account = try CookieCloud(server: cloudServer, uuid: uuid, password: cloudPassword)
      try account.save()
      configured = true
      clearInput()
      status = "已保存服务。请为需要同步的站点单独启用。"
    }
  }

  private func removeService() {
    perform {
      var next = try Access.current
      for (host, method) in next.sites where method == .cloud { next.sites[host] = .cookies }
      next.cloudPlans = nil
      try next.persist()
      saved = next
      try LocalConfig.shared.save(nil, as: CookieCloud.configName)
      configured = false
      resetSite()
      status = "已移除 CookieCloud 服务"
    }
  }

  private func save() {
    perform {
      let name = try Access.domain(site)
      let hadBrowserLogin = try Access.current.browserLogins?.contains(name) == true
      let value: String
      switch kind {
      case .cookies: value = try Access.cookies(jar, host: name)
      case .cloud:
        let count = try await CloudSync.enable(name, minutes: minutes)
        if hadBrowserLogin { await LoginSession.replaceBrowserCookies([], host: name) }
        saved = try Access.current
        clearInput()
        status = "已同步 \(count) 条 \(name) Cookie"
        return
      case .bearer, .api:
        guard !isYouTube, !token.isEmpty, token.utf8.allSatisfy({ 33...126 ~= $0 }) else {
          throw Problem("请检查认证方式，密钥中不能含空格或换行。")
        }
        value = token
      }
      try storeCredential(value, name: name, method: kind)
      if hadBrowserLogin { await LoginSession.replaceBrowserCookies([], host: name) }
      status = "已保存 \(name) 的凭据"
    }
  }

  private func storeCredential(
    _ value: String, name: String, method: Access.Kind, browser: Bool = false
  ) throws {
    var next = try Access.current
    let key = "site/" + name
    let previous = try LocalConfig.shared.value(key)
    next.sites[name] = method
    if browser {
      next.browserLogins = (next.browserLogins ?? []).union([name])
    } else {
      next.browserLogins?.remove(name)
    }
    next.cloudPlans?[name] = nil
    try LocalConfig.shared.save(value, as: key)
    do { try next.persist() } catch {
      try LocalConfig.shared.save(previous, as: key)
      throw error
    }
    saved = next
    clearInput()
  }

  private func sync(_ name: String) {
    perform {
      let changed = try await CloudSync.refresh(name, reason: .manual)
      saved = try Access.current
      status = changed ? "已更新 \(name) 的 Cookie" : "已同步，Cookie 没有变化"
    }
  }

  private func updateInterval(_ value: Int) {
    do {
      var next = try Access.current
      next.cloudPlans?[site]?.minutes = value
      try next.persist()
      saved = next
      minutes = value
    } catch { status = error.localizedDescription }
  }

  private func remove() {
    perform {
      let name = try Access.domain(site)
      var next = try Access.current
      try LocalConfig.shared.save(nil, as: "site/" + name)
      next.sites[name] = nil
      next.browserLogins?.remove(name)
      next.cloudPlans?[name] = nil
      try next.persist()
      saved = next
      resetSite()
      await LoginSession.replaceBrowserCookies([], host: name)
      status = "已移除 \(name) 的凭据"
    }
  }

  private func apply() {
    do {
      let current = try Access.current
      var next = current.applyingProxy(from: draft)
      if next.custom {
        let (name, number) = try next.address()
        next.host = name
        next.port = String(number)
      } else {
        next.authenticated = false
      }
      if next.authenticated {
        if !username.isEmpty && !password.isEmpty
          && username.utf8.count + password.utf8.count < 1024
        {
          try LocalConfig.shared.save(
            String(decoding: try JSONEncoder().encode([username, password]), as: UTF8.self),
            as: next.proxyKey)
        } else if !saved.authenticated || saved.proxyKey != next.proxyKey || !username.isEmpty
          || !password.isEmpty
        {
          throw Problem("请输入代理用户名和密码，合计不得超过 1023 字节。")
        }
      }
      let previous = saved
      try next.persist()
      saved = next
      draft = next
      username = ""
      password = ""
      status = "已应用\(next.mode.rawValue)设置"
      if previous.authenticated && (!next.authenticated || previous.proxyKey != next.proxyKey) {
        try LocalConfig.shared.save(nil, as: previous.proxyKey)
      }
    } catch { status = error.localizedDescription }
  }
}
