import SwiftUI
import WebKit

#if os(iOS)
  import SafariServices
#endif

enum LoginSession {
  @MainActor static let browser = WKWebsiteDataStore.nonPersistent()

  static func entry(_ host: String) throws -> URL {
    let domain = try Access.domain(host)
    let paths = [
      "www.youtube.com": "/signin?next=%2Ffeed%2Fsubscriptions",
      "x.com": "/i/flow/login", "www.instagram.com": "/accounts/login/", "www.tiktok.com": "/login",
      "www.reddit.com": "/login/", "www.facebook.com": "/", "www.pinterest.com": "/login/",
      "vimeo.com": "/log_in", "www.twitch.tv": "/login",
    ]
    guard let url = webURL("https://" + domain + (paths[domain] ?? "/")) else {
      throw Problem("请检查站点地址。")
    }
    return url
  }

  static func scoped(_ cookies: [HTTPCookie], host: String) -> [HTTPCookie] {
    cookies.filter { cookie in
      let domain = cookie.domain.lowercased()
      return
        (domain == host || domain == "." + host
        || (domain.hasPrefix(".") && domain.dropFirst().contains(".") && host.hasSuffix(domain)))
        && (cookie.expiresDate ?? .distantFuture) > Date()
        && CookieImport.valid(cookie.name, cookie.value)
    }
  }

  static func jar(_ cookies: [HTTPCookie], host: String) throws -> String {
    let matching = scoped(cookies, host: host)
    let markers = [
      "x.com": "auth_token", "www.instagram.com": "sessionid", "www.bilibili.com": "SESSDATA",
      "www.facebook.com": "c_user", "weibo.com": "SUB",
    ]
    if let marker = markers[host],
      !matching.contains(where: { $0.name == marker && !$0.value.isEmpty })
    {
      throw Problem("还没有检测到本站登录会话。请完成登录，或取消后导入 Cookie。")
    }
    let lines = matching.map { cookie in
      let expiry = cookie.expiresDate.map { String(Int64($0.timeIntervalSince1970)) } ?? "0"
      return [host, "FALSE", cookie.path, "TRUE", expiry, cookie.name, cookie.value].joined(
        separator: "\t")
    }
    return try Access.cookies(lines.joined(separator: "\n"), host: host)
  }

  // Only sessions explicitly saved in this app may enter the browser. Never import manual or synced credentials here.
  static func restoredCookies(for url: URL, access: Access, config: LocalConfig = .shared) throws
    -> [HTTPCookie]
  {
    guard let host = url.host?.lowercased(), access.browserLogins?.contains(host) == true,
      access.sites[host] == .cookies, !youtube(url),
      let (_, jar) = try access.credentials(url, config: config)
    else { return [] }
    return jar.components(separatedBy: .newlines).compactMap { line in
      let fields = line.components(separatedBy: "\t")
      guard fields.count == 7, fields[0] == host else { return nil }
      var text = fields[5] + "=" + fields[6] + "; Path=" + fields[2] + "; Secure; HttpOnly"
      if let expiry = Int64(fields[4]), expiry > 0 {
        text += "; Max-Age=" + String(max(0, expiry - Int64(Date().timeIntervalSince1970)))
      }
      return HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": text], for: url).first
    }
  }

  @MainActor private static var restored = Set<String>()
  @MainActor static func restoreIfNeeded(_ url: URL) async {
    guard let host = url.host?.lowercased(), url.scheme == "https",
      url.port == nil || url.port == 443,
      restored.insert(host).inserted
    else { return }
    do {
      let cookies = try restoredCookies(for: url, access: Access.current)
      for cookie in cookies { await browser.httpCookieStore.setCookie(cookie) }
    } catch {
      // Expired or missing credentials must not prevent opening a public page.
      restored.remove(host)
    }
  }

  @MainActor static func replaceBrowserCookies(_ cookies: [HTTPCookie], host: String) async {
    restored.insert(host)
    let store = browser.httpCookieStore
    for old in scoped(await store.allCookies(), host: host) { await store.deleteCookie(old) }
    for cookie in scoped(cookies, host: host) { await store.setCookie(cookie) }
  }
}

struct LoginWindow: View {
  let host: String
  let replacing: Bool
  let save: (String) throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var dataStore = WKWebsiteDataStore.nonPersistent()
  @State private var tab: BrowserTab?
  @State private var error = ""
  @State private var confirm = false
  @State private var saving = false

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if let tab {
          HStack {
            Button("后退", systemImage: "chevron.left") {
              if let last = tab.page.backForwardList.backList.last { tab.page.load(last) }
            }.disabled(tab.page.backForwardList.backList.isEmpty).labelStyle(.iconOnly)
            Spacer()
            Text(tab.page.url?.host ?? host).lineLimit(1).font(.callout.monospaced()).textSelection(
              .enabled)
            Spacer()
            Button("刷新", systemImage: "arrow.clockwise") { tab.page.reload() }.labelStyle(.iconOnly)
          }.padding(.horizontal).padding(.vertical, 8)
          if tab.page.isLoading {
            ProgressView(value: tab.page.estimatedProgress).progressViewStyle(.linear)
          }
          WebView(tab.page)
        }
        if !error.isEmpty { Text(error).foregroundStyle(.orange).padding() }
      }.navigationTitle("站点登录")
        #if os(iOS)
          .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消") { dismiss() }.disabled(saving)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("保存并关闭") { if replacing { confirm = true } else { capture() } }
              .disabled(saving || tab == nil).accessibilityIdentifier("saveSiteLogin")
          }
        }
        .confirmationDialog("替换 \(host) 的现有凭据？", isPresented: $confirm, titleVisibility: .visible) {
          Button("替换", role: .destructive) { capture() }
        } message: {
          Text("保存后本站将使用手动 Cookie，并停止该站点的 CookieCloud 同步。")
        }
    }
    .interactiveDismissDisabled(saving)
    .task {
      do {
        let url = try LoginSession.entry(host)
        let next = BrowserTab(store: dataStore, login: true)
        tab = next
        next.page.load(URLRequest(url: url))
      } catch { self.error = error.localizedDescription }
    }
    .onDisappear { tab?.page.stopLoading() }
    #if os(macOS)
      .frame(minWidth: 580, minHeight: 660)
    #endif
  }

  private func capture() {
    saving = true
    Task {
      defer { saving = false }
      do {
        let cookies = await dataStore.httpCookieStore.allCookies()
        let jar = try LoginSession.jar(cookies, host: host)
        try save(jar)
        await LoginSession.replaceBrowserCookies(cookies, host: host)
        dismiss()
      } catch { self.error = error.localizedDescription }
    }
  }
}

#if os(iOS)
  struct SystemLogin: UIViewControllerRepresentable {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    final class Delegate: NSObject, SFSafariViewControllerDelegate {
      let dismiss: DismissAction
      init(_ dismiss: DismissAction) { self.dismiss = dismiss }
      func safariViewControllerDidFinish(_ controller: SFSafariViewController) { dismiss() }
    }
    func makeCoordinator() -> Delegate { Delegate(dismiss) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
      let controller = SFSafariViewController(url: url)
      controller.delegate = context.coordinator
      return controller
    }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
  }
#endif
