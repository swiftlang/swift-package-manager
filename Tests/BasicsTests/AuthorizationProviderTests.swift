//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2021-2023 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@testable import Basics
import _InternalTestSupport
import XCTest
#if canImport(Security)
import Security
#endif

final class AuthorizationProviderTests: XCTestCase {
    func testBasicAPIs() {
        let url = URL("http://\(UUID().uuidString)")
        let user = UUID().uuidString
        let password = UUID().uuidString

        let provider = TestProvider(map: [url: (user: user, password: password)])
        self.assertAuthentication(provider, for: url, expected: (user, password))
    }

    func testNetrc() async throws {
        try await testWithTemporaryDirectory { tmpPath in
            let netrcPath = tmpPath.appending(".netrc")

            let provider = try NetrcAuthorizationProvider(path: netrcPath, fileSystem: localFileSystem)

            let user = UUID().uuidString

            let url = URL("http://\(UUID().uuidString)")
            let password = UUID().uuidString

            let otherURL = URL("https://\(UUID().uuidString)")
            let otherPassword = UUID().uuidString

            // Add
            try await provider.addOrUpdate(for: url, user: user, password: password)
            try await provider.addOrUpdate(for: otherURL, user: user, password: otherPassword)

            self.assertAuthentication(provider, for: url, expected: (user, password))

            // Update - the new password is appended to the end of file
            let newPassword = UUID().uuidString
            try await provider.addOrUpdate(for: url, user: user, password: newPassword)

            // .netrc file now contains two entries for `url`: one with `password` and the other with `newPassword`.
            // `NetrcAuthorizationProvider` returns the last entry it finds.
            self.assertAuthentication(provider, for: url, expected: (user, newPassword))

            // Make sure the previous entry is still there
            XCTAssertNotNil(
                provider.machines.first(where: {
                    $0.name == url.host!.lowercased() && $0.login == user && $0.password == password
                })
            )

            self.assertAuthentication(provider, for: otherURL, expected: (user, otherPassword))
        }
    }

    func testProtocolHostPort() throws {
        #if !canImport(Security)
        try XCTSkipIf(true)
        #else
        do {
            let url = URL("http://localhost")
            let parsed = KeychainAuthorizationProvider.ProtocolHostPort(from: url)
            XCTAssertNotNil(parsed)
            XCTAssertEqual(parsed?.protocol, "http")
            XCTAssertEqual(parsed?.host, "localhost")
            XCTAssertNil(parsed?.port)
            XCTAssertEqual(parsed?.protocolCFString, kSecAttrProtocolHTTP)
            XCTAssertEqual(parsed?.description, "http://localhost")
        }

        do {
            let url = URL("http://localhost:8080")
            let parsed = KeychainAuthorizationProvider.ProtocolHostPort(from: url)
            XCTAssertNotNil(parsed)
            XCTAssertEqual(parsed?.protocol, "http")
            XCTAssertEqual(parsed?.host, "localhost")
            XCTAssertEqual(parsed?.port, 8080)
            XCTAssertEqual(parsed?.protocolCFString, kSecAttrProtocolHTTP)
            XCTAssertEqual(parsed?.description, "http://localhost:8080")
        }

        do {
            let url = URL("https://localhost")
            let parsed = KeychainAuthorizationProvider.ProtocolHostPort(from: url)
            XCTAssertNotNil(parsed)
            XCTAssertEqual(parsed?.protocol, "https")
            XCTAssertEqual(parsed?.host, "localhost")
            XCTAssertNil(parsed?.port)
            XCTAssertEqual(parsed?.protocolCFString, kSecAttrProtocolHTTPS)
            XCTAssertEqual(parsed?.description, "https://localhost")
        }

        do {
            let url = URL("https://localhost:8080")
            let parsed = KeychainAuthorizationProvider.ProtocolHostPort(from: url)
            XCTAssertNotNil(parsed)
            XCTAssertEqual(parsed?.protocol, "https")
            XCTAssertEqual(parsed?.host, "localhost")
            XCTAssertEqual(parsed?.port, 8080)
            XCTAssertEqual(parsed?.protocolCFString, kSecAttrProtocolHTTPS)
            XCTAssertEqual(parsed?.description, "https://localhost:8080")
        }

        do {
            let url = URL("https://:8080")
            let parsed = KeychainAuthorizationProvider.ProtocolHostPort(from: url)
            XCTAssertNil(parsed)
        }
        #endif
    }

