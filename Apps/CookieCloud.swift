import CommonCrypto
import CryptoKit
import Foundation

struct CookieCloud: Encodable, Equatable, Sendable {
  let server: String
  let uuid: String
  let password: String

  init(server: String, uuid: String, password: String) throws {
    guard let root = webURL(server), root.query == nil, root.fragment == nil,
      let host = root.host?.lowercased(), !host.isEmpty,
      root.scheme?.lowercased() == "https" || ["localhost", "127.0.0.1", "[::1]"].contains(host)
    else { throw Problem("请填写 HTTPS 服务地址，不含账号、查询参数或片段。本机服务可用 HTTP。") }
    let id = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...128).contains(id.utf8.count),
      id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }),
      !password.isEmpty, password.utf8.count <= 1024
    else { throw Problem("请检查 CookieCloud 的 UUID 和密码。") }
    self.server = root.absoluteString
    self.uuid = id
    self.password = password
  }
  private var endpoint: URL {
    URL(string: server)!.appendingPathComponent("get").appendingPathComponent(uuid)
  }

  static let configName = "cookiecloud.json"
  static func saved() throws -> Self {
    let value = try LocalConfig.shared.read(configName)
    guard let fields = try? JSONDecoder().decode([String: String].self, from: Data(value.utf8)),
      let server = fields["server"], let uuid = fields["uuid"], let password = fields["password"]
    else {
      throw Problem("CookieCloud 设置无法读取，请重新配置。")
    }
    return try Self(server: server, uuid: uuid, password: password)
  }
  func save() throws {
    try LocalConfig.shared.save(
      String(decoding: JSONEncoder().encode(self), as: UTF8.self), as: Self.configName)
  }

  final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  func pull(host: String, using access: Access) async throws -> String {
    let host = try Access.domain(host)
    let config = try access.configuration()
    config.timeoutIntervalForResource = 35
    config.httpShouldSetCookies = false
    let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    var request = URLRequest(
      url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    do {
      let (bytes, response) = try await session.bytes(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard status == 200 else {
        if status == 404 { throw Problem("CookieCloud 找不到记录（404），请核对地址和 UUID。") }
        if (300..<400).contains(status) {
          throw Problem("CookieCloud 地址发生跳转，请填写最终的 HTTPS 地址。")
        }
        throw Problem("CookieCloud 返回 HTTP \(status)，请检查服务设置。")
      }
      let limit = 6_291_456
      let tooLarge = Problem("CookieCloud 数据超过限制，请减少插件同步的站点。")
      guard response.expectedContentLength <= limit else { throw tooLarge }
      var body = Data()
      for try await byte in bytes {
        guard body.count < limit else { throw tooLarge }
        body.append(byte)
      }
      try Task.checkCancellation()
      return try decode(body, host: host)
    } catch let issue as Problem {
      throw issue
    } catch {
      try Task.checkCancellation()
      throw Problem("无法连接 CookieCloud，请检查地址、网络和服务证书。")
    }
  }

  private struct Payload: Decodable {
    let encrypted: String
    let cryptoType: String?
    enum CodingKeys: String, CodingKey {
      case encrypted
      case cryptoType = "crypto_type"
    }
  }

  func decode(_ data: Data, host: String) throws -> String {
    guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
      let sealed = Data(base64Encoded: payload.encrypted)
    else {
      throw Problem("CookieCloud 未返回有效的加密数据。")
    }
    let failure = Problem("无法解密 CookieCloud 数据，请检查 UUID、密码和加密格式。")
    // Both wire formats use the first 16 hexadecimal characters, not the raw digest.
    let digest = Insecure.MD5.hash(data: Data((endpoint.lastPathComponent + "-" + password).utf8))
    let passphrase = Data(digest.prefix(8).map { String(format: "%02x", $0) }.joined().utf8)
    let key: Data
    let iv: Data
    let ciphertext: Data
    switch payload.cryptoType ?? "legacy" {
    case "aes-128-cbc-fixed":
      key = passphrase
      iv = Data(repeating: 0, count: kCCBlockSizeAES128)
      ciphertext = sealed
    case "legacy", "":
      // CryptoJS passphrase format uses OpenSSL's salted key and IV derivation.
      guard sealed.count > 16, sealed.starts(with: Data("Salted__".utf8)) else { throw failure }
      let salt = sealed.subdata(in: 8..<16)
      var material = Data()
      var block = Data()
      while material.count < kCCKeySizeAES256 + kCCBlockSizeAES128 {
        block = Data(Insecure.MD5.hash(data: block + passphrase + salt))
        material.append(block)
      }
      key = material.prefix(kCCKeySizeAES256)
      iv = material.suffix(kCCBlockSizeAES128)
      ciphertext = sealed.dropFirst(16)
    default:
      throw Problem("不支持此 CookieCloud 加密格式，请检查插件设置。")
    }
    guard !ciphertext.isEmpty, ciphertext.count % kCCBlockSizeAES128 == 0 else { throw failure }
    let capacity = ciphertext.count + kCCBlockSizeAES128
    var plaintext = Data(count: capacity)
    var written = 0
    let result = plaintext.withUnsafeMutableBytes { output in
      ciphertext.withUnsafeBytes { input in
        key.withUnsafeBytes { keyBytes in
          iv.withUnsafeBytes { ivBytes in
            CCCrypt(
              CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
              CCOptions(kCCOptionPKCS7Padding), keyBytes.baseAddress, key.count,
              ivBytes.baseAddress, input.baseAddress, ciphertext.count, output.baseAddress,
              capacity, &written)
          }
        }
      }
    }
    guard result == kCCSuccess else { throw failure }
    plaintext.count = written
    return try CookieImport.json(plaintext, host: host, cloud: true)
  }
}
