import UIKit
import UniformTypeIdentifiers

final class ShareController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    let ctx = extensionContext!
    guard let p = (ctx.inputItems.first as? NSExtensionItem)?.attachments?.first,
      let dir = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.com.bevelic.omnivideo")
    else {
      ctx.cancelRequest(withError: CocoaError(.fileWriteNoPermission))
      return
    }
    p.loadItem(forTypeIdentifier: UTType.url.identifier) { value, error in
      do {
        guard let url = value as? URL, ["http", "https"].contains(url.scheme) else {
          throw error ?? URLError(.badURL)
        }
        try Data(url.absoluteString.utf8).write(
          to: dir.appendingPathComponent(UUID().uuidString + ".pending"), options: .atomic)
        DispatchQueue.main.async { ctx.completeRequest(returningItems: nil) }
      } catch { DispatchQueue.main.async { ctx.cancelRequest(withError: error) } }
    }
  }
}
