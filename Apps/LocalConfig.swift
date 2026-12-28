import CryptoKit
import Darwin
import Foundation

struct LocalConfig: Sendable {
  let folder: URL

  static let shared: Self = {
    #if DEBUG
      let env = ProcessInfo.processInfo.environment
      if NSClassFromString("XCTestCase") != nil || env["OV_UI_TEST"] != nil
        || env["XCTestConfigurationFilePath"] != nil
      {
        let id = env["OV_UI_TEST"].flatMap(UUID.init(uuidString:)) ?? UUID()
        return Self(folder: URL.temporaryDirectory.appendingPathComponent(id.uuidString + "-Auth"))
      }
    #endif
    #if os(macOS)
      let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
    #else
      let root = URL.applicationSupportDirectory
    #endif
    return Self(folder: root.appendingPathComponent("omnivideo", isDirectory: true))
  }()

  private func file(_ key: String) -> String {
    if key == "cookiecloud.json" || key == "network.json" || key == "destinations.json" {
      return key
    }
    let prefix = key.hasPrefix("site/") ? "site-" : "proxy-"
    return prefix + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
      + ".txt"
  }

  private func directory(create: Bool) throws -> Int32 {
    if create {
      try FileManager.default.createDirectory(
        at: folder.deletingLastPathComponent(),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      guard mkdir(folder.path, 0o700) == 0 || errno == EEXIST else {
        throw Problem("无法创建本机认证配置目录。")
      }
    }
    let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    if fd < 0 && errno == ENOENT && !create { return -1 }
    var info = stat()
    guard fd >= 0, fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
      if fd >= 0 { close(fd) }
      throw Problem("请确认认证目录归当前用户所有，权限为 700，且不是符号链接。")
    }
    return fd
  }

  func value(_ key: String) throws -> String? {
    let dir = try directory(create: false)
    guard dir >= 0 else { return nil }
    defer { close(dir) }
    let fd = openat(dir, file(key), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    if fd < 0 && errno == ENOENT { return nil }
    guard fd >= 0 else { throw Problem("无法打开本机认证配置。") }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
      info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
      info.st_size <= 8_388_608
    else { throw Problem("请检查认证文件类型、大小和权限（600）。") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    guard let data = try handle.read(upToCount: 8_388_609), data.count <= 8_388_608,
      let text = String(data: data, encoding: .utf8)
    else {
      throw Problem("认证文件为空或格式错误，请重新保存。")
    }
    return text
  }

  func read(_ key: String) throws -> String {
    guard let result = try value(key) else { throw Problem("找不到本机认证文件，请重新配置。") }
    return result
  }

  func save(_ value: String?, as key: String) throws {
    let dir = try directory(create: value != nil)
    guard dir >= 0 else { return }
    defer { close(dir) }
    let name = file(key)
    guard let value else {
      guard unlinkat(dir, name, 0) == 0 || errno == ENOENT else {
        throw Problem("无法移除认证文件。")
      }
      return
    }
    guard !value.isEmpty, value.utf8.count <= 8_388_608 else { throw Problem("认证配置大小无效。") }
    // Create privately before writing. Rename within the open directory so readers never see a partial file.
    let temp = "." + UUID().uuidString
    let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw Problem("无法创建本机认证文件。") }
    defer {
      close(fd)
      unlinkat(dir, temp, 0)
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    try handle.write(contentsOf: Data(value.utf8))
    try handle.synchronize()
    #if os(iOS)
      var temporary = folder.appendingPathComponent(temp)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try temporary.setResourceValues(values)
      try FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: temporary.path)
    #endif
    guard renameat(dir, temp, dir, name) == 0 else { throw Problem("无法更新本机认证文件。") }
  }
}
