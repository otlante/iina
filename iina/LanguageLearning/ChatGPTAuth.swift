//
//  ChatGPTAuth.swift
//  iina
//
//  "Sign in with ChatGPT" for open-source apps (official OpenAI SIWC OSS flow).
//  Docs: https://developers.openai.com/siwc/token-sharing-open-source
//

import Cocoa
import CryptoKit
import Network
import Security

struct ChatGPTAuthData: Codable {
  var clientID: String
  var hostID: String
  var accessToken: String
  var refreshToken: String?
  var idToken: String?
  var tokenType: String?
  var scopes: [String]
  var email: String?
  var subject: String?
  var savedAt: Date
  var expiresAt: Date?

  var isExpired: Bool {
    if let expiresAt = expiresAt {
      return expiresAt <= Date().addingTimeInterval(60)
    }
    guard let exp = ChatGPTAuthManager.jwtExpiry(accessToken) else { return false }
    return exp <= Date().addingTimeInterval(60)
  }
}

final class ChatGPTAuthManager {

  static let shared = ChatGPTAuthManager()

  // Official Sign in with ChatGPT (open-source flow) constants.
  static let dynamicClientID = "dynamic_agent_client"
  static let agentName = "IINA"
  static let authorizeEndpoint = "https://auth.openai.com/api/accounts/authorize"
  static let tokenEndpoint = "https://auth.openai.com/api/accounts/oauth/token"
  static let revokeEndpoint = "https://auth.openai.com/api/accounts/oauth/revoke"
  static let jwksURL = "https://auth.openai.com/.well-known/jwks.json"
  static let issuer = "https://auth.openai.com"
  static let resource = "https://api.openai.com/v1"
  static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
  static let callbackPath = "/auth/callback"
  static let planScope = "chatgpt.tokens.use.direct"
  static let preferredCallbackPorts: [UInt16] = [1455, 1456, 1457, 1458, 1459]

  private let authFileURL: URL
  private(set) var auth: ChatGPTAuthData?

  // Pending login state
  private var loginListener: NWListener?
  private var loginAttemptID: UUID?
  private var loginCompletion: ((Result<Void, Error>) -> Void)?
  private var loginTimeout: DispatchWorkItem?
  private var pendingState: String?
  private var pendingNonce: String?
  private var pendingVerifier: String?
  private var pendingRedirectURI: String?
  private var pendingIssuedClientID: String?

  // Token refresh coalescing
  private var isRefreshing = false
  private var refreshCallbacks: [(Result<ChatGPTAuthData, Error>) -> Void] = []

  private init() {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    let dir = support
      .appendingPathComponent("com.colliderli.iina", isDirectory: true)
      .appendingPathComponent("LanguageLearning", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
    authFileURL = dir.appendingPathComponent("chatgpt_auth.json")
    load()
  }

  // MARK: - State & persisted registration info

  /// Stable opaque host identifier for this installation: urn:uuid:<UUIDv4>.
  var hostID: String {
    let key = "ll.siwcHostID"
    if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
      return existing
    }
    let value = "urn:uuid:" + UUID().uuidString.lowercased()
    UserDefaults.standard.set(value, forKey: key)
    return value
  }

  private var savedClientID: String? {
    get { UserDefaults.standard.string(forKey: "ll.siwcClientID") }
    set { UserDefaults.standard.set(newValue, forKey: "ll.siwcClientID") }
  }

  private var savedEmail: String? {
    get { UserDefaults.standard.string(forKey: "ll.siwcEmail") }
    set { UserDefaults.standard.set(newValue, forKey: "ll.siwcEmail") }
  }

  var isSignedIn: Bool {
    guard let auth = auth, !auth.accessToken.isEmpty else { return false }
    return true
  }

  var hasPlanScope: Bool {
    guard let auth = auth else { return false }
    return auth.scopes.contains(ChatGPTAuthManager.planScope)
  }

  var accountEmail: String? {
    auth?.email ?? savedEmail
  }

  var statusText: String {
    guard auth != nil else { return "Вход в ChatGPT не выполнен" }
    let who = accountEmail.map { "Выполнен вход: \($0)" } ?? "Вход в ChatGPT выполнен"
    return hasPlanScope ? who : "\(who) · нет разрешения на использование тарифа ChatGPT"
  }

  // MARK: - Persistence