    func testKeychain_protocol() throws {
        #if !canImport(Security) || !ENABLE_KEYCHAIN_TEST
        try XCTSkipIf(true)
        #else
        let provider = KeychainAuthorizationProvider(observabilityScope: ObservabilitySystem.NOOP)

        let user = UUID().uuidString

        let httpURL = URL("http://\(UUID().uuidString)")
        let httpPassword = UUID().uuidString

        let httpsURL = URL("https://\(UUID().uuidString)")
        let httpsPassword = UUID().uuidString

        // Add
        try await provider.addOrUpdate(for: httpURL, user: user, password: httpPassword)
        try await provider.addOrUpdate(for: httpsURL, user: user, password: httpsPassword)

        self.assertAuthentication(provider, for: httpURL, expected: (user, httpPassword))
        self.assertAuthentication(provider, for: httpsURL, expected: (user, httpsPassword))

        // Update
        let newHTTPPassword = UUID().uuidString
        try await provider.addOrUpdate(for: httpURL, user: user, password: newHTTPPassword)

        let newHTTPSPassword = UUID().uuidString
        try await provider.addOrUpdate(for: httpsURL, user: user, password: newHTTPSPassword)


        // Existing password is updated
        self.assertAuthentication(provider, for: httpURL, expected: (user, newHTTPPassword))
        self.assertAuthentication(provider, for: httpsURL, expected: (user, newHTTPSPassword))

        // Delete
        try await provider.remove(for: httpURL)
        XCTAssertNil(provider.authentication(for: httpURL))
        self.assertAuthentication(provider, for: httpsURL, expected: (user, newHTTPSPassword))

        try await provider.remove(for: httpsURL)
        XCTAssertNil(provider.authentication(for: httpsURL))
        #endif
    }

    func testKeychain_port() throws {
        #if !canImport(Security) || !ENABLE_KEYCHAIN_TEST
        try XCTSkipIf(true)
        #else
        let provider = KeychainAuthorizationProvider(observabilityScope: ObservabilitySystem.NOOP)

        let user = UUID().uuidString

        let noPortURL = URL("http://\(UUID().uuidString)")
        let noPortPassword = UUID().uuidString

        let portURL = URL("http://\(UUID().uuidString):8971")
        let portPassword = UUID().uuidString

        // Add
        try await provider.addOrUpdate(for: noPortURL, user: user, password: noPortPassword)
        try await provider.addOrUpdate(for: portURL, user: user, password: portPassword)

        self.assertAuthentication(provider, for: noPortURL, expected: (user, noPortPassword))
        self.assertAuthentication(provider, for: portURL, expected: (user, portPassword))

        // Update
        let newPortPassword = UUID().uuidString
        try await provider.addOrUpdate(for: portURL, user: user, password: newPortPassword)

        let newNoPortPassword = UUID().uuidString
        try await provider.addOrUpdate(for: noPortURL, user: user, password: newNoPortPassword)

        // Existing password is updated
        self.assertAuthentication(provider, for: portURL, expected: (user, newPortPassword))
        self.assertAuthentication(provider, for: noPortURL, expected: (user, newNoPortPassword))

        // Delete
        try await provider.remove(for: noPortURL)
        XCTAssertNil(provider.authentication(for: noPortURL))
        self.assertAuthentication(provider, for: portURL, expected: (user, newPortPassword))

        try await provider.remove(for: portURL)
        XCTAssertNil(provider.authentication(for: portURL))
        #endif
    }

