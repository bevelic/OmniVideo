#if os(macOS)
  import Carbon
  import AppKit

  @MainActor
  final class HotKey {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    static let shared = HotKey()
    private weak var store: Store?
    private init() {}

    func configure(_ enabled: Bool, store: Store) throws {
      self.store = store
      if let key {
        UnregisterEventHotKey(key)
        self.key = nil
      }
      guard enabled else { return }
      if handler == nil {
        var spec = EventTypeSpec(
          eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(
          GetApplicationEventTarget(),
          { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var keyID = EventHotKeyID()
            let r = GetEventParameter(
              event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
              nil, MemoryLayout<EventHotKeyID>.size, nil, &keyID)
            guard r == noErr, keyID.signature == 0x4f56_4944 else {
              return OSStatus(eventNotHandledErr)
            }
            Task { @MainActor in HotKey.shared.enqueue() }
            return noErr
          }, 1, &spec, nil, &handler)
        guard result == noErr else { throw Problem("注册快捷键失败（\(result)）") }
      }
      let status = RegisterEventHotKey(
        UInt32(kVK_ANSI_D), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x4f56_4944, id: 1),
        GetApplicationEventTarget(), 0, &key)
      guard status == noErr else { throw Problem("⌘⇧D 不可用，请检查快捷键冲突（\(status)）。") }
    }
    func enqueue() {
      guard let store else { return }
      guard let text = NSPasteboard.general.string(forType: .string), let url = webURL(text),
        !text.contains("\n")
      else {
        store.issue = "剪贴板里没有单个有效的媒体地址。"
        return
      }
      if url.requiresExtractor {
        store.shortcutURL = url
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
      } else {
        store.add([store.library.link(url)])
      }
    }
  }
#endif