  private func load() {
    guard let data = try? Data(contentsOf: authFileURL) else { return }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    if let decoded = try? decoder.decode(ChatGPTAuthData.self, from: data) {
      auth = decoded
      savedClientID = decoded.clientID
      if let email = decoded.email { savedEmail = email }
    }
  }

  private func save(_ value: ChatGPTAuthData?) {
    auth = value
    guard let value = value else {
      try? FileManager.default.removeItem(at: authFileURL)
      return
    }
    savedClientID = value.clientID
    if let email = value.email { savedEmail = email }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    do {
      try FileManager.default.setAttributes([.posixPermissions: 0o700],
                                            ofItemAtPath: authFileURL.deletingLastPathComponent().path)
      let data = try encoder.encode(value)
      try data.write(to: authFileURL, options: .atomic)
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: authFileURL.path)
    } catch {
      Logger.log("ChatGPT auth: failed to save credentials: \(error)", level: .error)
    }
  }

  // MARK: - JWT / ID token validation

  static func jwtPayload(_ token: String) -> [String: Any]? {
    let parts = token.split(separator: ".")
    guard parts.count >= 2, let data = base64URLDecode(String(parts[1])),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return nil
    }
    return object
  }

  static func jwtHeader(_ token: String) -> [String: Any]? {
    let parts = token.split(separator: ".")
    guard parts.count >= 3, let data = base64URLDecode(String(parts[0])),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return nil
    }
    return object
  }

  static func jwtExpiry(_ token: String) -> Date? {
    guard let payload = jwtPayload(token), let exp = (payload["exp"] as? NSNumber)?.doubleValue else { return nil }
    return Date(timeIntervalSince1970: exp)
  }

  private static func base64URLDecode(_ input: String) -> Data? {
    var base64 = input.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while base64.count % 4 != 0 { base64 += "=" }
    return Data(base64Encoded: base64)
  }

  /// Validates an ID token according to the SIWC OSS flow: RS256 signature via the published JWKS,
  /// issuer, audience (issued client ID), expiration and (for authorization-code exchange) nonce.
  private static func validateIDToken(_ idToken: String, expectedClientID: String, expectedNonce: String?) -> (valid: Bool, error: String?, email: String?, subject: String?) {
    let parts = idToken.split(separator: ".")
    guard parts.count == 3 else { return (false, "некорректный формат ID token", nil, nil) }
    guard let header = ChatGPTAuthManager.jwtHeader(idToken),
          let algorithm = header["alg"] as? String, algorithm == "RS256",
          let kid = header["kid"] as? String else {
      return (false, "неподдерживаемый ID token", nil, nil)
    }
    guard let payload = ChatGPTAuthManager.jwtPayload(idToken) else {
      return (false, "не удалось прочитать ID token", nil, nil)
    }
    guard let iss = payload["iss"] as? String, iss == ChatGPTAuthManager.issuer else {
      return (false, "неверный issuer ID token", nil, nil)
    }
    // Audience must match the issued client ID.
    var audienceMatches = false
    if let aud = payload["aud"] as? String {
      audienceMatches = (aud == expectedClientID)
    } else if let auds = payload["aud"] as? [String] {
      audienceMatches = auds.contains(expectedClientID)
    }
    guard audienceMatches else { return (false, "audience ID token не совпадает с client_id", nil, nil) }
    if let exp = (payload["exp"] as? NSNumber)?.doubleValue {
      guard Date(timeIntervalSince1970: exp) > Date() else { return (false, "срок действия ID token истёк", nil, nil) }
    } else {
      return (false, "в ID token нет срока действия", nil, nil)
    }
    if let expectedNonce = expectedNonce {
      guard let nonce = payload["nonce"] as? String, nonce == expectedNonce else {
        return (false, "nonce ID token не совпадает", nil, nil)
      }
    }

    // Signature verification against OpenAI's JWKS.
    let semaphore = DispatchSemaphore(value: 0)
    var jwksData: Data?
    CurlHTTP.request(url: ChatGPTAuthManager.jwksURL, timeout: 15) { status, data in
      if (200..<300).contains(status) { jwksData = data }
      semaphore.signal()
    }
    semaphore.wait()
    guard let data = jwksData,
          let jwks = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let keys = jwks["keys"] as? [[String: Any]],
          let jwk = keys.first(where: { ($0["kid"] as? String) == kid && ($0["kty"] as? String) == "RSA" }),
          let nString = jwk["n"] as? String, let nData = ChatGPTAuthManager.base64URLDecode(nString),
          let eString = jwk["e"] as? String, let eData = ChatGPTAuthManager.base64URLDecode(eString),
          let publicKey = ChatGPTAuthManager.rsaPublicKey(modulus: nData, exponent: eData),
          let signature = ChatGPTAuthManager.base64URLDecode(String(parts[2])) else {
      return (false, "не удалось проверить подпись ID token", nil, nil)
    }
    let signedData = Data("\(parts[0]).\(parts[1])".utf8)
    let verified = SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256,
                                         signedData as CFData, signature as CFData, nil)
    guard verified else { return (false, "подпись ID token недействительна", nil, nil) }

    let email = payload["email"] as? String
    let subject = payload["sub"] as? String
    return (true, nil, email, subject)
  }

  private static func rsaPublicKey(modulus: Data, exponent: Data) -> SecKey? {
    func derLength(_ length: Int) -> Data {
      if length < 128 { return Data([UInt8(length)]) }
      var value = length
      var bytes: [UInt8] = []
      while value > 0 {
        bytes.insert(UInt8(value & 0xff), at: 0)
        value >>= 8
      }
      return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
    func tlv(_ tag: UInt8, _ content: Data) -> Data {
      Data([tag]) + derLength(content.count) + content
    }
    func integer(_ bytes: Data) -> Data {
      var value = [UInt8](bytes)
      while value.count > 1 && value[0] == 0 { value.removeFirst() }
      if let first = value.first, first & 0x80 != 0 { value.insert(0, at: 0) }
      return tlv(0x02, Data(value))
    }
    let pkcs1 = tlv(0x30, integer(modulus) + integer(exponent))
    let algorithmIdentifier = Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00])
    let bitString = tlv(0x03, Data([0x00]) + pkcs1)
    let spki = tlv(0x30, algorithmIdentifier + bitString)
    var error: Unmanaged<CFError>?
    let attributes: [CFString: Any] = [
      kSecAttrKeyType: kSecAttrKeyTypeRSA,
      kSecAttrKeyClass: kSecAttrKeyClassPublic
    ]
    return SecKeyCreateWithData(spki as CFData, attributes as CFDictionary, &error)
  }

  // MARK: - Token usage / refresh

  /// Returns a valid access token, refreshing it near expiry. Completion is on the main queue.
  func withValidAccessToken(completion: @escaping (Result<ChatGPTAuthData, Error>) -> Void) {
    guard let auth = auth else {
      completion(.failure(TranslationError.invalidConfiguration("Войдите через аккаунт ChatGPT в настройках перевода")))
      return
    }
    guard auth.scopes.contains(ChatGPTAuthManager.planScope) else {
      completion(.failure(TranslationError.invalidConfiguration("Вход выполнен, но нет разрешения использовать тариф ChatGPT. Войдите снова и разрешите использование тарифа.")))
      return
    }
    if !auth.accessToken.isEmpty, !auth.isExpired {
      completion(.success(auth))
      return
    }
    refresh(completion: completion)
  }

  private func refresh(completion: @escaping (Result<ChatGPTAuthData, Error>) -> Void) {
    if isRefreshing {
      refreshCallbacks.append(completion)
      return
    }
    guard let current = auth, let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
      completion(.failure(TranslationError.invalidConfiguration("Сессия ChatGPT истекла. Войдите заново в настройках перевода.")))
      return
    }
    isRefreshing = true
    refreshCallbacks.append(completion)

    let body = ChatGPTAuthManager.formURLEncoded([
      "grant_type": "refresh_token",
      "client_id": current.clientID,
      "refresh_token": refreshToken,
      "resource": ChatGPTAuthManager.resource
    ])
    CurlHTTP.request(url: ChatGPTAuthManager.tokenEndpoint, method: "POST",
                     headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
                     body: body.data(using: .utf8), timeout: 30) { [weak self] status, data in
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      let newIDToken = json?["id_token"] as? String
      let validation = newIDToken.map {
        Self.validateIDToken($0, expectedClientID: current.clientID, expectedNonce: nil)
      }
      DispatchQueue.main.async {
        guard let self = self, self.auth?.accessToken == current.accessToken else { return }
        guard (200..<300).contains(status),
              let json,
              let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
          var code = ""
          var description = "HTTP \(status)"
          if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            code = (json["error"] as? String) ?? ""
            if let desc = json["error_description"] as? String { description = desc }
            else if let detail = json["detail"] as? String { description = detail }
          }
          let unusableCodes: Set<String> = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"]
          if unusableCodes.contains(code) || status == 401 || status == 400 {
            // Refresh token is no longer usable: keep the registration/client ID, clear tokens.
            self.saveUserDefaultsOnly(clientID: current.clientID, email: current.email)
            self.save(nil)
            self.finishRefresh(.failure(TranslationError.invalidConfiguration("Сессия ChatGPT истекла. Войдите заново в настройках перевода.")))
          } else {
            self.finishRefresh(.failure(TranslationError.network("Не удалось обновить токен ChatGPT: \(description)")))
          }
          return
        }
        var email = current.email
        var subject = current.subject
        if let validation {
          if !validation.valid || (current.subject != nil && validation.subject != current.subject) {
            self.finishRefresh(.failure(TranslationError.invalidResponse("Не удалось проверить обновлённый ID token: \(validation.error ?? "ошибка")")))
            return
          }
          email = validation.email ?? email
          subject = validation.subject ?? subject
        }
        let scopes = ChatGPTAuthManager.parseScopes(json["scope"] as? String) ?? current.scopes
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        let updated = ChatGPTAuthData(clientID: current.clientID,
                                      hostID: current.hostID,
                                      accessToken: accessToken,
                                      refreshToken: json["refresh_token"] as? String ?? current.refreshToken,
                                      idToken: newIDToken ?? current.idToken,
                                      tokenType: json["token_type"] as? String ?? current.tokenType,
                                      scopes: scopes,
                                      email: email,
                                      subject: subject,
                                      savedAt: Date(),
                                      expiresAt: Date().addingTimeInterval(expiresIn))
        self.save(updated)
        self.finishRefresh(.success(updated))
      }
    }
  }

  private func finishRefresh(_ result: Result<ChatGPTAuthData, Error>) {
    isRefreshing = false
    let callbacks = refreshCallbacks
    refreshCallbacks.removeAll()
    callbacks.forEach { $0(result) }
  }

  // MARK: - Sign out

  func signOut(completion: ((Bool) -> Void)? = nil) {
    let current = auth
    save(nil)
    if loginAttemptID != nil {
      finishBrowserLogin(.failure(TranslationError.network("Вход отменён")))
    }
    if isRefreshing {
      finishRefresh(.failure(TranslationError.network("Выполнен выход из аккаунта ChatGPT")))
    }
    guard let current, let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
      completion?(true)
      return
    }
    let body = ChatGPTAuthManager.formURLEncoded([
      "token": refreshToken,
      "token_type_hint": "refresh_token",
      "client_id": current.clientID
    ])
    CurlHTTP.request(url: ChatGPTAuthManager.revokeEndpoint, method: "POST",
                     headers: ["Content-Type": "application/x-www-form-urlencoded"],
                     body: body.data(using: .utf8), timeout: 20) { status, _ in
      DispatchQueue.main.async {
        completion?((200..<300).contains(status))
      }
    }
  }

  private func saveUserDefaultsOnly(clientID: String?, email: String?) {
    if let clientID = clientID { savedClientID = clientID }
    if let email = email { savedEmail = email }
  }

  // MARK: - Browser OAuth login (Sign in with ChatGPT, OSS flow)

  func signInWithBrowser(completion: @escaping (Result<Void, Error>) -> Void) {
    if loginCompletion != nil {
      finishBrowserLogin(.failure(TranslationError.network("Предыдущая попытка входа отменена")))
    }
    guard let state = Self.randomURLSafeString(byteCount: 32),
          let nonce = Self.randomURLSafeString(byteCount: 32),
          let verifier = Self.randomURLSafeString(byteCount: 48) else {
      completion(.failure(TranslationError.network("Не удалось подготовить безопасный вход")))
      return
    }
    let attemptID = UUID()
    loginAttemptID = attemptID
    loginCompletion = completion
    pendingState = state
    pendingNonce = nonce
    pendingVerifier = verifier
    pendingRedirectURI = nil
    pendingIssuedClientID = savedClientID

    let timeout = DispatchWorkItem { [weak self] in
      guard let self = self, self.loginAttemptID == attemptID else { return }
      self.finishBrowserLogin(.failure(TranslationError.network("Время ожидания входа истекло. Попробуйте ещё раз.")))
    }
    loginTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: timeout)
    startListener(ports: ChatGPTAuthManager.preferredCallbackPorts, index: 0, attemptID: attemptID)
  }

  private func startListener(ports: [UInt16], index: Int, attemptID: UUID) {
    guard loginAttemptID == attemptID else { return }
    guard index <= ports.count else {
      finishBrowserLogin(.failure(TranslationError.network("Не удалось открыть локальный порт для входа")))
      return
    }
    let port: NWEndpoint.Port
    if index < ports.count, let preferred = NWEndpoint.Port(rawValue: ports[index]) {
      port = preferred
    } else {
      port = .any
    }
    let listener: NWListener
    do {
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
      listener = try NWListener(using: parameters)
    } catch {
      startListener(ports: ports, index: index + 1, attemptID: attemptID)
      return
    }
    loginListener = listener
    listener.newConnectionHandler = { [weak self] connection in
      guard let self = self, self.loginAttemptID == attemptID else {
        connection.cancel()
        return
      }
      self.handleCallbackConnection(connection, attemptID: attemptID)
    }
    listener.stateUpdateHandler = { [weak self, weak listener] state in
      guard let self, let listener, self.loginAttemptID == attemptID else { return }
      switch state {
      case .ready:
        let boundPort = listener.port?.rawValue ?? port.rawValue
        self.beginAuthorization(port: boundPort, attemptID: attemptID)
      case .failed:
        listener.cancel()
        if self.loginListener === listener { self.loginListener = nil }
        if index < ports.count {
          self.startListener(ports: ports, index: index + 1, attemptID: attemptID)
        } else {
          self.finishBrowserLogin(.failure(TranslationError.network("Не удалось запустить локальный сервер для входа. Проверьте порты 1455–1459.")))
        }
      default:
        break
      }
    }
    listener.start(queue: .main)
  }

  private func beginAuthorization(port: UInt16, attemptID: UUID) {
    guard loginAttemptID == attemptID,
          let state = pendingState, let nonce = pendingNonce, let verifier = pendingVerifier else { return }
    let redirectURI = "http://127.0.0.1:\(port)\(ChatGPTAuthManager.callbackPath)"
    pendingRedirectURI = redirectURI

    var items: [URLQueryItem] = []
    let existingClientID = pendingIssuedClientID
    if let existingClientID = existingClientID {
      items.append(URLQueryItem(name: "client_id", value: existingClientID))
      if let idToken = auth?.idToken, !idToken.isEmpty {
        items.append(URLQueryItem(name: "id_token_hint", value: idToken))
      }
      if let email = auth?.email ?? savedEmail, !email.isEmpty {
        items.append(URLQueryItem(name: "login_hint", value: email))
      }
    } else {
      items.append(URLQueryItem(name: "client_id", value: ChatGPTAuthManager.dynamicClientID))
      items.append(URLQueryItem(name: "agent_name_hint", value: ChatGPTAuthManager.agentName))
    }
    items.append(contentsOf: [
      URLQueryItem(name: "ext_agent_host_id", value: hostID),
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "redirect_uri", value: redirectURI),
      URLQueryItem(name: "scope", value: ChatGPTAuthManager.scope),
      URLQueryItem(name: "resource", value: ChatGPTAuthManager.resource),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "nonce", value: nonce),
      URLQueryItem(name: "code_challenge", value: ChatGPTAuthManager.codeChallenge(for: verifier)),
      URLQueryItem(name: "code_challenge_method", value: "S256")
    ])
    var components = URLComponents(string: ChatGPTAuthManager.authorizeEndpoint)
    components?.queryItems = items
    guard let url = components?.url else {
      finishBrowserLogin(.failure(TranslationError.invalidConfiguration("Не удалось сформировать ссылку для входа")))
      return
    }
    if !NSWorkspace.shared.open(url) {
      finishBrowserLogin(.failure(TranslationError.network("Не удалось открыть браузер для входа")))
    }
  }

  private func handleCallbackConnection(_ connection: NWConnection, attemptID: UUID) {
    connection.start(queue: .main)
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { connection.cancel() }
    readCallbackRequest(connection, attemptID: attemptID, received: Data())
  }

  private func readCallbackRequest(_ connection: NWConnection, attemptID: UUID, received: Data) {
    let limit = 32 * 1024
    connection.receive(minimumIncompleteLength: 1, maximumLength: limit - received.count) { [weak self] data, _, complete, error in
      guard let self = self, self.loginAttemptID == attemptID else {
        connection.cancel()
        return
      }
      guard error == nil, let data else {
        connection.cancel()
        return
      }
      let requestData = received + data
      guard requestData.range(of: Data("\r\n\r\n".utf8)) != nil else {
        if !complete && requestData.count < limit {
          self.readCallbackRequest(connection, attemptID: attemptID, received: requestData)
        } else {
          connection.cancel()
        }
        return
      }
      let request = String(decoding: requestData, as: UTF8.self)
      let firstLine = request.components(separatedBy: "\r\n").first ?? ""
      let parts = firstLine.split(separator: " ")
      let path = parts.count >= 2 ? String(parts[1]) : ""
      guard parts.first == "GET",
            let components = URLComponents(string: "http://127.0.0.1" + path),
            components.path == ChatGPTAuthManager.callbackPath else {
        self.sendHTTPResponse(connection, status: "404 Not Found", body: self.callbackHTML(message: "Not found"))
        return
      }
      var items: [String: String] = [:]
      for item in components.queryItems ?? [] {
        if let value = item.value { items[item.name] = value }
      }
      guard let returnedState = items["state"], returnedState == self.pendingState else {
        self.sendHTTPResponse(connection, status: "400 Bad Request", body: self.callbackHTML(message: "Запрос не соответствует попытке входа в IINA."))
        return
      }
      self.pendingState = nil
      if let error = items["error"], !error.isEmpty {
        let description = items["error_description"] ?? error
        self.sendHTTPResponse(connection, status: "200 OK", body: self.callbackHTML(message: "Вход не выполнен. Подробности доступны в IINA."))
        self.finishBrowserLogin(.failure(TranslationError.network("Вход отклонён: \(description)")))
        return
      }
      guard let code = items["code"], !code.isEmpty else {
        self.sendHTTPResponse(connection, status: "200 OK", body: self.callbackHTML(message: "Вход не вернул код авторизации. Попробуйте ещё раз из IINA."))
        self.finishBrowserLogin(.failure(TranslationError.invalidResponse("Вход не вернул код авторизации")))
        return
      }

      // Resolve issued client ID.
      let callbackClientID = items["client_id"]
      let issuedClientID: String
      if let existing = self.pendingIssuedClientID, !existing.isEmpty {
        if let callbackClientID = callbackClientID, !callbackClientID.isEmpty, callbackClientID != existing {
          self.sendHTTPResponse(connection, status: "200 OK", body: self.callbackHTML(message: "Ошибка: сервер вернул другой client_id. Вход отклонён."))
          self.finishBrowserLogin(.failure(TranslationError.invalidResponse("Сервер вернул неожиданный client_id")))
          return
        }
        issuedClientID = existing
      } else {
        guard let newClientID = callbackClientID, !newClientID.isEmpty, newClientID != ChatGPTAuthManager.dynamicClientID else {
          self.sendHTTPResponse(connection, status: "200 OK", body: self.callbackHTML(message: "Регистрация приложения не завершена: сервер не выдал client_id."))
          self.finishBrowserLogin(.failure(TranslationError.invalidResponse("Сервер не выдал client_id при регистрации")))
          return
        }
        issuedClientID = newClientID
      }

      self.sendHTTPResponse(connection, status: "200 OK", body: self.callbackHTML(message: "Запрос получен. Вернитесь в IINA, чтобы проверить результат входа."))
      self.exchangeCodeForTokens(code: code, issuedClientID: issuedClientID, attemptID: attemptID)
    }
  }

  private func sendHTTPResponse(_ connection: NWConnection, status: String, body: String) {
    let bodyData = Data(body.utf8)
    let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
    var response = Data(header.utf8)
    response.append(bodyData)
    connection.send(content: response, completion: .contentProcessed { _ in
      connection.cancel()
    })
  }

  private func callbackHTML(message: String) -> String {
    """
    <!doctype html><html lang="ru"><head><meta charset="utf-8"><title>IINA — вход в ChatGPT</title>
    <style>body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;background:#111;color:#eee;display:flex;align-items:center;justify-content:center;height:100vh;margin:0}div{max-width:520px;text-align:center;font-size:18px;line-height:1.5;padding:24px}</style>
    </head><body><div>\(message)</div></body></html>
    """
  }

  private func exchangeCodeForTokens(code: String, issuedClientID: String, attemptID: UUID) {
    guard let verifier = pendingVerifier, let redirectURI = pendingRedirectURI, let nonce = pendingNonce else {
      finishBrowserLogin(.failure(TranslationError.invalidResponse("Данные входа потеряны, попробуйте снова")))
      return
    }
    let body = ChatGPTAuthManager.formURLEncoded([
      "grant_type": "authorization_code",
      "client_id": issuedClientID,
      "code": code,
      "code_verifier": verifier,
      "redirect_uri": redirectURI,
      "resource": ChatGPTAuthManager.resource
    ])
    CurlHTTP.request(url: ChatGPTAuthManager.tokenEndpoint, method: "POST",
                     headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
                     body: body.data(using: .utf8), timeout: 30) { [weak self] status, data in
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      let idToken = json?["id_token"] as? String
      let validation = idToken.map {
        Self.validateIDToken($0, expectedClientID: issuedClientID, expectedNonce: nonce)
      }
      DispatchQueue.main.async {
        guard let self, self.loginAttemptID == attemptID else { return }
        guard (200..<300).contains(status),
              let json,
              let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
          var message = "HTTP \(status)"
          if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let desc = json["error_description"] as? String { message = desc }
            else if let err = json["error"] as? String { message = err }
            else if let detail = json["detail"] as? String { message = detail }
          }
          self.finishBrowserLogin(.failure(TranslationError.network("Не удалось получить токены ChatGPT: \(message)")))
          return
        }
        guard let idToken, let validation else {
          self.finishBrowserLogin(.failure(TranslationError.invalidResponse("Сервер не вернул ID token")))
          return
        }
        guard validation.valid else {
          self.finishBrowserLogin(.failure(TranslationError.invalidResponse("Проверка ID token не пройдена: \(validation.error ?? "ошибка")")))
          return
        }
        let scopes = ChatGPTAuthManager.parseScopes(json["scope"] as? String) ?? []
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        let record = ChatGPTAuthData(clientID: issuedClientID,
                                     hostID: self.hostID,
                                     accessToken: accessToken,
                                     refreshToken: json["refresh_token"] as? String,
                                     idToken: idToken,
                                     tokenType: json["token_type"] as? String,
                                     scopes: scopes,
                                     email: validation.email,
                                     subject: validation.subject,
                                     savedAt: Date(),
                                     expiresAt: Date().addingTimeInterval(expiresIn))
        if self.isRefreshing {
          self.finishRefresh(.failure(TranslationError.network("Сессия ChatGPT обновлена. Повторите перевод.")))
        }
        self.save(record)
        if !scopes.contains(ChatGPTAuthManager.planScope) {
          self.finishBrowserLogin(.failure(TranslationError.invalidConfiguration("Вход выполнен, но доступ к использованию тарифа ChatGPT не предоставлен. Повторите вход и разрешите использование тарифа.")))
        } else {
          self.finishBrowserLogin(.success(()))
        }
      }
    }
  }

  private func finishBrowserLogin(_ result: Result<Void, Error>) {
    loginTimeout?.cancel()
    loginTimeout = nil
    loginListener?.cancel()
    loginListener = nil
    loginAttemptID = nil
    pendingState = nil
    pendingNonce = nil
    pendingVerifier = nil
    pendingRedirectURI = nil
    pendingIssuedClientID = nil
    let completion = loginCompletion
    loginCompletion = nil
    completion?(result)
  }

  // MARK: - Helpers

  private static func parseScopes(_ raw: String?) -> [String]? {
    guard let raw = raw, !raw.isEmpty else { return nil }
    return raw.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
  }

  static func formURLEncoded(_ parameters: [String: String]) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return parameters.map { key, value in
      let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
      let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
      return "\(k)=\(v)"
    }.joined(separator: "&")
  }

  private static func randomURLSafeString(byteCount: Int) -> String? {
    var bytes = [UInt8](repeating: 0, count: byteCount)
    guard SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes) == errSecSuccess else { return nil }
    return Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private static func codeChallenge(for verifier: String) -> String {
    let digest = SHA256.hash(data: Data(verifier.utf8))
    return Data(digest).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}