    func testKeychain_doesNotTouchItemsSavedByOtherApplications() async throws {
        #if !canImport(Security) || !ENABLE_KEYCHAIN_TEST
        try XCTSkipIf(true)
        #else
        let provider = KeychainAuthorizationProvider(observabilityScope: ObservabilitySystem.NOOP)

        let host = UUID().uuidString
        let url = URL("https://\(host)")
        let query: [String: Any] = [
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrProtocol as String: kSecAttrProtocolHTTPS,
            kSecAttrServer as String: host,
        ]
        defer { SecItemDelete(query as CFDictionary) }

        // An internet password for the same server, saved by another application such as a browser.
        var other = query
        other[kSecAttrAccount as String] = "browser-user"
        other[kSecAttrPath as String] = "/login"
        other[kSecValueData as String] = Data("browser-password".utf8)
        XCTAssertEqual(SecItemAdd(other as CFDictionary, nil), errSecSuccess)

        func otherItemIsIntact() -> Bool {
            var q = query
            q[kSecAttrAccount as String] = "browser-user"
            q[kSecReturnData as String] = true
            var item: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
                return false
            }
            return String(decoding: data, as: UTF8.self) == "browser-password"
        }

        // Saving credentials creates a separate item instead of overwriting the other one.
        try await provider.addOrUpdate(for: url, user: "token", password: "registry-token")
        self.assertAuthentication(provider, for: url, expected: ("token", "registry-token"))
        XCTAssertTrue(otherItemIsIntact())

        // Updating changes only SwiftPM's item.
        try await provider.addOrUpdate(for: url, user: "token", password: "new-registry-token")
        self.assertAuthentication(provider, for: url, expected: ("token", "new-registry-token"))
        XCTAssertTrue(otherItemIsIntact())

