import SwiftUI

struct Start: View {
  @Environment(Store.self) var store
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme
  @Binding var input: String
  @FocusState private var focus: Bool
  let submit: () -> Void
  let options: (URL) -> Void
  let batch: () -> Void
  let subscribe: () -> Void
  let sites: () -> Void
  let browse: (URL) -> Void
  let navigate: (Page) -> Void
  let inspect: (Feed, Entry) -> Void
  @State private var dropping = false
  private var latest: (feed: Feed, entries: [Entry])? {
    for feed in store.library.feeds where !feed.updates.isEmpty {
      let rules = feed.rules
      let updates = rules.minutes > 0 ? store.library.timedEntries(feed.updates) : feed.updates
      let entries = Array(updates.lazy.filter(rules.matches).prefix(3))
      if !entries.isEmpty { return (feed, entries) }
    }
    return nil
  }
  var body: some View {
    @Bindable var settings = store
    GeometryReader { geometry in
      ScrollView {
        VStack(spacing: 0) {
          Spacer(minLength: 22)
          VStack(spacing: 8) {
            BrandMark().frame(width: 90, height: 90).padding(.bottom, -8)
            Text("OmniVideo").font(.system(size: 32, weight: .bold, design: .rounded)).tracking(
              -0.8)
          }.padding(.bottom, 28)
          composer
          HStack(spacing: 18) {
            if let url = webURL(input), url.directMedia && !input.contains("\n") {
              Button("下载选项…", systemImage: "slider.horizontal.3") { options(url) }
            }
            Button("批量添加…", systemImage: "square.stack") { batch() }
            Button("添加订阅…", systemImage: "dot.radiowaves.left.and.right") { subscribe() }
          }.buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(.secondary).padding(
            .top, 18)
          FolderPicker(directory: $settings.library.directory)
            .font(.callout).padding(.horizontal, 16).padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule).frame(maxWidth: 430).padding(.top, 18)
            .onChange(of: settings.library.directory) { store.persist() }
          let pinned = store.library.homeSites
          let columns = max(1, min(pinned.count + 1, Int(min(680, geometry.size.width - 48) / 64)))
          LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns),
            spacing: 18
          ) {
            ForEach(pinned) { site in
              Button {
                browse(site.home)
              } label: {
                VStack(spacing: 8) {
                  SiteIcon(site: site, size: 43)
                  Text(site.name).lineLimit(1).minimumScaleFactor(0.7)
                }.frame(maxWidth: .infinity).contentShape(Rectangle())
              }.help("打开 " + site.name)
            }
            Button(action: sites) {
              VStack(spacing: 8) {
                Image(systemName: "ellipsis").font(.title3.weight(.semibold)).frame(
                  width: 43, height: 43
                ).background(.quaternary, in: RoundedRectangle(cornerRadius: 13))
                Text("全部平台").lineLimit(1).minimumScaleFactor(0.7)
              }.frame(maxWidth: .infinity).contentShape(Rectangle())
            }
          }.buttonStyle(.plain).font(.caption).padding(.top, 26)
          #if os(iOS)
            if let shared = store.library.sharedLinks, !shared.isEmpty {
              VStack(alignment: .leading, spacing: 12) {
                Text("收到的分享").font(.headline)
                ForEach(shared, id: \.self) { url in
                  HStack {
                    if let site = url.platform { SiteIcon(site: site, size: 30) }
                    Button((url.host ?? "") + url.path) {
                      if url.isCollection && youtube(url) { options(url) } else { browse(url) }
                    }.lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("移除分享", systemImage: "xmark.circle.fill") {
                      store.library.sharedLinks?.removeAll { $0 == url }
                      store.persist()
                    }.labelStyle(.iconOnly).foregroundStyle(.secondary)
                  }
                }
              }.padding(.top, 26)
            }
          #endif
          if store.library.hideUpdates != true, let latest {
            let feed = latest.feed
            VStack(alignment: .leading, spacing: 14) {
              HStack {
                Text("订阅更新").font(.title3.weight(.semibold))
                Spacer()
                Button("查看全部", systemImage: "chevron.right") { navigate(.feeds) }
                  .labelStyle(.titleAndIcon).buttonStyle(.plain).font(.callout).foregroundStyle(
                    .secondary)
              }
              ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 16) {
                  ForEach(latest.entries) { entry in
                    Button {
                      inspect(feed, entry)
                    } label: {
                      VStack(alignment: .leading, spacing: 7) {
                        EntryArtwork(entry: entry)
                        Text(entry.title).font(.callout.weight(.medium)).lineLimit(2)
                          .multilineTextAlignment(.leading)
                        Text(feed.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                      }.frame(width: max(168, (min(geometry.size.width - 48, 680) - 32) / 3))
                    }.buttonStyle(.plain)
                  }
                }
              }.scrollIndicators(.hidden)
            }.padding(.top, 38)
          } else {
            HStack(spacing: 10) {
              if !store.library.jobs.isEmpty {
                Button("查看下载队列", systemImage: "tray.full") { navigate(.queue) }.buttonStyle(.glass)
              }
            }.padding(.top, 22)
          }
          Spacer(minLength: 34)
        }.frame(maxWidth: 680).padding(.horizontal, 24).frame(
          maxWidth: .infinity, minHeight: geometry.size.height)
      }.scrollDismissesKeyboard(.interactively)
        .background {
          RadialGradient(
            colors: [
              Color.cyan.opacity(scheme == .dark ? 0.09 : 0.08), Color.blue.opacity(0.045),
              Color.clear,
            ], center: UnitPoint(x: 0.5, y: 0.25), startRadius: 0,
            endRadius: min(560, geometry.size.width * 0.8)
          ).ignoresSafeArea()
        }
        .overlay {
          if dropping {
            RoundedRectangle(cornerRadius: 24).fill(.blue.opacity(0.1)).stroke(
              .blue, style: StrokeStyle(lineWidth: 2, dash: [7])
            ).padding(14).allowsHitTesting(false)
          }
        }
        .dropDestination(for: URL.self) { urls, _ in
          let files = urls.filter(\.isFileURL)
          store.add(files.map { Job(source: $0, title: $0.displayTitle, profile: .original) })
          let links = urls.filter { !$0.isFileURL }
          if !links.isEmpty {
            input = links.map(\.absoluteString).joined(separator: "\n")
            submit()
          } else if !files.isEmpty {
            navigate(.queue)
          }
          return !urls.isEmpty
        } isTargeted: {
          dropping = $0
        }
    }
  }
  var composer: some View {
    HStack(spacing: 10) {
      Image(systemName: "link").font(.title3).foregroundStyle(
        focus ? Color.accentColor : .secondary
      ).padding(.leading, 10)
      TextField("粘贴视频或频道链接", text: $input).textFieldStyle(.plain).font(.body)
        .focused($focus).autocorrectionDisabled().accessibilityIdentifier("mediaURL")
        .onSubmit { if !input.isEmpty { submit() } }
        #if os(macOS)
          .onAppear { focus = true }
        #endif
        #if os(iOS)
          .textInputAutocapitalization(.never).keyboardType(.URL).submitLabel(.go)
        #endif
      if input.isEmpty {
        #if os(macOS)
          Button("粘贴", systemImage: "doc.on.clipboard") {
            if let value = NSPasteboard.general.string(forType: .string),
              !LinkInput.urls(value).isEmpty
                || value.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("@")
            {
              input = value
              submit()
            } else {
              store.issue = "剪贴板中没有可用链接。"
            }
          }.buttonStyle(.glassProminent).controlSize(.large)
        #else
          PasteButton(payloadType: String.self) { items in
            input = items.joined(separator: "\n")
            submit()
          }.labelStyle(.iconOnly)
        #endif
      } else {
        Button("清空", systemImage: "xmark.circle.fill") {
          input = ""
          focus = true
        }.buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
        Button("继续", systemImage: "arrow.right") { submit() }.labelStyle(.iconOnly).buttonStyle(
          .glassProminent
        ).controlSize(.large).accessibilityIdentifier("addDownload")
      }
    }
    .padding(8).frame(minHeight: 54)
    .glassEffect(.regular, in: .capsule)
    .overlay {
      Capsule().stroke(
        focus ? Color.accentColor.opacity(0.65) : Color.secondary.opacity(0.18),
        lineWidth: focus ? 1.5 : 0.7)
    }
    .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: focus)
    .contentShape(Capsule()).onTapGesture { focus = true }
  }
}

struct EntryArtwork: View {
  let entry: Entry
  var body: some View {
    Rectangle().fill(.quaternary).aspectRatio(16 / 9, contentMode: .fit)
      .overlay {
        if let id = entry.link?.videoID,
          let url = URL(string: "https://i.ytimg.com/vi/" + id + "/mqdefault.jpg")
        {
          AsyncImage(url: url) { phase in
            if let image = phase.image { image.resizable().scaledToFill() } else { fallback }
          }
        } else {
          fallback
        }
      }.clipShape(RoundedRectangle(cornerRadius: 12))
  }
  var fallback: some View {
    ZStack {
      LinearGradient(
        colors: [.blue.opacity(0.12), .indigo.opacity(0.18)], startPoint: .topLeading,
        endPoint: .bottomTrailing)
      Image(systemName: "play.rectangle.fill").font(.title2).foregroundStyle(.secondary)
    }
  }
}