        // Removing deletes only SwiftPM's item.
        try await provider.remove(for: url)
        XCTAssertTrue(otherItemIsIntact())
        #endif
    }

    func testKeychain_readsAndRemovesItemsSavedByOlderVersions() async throws {
        #if !canImport(Security) || !ENABLE_KEYCHAIN_TEST
        try XCTSkipIf(true)
        #else
        let provider = KeychainAuthorizationProvider(observabilityScope: ObservabilitySystem.NOOP)

        let host = UUID().uuidString
        let url = URL("https://\(host)")
        let query: [String: Any] = [
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrProtocol as String: kSecAttrProtocolHTTPS,
            kSecAttrServer as String: host,
        ]
        defer { SecItemDelete(query as CFDictionary) }

        // Older versions saved items without a label.
        var legacy = query
        legacy[kSecAttrAccount as String] = "legacy-user"
        legacy[kSecValueData as String] = Data("legacy-password".utf8)
        XCTAssertEqual(SecItemAdd(legacy as CFDictionary, nil), errSecSuccess)

        self.assertAuthentication(provider, for: url, expected: ("legacy-user", "legacy-password"))

        try await provider.remove(for: url)
        XCTAssertNil(provider.authentication(for: url))
        #endif
    }

    func testKeychain_logoutAfterLoginDoesNotResurrectOlderVersionItem() async throws {
        #if !canImport(Security) || !ENABLE_KEYCHAIN_TEST
        try XCTSkipIf(true)
        #else
        let provider = KeychainAuthorizationProvider(observabilityScope: ObservabilitySystem.NOOP)

        let host = UUID().uuidString
        let url = URL("https://\(host)")
        let query: [String: Any] = [
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrProtocol as String: kSecAttrProtocolHTTPS,
            kSecAttrServer as String: host,
        ]
        defer { SecItemDelete(query as CFDictionary) }

        // Older versions saved items without a label.
        var legacy = query
        legacy[kSecAttrAccount as String] = "token"
        legacy[kSecValueData as String] = Data("legacy-password".utf8)
        XCTAssertEqual(SecItemAdd(legacy as CFDictionary, nil), errSecSuccess)

        // login adopts the older item instead of leaving it behind next to a new one.
        try await provider.addOrUpdate(for: url, user: "token", password: "registry-token")
        self.assertAuthentication(provider, for: url, expected: ("token", "registry-token"))

        // logout must not fall back to the older credentials.
        try await provider.remove(for: url)
        XCTAssertNil(provider.authentication(for: url))
        var remaining: CFTypeRef?
        var q = query
        q[kSecReturnAttributes as String] = true
        XCTAssertEqual(SecItemCopyMatching(q as CFDictionary, &remaining), errSecItemNotFound)
        #endif
    }

    func testComposite() throws {
        let url = URL("http://\(UUID().uuidString)")
        let user = UUID().uuidString
        let passwordOne = UUID().uuidString
        let passwordTwo = UUID().uuidString

        let providerOne = TestProvider(map: [url: (user: user, password: passwordOne)])
        let providerTwo = TestProvider(map: [url: (user: user, password: passwordTwo)])

        do {
            // providerOne's password is returned first
            let provider = CompositeAuthorizationProvider(
                providerOne,
                providerTwo,
                observabilityScope: ObservabilitySystem.NOOP
            )
            self.assertAuthentication(provider, for: url, expected: (user, passwordOne))
        }

        do {
            // providerTwo's password is returned first
            let provider = CompositeAuthorizationProvider(
                providerTwo,
                providerOne,
                observabilityScope: ObservabilitySystem.NOOP
            )
            self.assertAuthentication(provider, for: url, expected: (user, passwordTwo))
        }

        do {
            // Neither has password
            let unknownURL = URL("http://\(UUID().uuidString)")
            let provider = CompositeAuthorizationProvider(
                providerOne,
                providerTwo,
                observabilityScope: ObservabilitySystem.NOOP
            )
            XCTAssertNil(provider.authentication(for: unknownURL))
        }
    }

    // MARK: - EnvironmentAuthorizationProvider Tests

    private static let registryKind = EnvironmentAuthorizationProvider.Kind.registry(
        origins: [URL("https://registry.example.com")]
    )

    func testEnvironmentRegistryCredentialsAreBoundToConfiguredOrigins() {
        var env = Environment()
        env[.SWIFTPM_REGISTRY_TOKEN] = "my-registry-token"

        let provider = EnvironmentAuthorizationProvider(
            environment: env,
            kind: .registry(origins: [URL("https://registry.example.com"), URL("https://other.example.com:8443")])
        )

        XCTAssertEqual(
            provider.authentication(for: URL("https://registry.example.com/scope/name/1.0.0.zip"))?.password,
            "my-registry-token"
        )
        XCTAssertEqual(
            provider.authentication(for: URL("https://other.example.com:8443/scope/name/1.0.0.zip"))?.password,
            "my-registry-token"
        )

        XCTAssertNil(provider.authentication(for: URL("https://cdn.example.com/archive.zip")))
    }

    func testEnvironmentRegistryWithoutConfiguredOriginsReturnsNothing() {
        var env = Environment()
        env[.SWIFTPM_REGISTRY_TOKEN] = "my-registry-token"

        let provider = EnvironmentAuthorizationProvider(environment: env, kind: .registry(origins: []))
        XCTAssertNil(provider.authentication(for: URL("https://registry.example.com")))
    }

    func testEnvironmentRegistryToken() {
        var env = Environment()
        env[.SWIFTPM_REGISTRY_TOKEN] = "my-registry-token"

        let provider = EnvironmentAuthorizationProvider(environment: env, kind: Self.registryKind)
        let url = URL("https://registry.example.com")

        let auth = provider.authentication(for: url)
        XCTAssertEqual(auth?.user, "token")
        XCTAssertEqual(auth?.password, "my-registry-token")
    }

    func testEnvironmentRegistryLoginPassword() {
        var env = Environment()
        env[.SWIFTPM_REGISTRY_LOGIN] = "myuser"
        env[.SWIFTPM_REGISTRY_PASSWORD] = "mypassword"

        let provider = EnvironmentAuthorizationProvider(environment: env, kind: Self.registryKind)
        let url = URL("https://registry.example.com")

        let auth = provider.authentication(for: url)
        XCTAssertEqual(auth?.user, "myuser")
        XCTAssertEqual(auth?.password, "mypassword")
        XCTAssertNil(provider.authentication(for: URL("https://cdn.example.com/archive.zip")))
    }

    func testEnvironmentRegistryTokenPrecedence() {
        var env = Environment()
        env[.SWIFTPM_REGISTRY_TOKEN] = "my-token"
        env[.SWIFTPM_REGISTRY_LOGIN] = "myuser"
        env[.SWIFTPM_REGISTRY_PASSWORD] = "mypassword"

        let provider = EnvironmentAuthorizationProvider(environment: env, kind: Self.registryKind)
        let url = URL("https://registry.example.com")

        let auth = provider.authentication(for: url)
        XCTAssertEqual(auth?.user, "token")
        XCTAssertEqual(auth?.password, "my-token")
    }

    func testEnvironmentSourceControlToken() {
        var env = Environment()
        env[.SWIFTPM_SOURCE_CONTROL_TOKEN] = "sc-token-123"

        let provider = EnvironmentAuthorizationProvider(environment: env, kind: .sourceControl)
        let url = URL("https://github.com/org/repo")

        let auth = provider.authentication(for: url)
        XCTAssertEqual(auth?.user, "token")
        XCTAssertEqual(auth?.password, "sc-token-123")
    }

    func testEnvironmentNoVarsReturnsNil() {
        let env = Environment()

        let registryProvider = EnvironmentAuthorizationProvider(environment: env, kind: Self.registryKind)
        XCTAssertNil(registryProvider.authentication(for: URL("https://registry.example.com")))

        let scProvider = EnvironmentAuthorizationProvider(environment: env, kind: .sourceControl)
        XCTAssertNil(scProvider.authentication(for: URL("https://github.com/org/repo")))
    }

    func testEnvironmentPartialLoginOnly() {
        var env = Environment()
        env[.SWIFTPM_REGISTRY_LOGIN] = "myuser"

        let provider = EnvironmentAuthorizationProvider(environment: env, kind: Self.registryKind)
        XCTAssertNil(provider.authentication(for: URL("https://registry.example.com")))
    }

    func testEnvironmentEmptyStringTreatedAsUnset() {
        var env = Environment()
        env[.SWIFTPM_REGISTRY_TOKEN] = ""
        env[.SWIFTPM_REGISTRY_LOGIN] = ""
        env[.SWIFTPM_REGISTRY_PASSWORD] = ""
        env[.SWIFTPM_SOURCE_CONTROL_TOKEN] = ""

        let registryProvider = EnvironmentAuthorizationProvider(environment: env, kind: Self.registryKind)
        XCTAssertNil(registryProvider.authentication(for: URL("https://registry.example.com")))

        let scProvider = EnvironmentAuthorizationProvider(environment: env, kind: .sourceControl)
        XCTAssertNil(scProvider.authentication(for: URL("https://github.com/org/repo")))
    }

    func testEnvironmentInComposite() {
        var env = Environment()
        env[.SWIFTPM_REGISTRY_TOKEN] = "env-token"

        let url = URL("https://registry.example.com")
        let envProvider = EnvironmentAuthorizationProvider(environment: env, kind: Self.registryKind)
        let fileProvider = TestProvider(map: [url: (user: "fileuser", password: "filepass")])

        let composite = CompositeAuthorizationProvider(
            envProvider,
            fileProvider,
            observabilityScope: ObservabilitySystem.NOOP
        )

        let auth = composite.authentication(for: url)
        XCTAssertNotNil(auth)
        XCTAssertEqual(auth?.user, "token")
        XCTAssertEqual(auth?.password, "env-token")
    }

    func testEnvironmentFallthroughInComposite() {
        let env = Environment()

        let url = URL("https://registry.example.com")
        let envProvider = EnvironmentAuthorizationProvider(environment: env, kind: Self.registryKind)
        let fileProvider = TestProvider(map: [url: (user: "fileuser", password: "filepass")])

        let composite = CompositeAuthorizationProvider(
            envProvider,
            fileProvider,
            observabilityScope: ObservabilitySystem.NOOP
        )

        let auth = composite.authentication(for: url)
        XCTAssertNotNil(auth)
        XCTAssertEqual(auth?.user, "fileuser")
        XCTAssertEqual(auth?.password, "filepass")
    }

    // MARK: - InMemoryNetrcAuthorizationProvider Tests

    func testInMemoryNetrcBasicParsing() throws {
        let content = "machine host.example.com login myuser password mypass"
        let provider = try InMemoryNetrcAuthorizationProvider(content: content)

        let auth = provider.authentication(for: URL("https://host.example.com"))
        XCTAssertNotNil(auth)
        XCTAssertEqual(auth?.user, "myuser")
        XCTAssertEqual(auth?.password, "mypass")
    }

    func testInMemoryNetrcMultipleHosts() throws {
        let content = """
            machine registry1.example.com login user1 password pass1
            machine registry2.example.com login user2 password pass2
            """
        let provider = try InMemoryNetrcAuthorizationProvider(content: content)

        let auth1 = provider.authentication(for: URL("https://registry1.example.com"))
        XCTAssertNotNil(auth1)
        XCTAssertEqual(auth1?.user, "user1")
        XCTAssertEqual(auth1?.password, "pass1")

        let auth2 = provider.authentication(for: URL("https://registry2.example.com"))
        XCTAssertNotNil(auth2)
        XCTAssertEqual(auth2?.user, "user2")
        XCTAssertEqual(auth2?.password, "pass2")
    }

    func testInMemoryNetrcDefaultMachine() throws {
        let content = """
            machine known.example.com login knownuser password knownpass
            default login defaultuser password defaultpass
            """
        let provider = try InMemoryNetrcAuthorizationProvider(content: content)

        let knownAuth = provider.authentication(for: URL("https://known.example.com"))
        XCTAssertNotNil(knownAuth)
        XCTAssertEqual(knownAuth?.user, "knownuser")
        XCTAssertEqual(knownAuth?.password, "knownpass")

        let unknownAuth = provider.authentication(for: URL("https://unknown.example.com"))
        XCTAssertNotNil(unknownAuth)
        XCTAssertEqual(unknownAuth?.user, "defaultuser")
        XCTAssertEqual(unknownAuth?.password, "defaultpass")
    }

    func testInMemoryNetrcNoMatch() throws {
        let content = "machine host.example.com login myuser password mypass"
        let provider = try InMemoryNetrcAuthorizationProvider(content: content)

        let auth = provider.authentication(for: URL("https://other.example.com"))
        XCTAssertNil(auth)
    }

    func testInMemoryNetrcInvalidContent() {
        XCTAssertThrowsError(try InMemoryNetrcAuthorizationProvider(content: "invalid content"))
    }

    func testInMemoryNetrcInComposite() throws {
        let content = "machine specific.example.com login netrcuser password netrcpass"
        let netrcProvider = try InMemoryNetrcAuthorizationProvider(content: content)

        let url = URL("https://specific.example.com")
        let otherProvider = TestProvider(map: [url: (user: "otheruser", password: "otherpass")])

        let composite = CompositeAuthorizationProvider(
            netrcProvider,
            otherProvider,
            observabilityScope: ObservabilitySystem.NOOP
        )

        let auth = composite.authentication(for: url)
        XCTAssertEqual(auth?.user, "netrcuser")
        XCTAssertEqual(auth?.password, "netrcpass")
    }

    func testNetrcCaseInsensitiveHostMatch() throws {
        let content = "machine Artifacts.Example.COM login netrcuser password netrcpass"
        let provider = try InMemoryNetrcAuthorizationProvider(content: content)

        let auth = provider.authentication(for: URL("https://artifacts.example.com/bundle.zip"))
        XCTAssertEqual(auth?.user, "netrcuser")
        XCTAssertEqual(auth?.password, "netrcpass")
    }

    private func assertAuthentication(
        _ provider: AuthorizationProvider,
        for url: URL,
        expected: (user: String, password: String)
    ) {
        let authentication = provider.authentication(for: url)
        XCTAssertEqual(authentication?.user, expected.user)
        XCTAssertEqual(authentication?.password, expected.password)
        XCTAssertEqual(
            provider.httpAuthorizationHeader(for: url),
            "Basic " + Data("\(expected.user):\(expected.password)".utf8).base64EncodedString()
        )
    }
}

private struct TestProvider: AuthorizationProvider {
    let map: [URL: (user: String, password: String)]

    func authentication(for url: URL) -> (user: String, password: String)? {
        self.map[url]
    }
}
