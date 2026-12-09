import Foundation
import Darwin

@MainActor func test() async throws {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw RuntimeFailure(message) }
        print("PASS \(message)")
    }
    let production = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Chatterbox")
    try check(!SecretVault.usesFixtureStorage(production), "production data-directory override selects Keychain")
    try check(!SecretVault.usesFixtureStorage(production.appendingPathComponent("../Chatterbox/")), "normalized production path selects Keychain")
    let alias = RuntimePaths.data.appendingPathComponent("production-alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: production)
    try check(!SecretVault.usesFixtureStorage(alias), "production symlink selects Keychain without reading any key")
    try check(SecretVault.usesFixtureStorage(RuntimePaths.data), "isolated data directory selects fixture storage")
    let writer = SecretVault()
    let service = SecretVault()
    let entry = SecretEntry(name: "Fixture API", variable: "FIXTURE_API")
    try writer.save(entry, value: "fixture-only-original-value")
    try check(!service.hasValue(entry), "separate service cache reproduces missing newly saved key")
    try service.reload()
    try check(service.hasValue(entry), "service reload receives saved value")
    let session = ChatSession(record: ConversationRecord(model: "default", effort: "", personality: .neutral))
    try check(service.environment(for: session)["FIXTURE_API"] == "fixture-only-original-value", "unscoped chat receives key in environment")
    try check(service.note(for: session)?.contains("$FIXTURE_API") == true && service.note(for: session)?.contains("fixture-only-original-value") == false, "agent note contains variable reference only")
    // A key the service can't read yet (Keychain access not granted): kept out of the
    // environment, and the agent is told it's saved and how to allow it.
    let blocked = SecretEntry(name: "Blocked API", variable: "BLOCKED_API")
    try writer.save(blocked, value: "fixture-only-blocked-value")
    try FileManager.default.removeItem(at: RuntimePaths.data.appendingPathComponent("test-secret-\(blocked.id.uuidString)"))
    try service.reload()
    try check(service.environment(for: session)["BLOCKED_API"] == nil && service.unavailable(for: session) == [blocked], "an unreadable key stays out of the environment")
    let blockedNote = service.note(for: session) ?? ""
    try check(blockedNote.contains("$BLOCKED_API") && blockedNote.contains("Allow Background Access") && blockedNote.contains("$FIXTURE_API"), "the agent hears it's saved and how to allow it")
    writer.remove(blocked)
    try service.reload()
    try check(service.unavailable(for: session).isEmpty, "removing it clears the notice")
    try check(service.redact("token=fixture-only-original-value") == "token=••••(FIXTURE_API)", "saved value redacted from transcript")
    let fingerprint = service.fingerprint(for: session)
    try writer.save(entry, value: "fixture-only-replacement-value")
    try service.reload()
    try check(service.fingerprint(for: session) != fingerprint, "key replacement changes next-launch fingerprint")
    var scoped = entry
    scoped.projects = [RuntimePaths.data.appendingPathComponent("project").path]
    try writer.save(scoped, value: nil)
    try service.reload()
    try check(service.environment(for: session).isEmpty, "project-only key excluded from unrelated chat")
    session.record.projectFolder = scoped.projects[0]
    try check(service.hasValue(scoped) && service.environment(for: session)["FIXTURE_API"] == "fixture-only-replacement-value", "scope edit keeps existing key and permits matching project")
    session.record.projectFolder = "/unrelated"
    session.record.sidechatProjectFolder = scoped.projects[0]
    try check(service.entries(for: session) == [scoped], "sidechat retains parent project secret scope")
    // Studios: every session in a chosen Studio, mixable with projects.
    let studio = UUID()
    let studioSession = ChatSession(record: ConversationRecord(model: "default", effort: "", personality: .neutral))
    studioSession.record.studioID = studio
    try check(service.environment(for: studioSession).isEmpty, "project-only key excluded from a Studio session")
    scoped.studios = [studio]
    try writer.save(scoped, value: nil)
    try service.reload()
    try check(service.environment(for: studioSession)["FIXTURE_API"] == "fixture-only-replacement-value", "Studio scope reaches the Studio's sessions")
    try check(service.entries(for: session) == [scoped], "mixed scope still reaches the chosen project")
    let otherStudio = ChatSession(record: ConversationRecord(model: "default", effort: "", personality: .neutral))
    otherStudio.record.studioID = UUID()
    try check(service.environment(for: otherStudio).isEmpty, "another Studio's sessions don't get it")
    let studioSidechat = ChatSession(record: ChatSession.sidechatRecord(of: studioSession, anchor: studioSession, number: 1))
    try check(service.entries(for: studioSidechat) == [scoped], "a Studio session's Sidechat follows its parent")
    scoped.projects = []
    try writer.save(scoped, value: nil)
    try service.reload()
    try check(service.environment(for: session).isEmpty && !service.entries(for: studioSession).isEmpty, "Studio-only key excludes project chats")
    let older = try JSONDecoder().decode(SecretEntry.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Old","variable":"OLD","note":"","username":"","projects":[],"created":0}"#.utf8))
    try check(older.studios.isEmpty && older.isEverywhere, "entries saved before Studios still load")
    let revision = service.revision
    try service.reload()
    try check(service.revision == revision, "unchanged refresh does not publish a false change")
    let authorized = await service.authorize(entry.id)
    try check(authorized, "explicit authorization loads targeted fixture value")
    let unknown = await service.authorize(UUID())
    try check(!unknown, "unknown secret cannot be authorized")
    let metadata = RuntimePaths.data.appendingPathComponent("Secrets.json")
    let backup = try Data(contentsOf: metadata)
    try Data("malformed fixture".utf8).write(to: metadata)
    do { try service.reload(); throw RuntimeFailure("malformed metadata accepted") }
    catch is DecodingError { }
    try check(service.hasValue(entry), "failed metadata reload preserves last valid state")
    try backup.write(to: metadata)
    writer.remove(scoped)
    try service.reload()
    try check(service.environment(for: session).isEmpty && !service.hasValue(entry), "removal clears service cache and environment")
    try check(!FileManager.default.fileExists(atPath: RuntimePaths.data.appendingPathComponent("test-secret-\(entry.id.uuidString)").path), "removal cleans fixture value")
    print("PASS saved-secret storage selection, cross-process refresh, scope and privacy")

    // Saves mask only rows changed since they were last masked, but every change is caught.
    let vault = SecretVault.shared
    let first = SecretEntry(name: "First", variable: "FIRST_KEY"), second = SecretEntry(name: "Second", variable: "SECOND_KEY")
    try writer.save(first, value: "first-fixture-secret")
    try vault.reload()
    let chat = ChatSession(record: ConversationRecord(model: "default", effort: "", personality: .neutral))
    chat.record.items = (0..<50).map { DisplayItem(kind: .assistant, text: "row \($0)") }
    chat.record.items[3].text = "leaked first-fixture-secret"
    chat.redactSecrets()
    try check(chat.items[3].text == "leaked ••••(FIRST_KEY)", "a secret in the transcript is masked")
    chat.record.items[10].text += " first-fixture-secret"
    chat.record.items[20].detail = "detail first-fixture-secret"
    chat.record.items[49].text = "streamed first-fixture-"
    chat.redactSecrets()
    chat.record.items[49].text += "secret, split across chunks"
    chat.redactSecrets()
    try check(chat.items[10].text.hasSuffix("••••(FIRST_KEY)") && chat.items[20].detail == "detail ••••(FIRST_KEY)"
              && chat.items[49].text == "streamed ••••(FIRST_KEY), split across chunks", "rows changed after an earlier save are masked")
    chat.record.items.insert(DisplayItem(kind: .user, text: "moved first-fixture-secret"), at: 0)
    chat.record.items[30].text = "same length first-fixture-secret!"
    chat.redactSecrets()
    try check(chat.items[0].text == "moved ••••(FIRST_KEY)" && !chat.items.contains { $0.text.contains("first-fixture-secret") }, "rows moved by an insert are masked")
    chat.record.items[5].text = "already here: second-fixture-secret"
    chat.redactSecrets()
    try writer.save(second, value: "second-fixture-secret")
    try vault.reload()
    chat.redactSecrets()
    try check(chat.items[5].text == "already here: ••••(SECOND_KEY)", "a newly saved secret is masked in rows masked before it")
    try check(vault.redact("e\u{301} first-fixture-secret\u{301}") == "e\u{301} ••••(FIRST_KEY)\u{301}", "a value is masked byte for byte, even before a combining mark")
    print("PASS incremental transcript masking")

    // Companion /v1/secrets API: write-only from paired phones, never leaks values.
    AppPreferences.defaults.setVolatileDomain(["companionEnabled": true, "mobilePushEnabled": false, "codexFolder": RuntimePaths.data.path], forName: UserDefaults.argumentDomain)
    let runtime = try ConversationRuntime(root: RuntimePaths.data)
    let model = DaemonContext(runtime)
    let server = CompanionServer.shared
    server.model = model
    func req(_ path: String, _ method: String = "GET", _ body: Data = Data(), _ headers: [String: String] = [:]) -> HTTPRequest {
        HTTPRequest(method: method, path: path, query: [:], headers: headers, body: body)
    }
    try check(server.respond(to: req("/v1/secrets")).status == 401, "unauthenticated /v1/secrets is rejected")
    let pairRes = server.respond(to: req("/v1/pair", "POST", try Companion.encoder.encode(Companion.PairRequest(code: server.pairingCode, deviceName: "Secrets test phone"))))
    try check(pairRes.status == 200, "paired test phone for secrets API")
    let token = try Companion.decoder.decode(Companion.PairResponse.self, from: pairRes.body).token
    let auth = [Companion.tokenHeader.lowercased(): token]

    let list1 = server.respond(to: req("/v1/secrets", "GET", Data(), auth))
    try check(list1.status == 200, "GET /v1/secrets succeeds")
    let list1Text = String(data: list1.body, encoding: .utf8) ?? ""
    try check(!list1Text.contains("first-fixture-secret") && !list1Text.contains("second-fixture-secret"), "GET /v1/secrets never leaks stored values")
    let decoded1 = try Companion.decoder.decode(Companion.SecretsResponse.self, from: list1.body)
    try check(decoded1.secrets.contains(where: { $0.variable == "FIRST_KEY" && $0.hasValue }), "GET /v1/secrets reports existing metadata and hasValue")

    // Create an Account secret from the phone
    let createBody = try Companion.encoder.encode(Companion.SecretSaveRequest(
        name: "ReviewStudio", variable: "reviewstudio", note: "USA Archery proofs",
        username: "shelby@usarchery.org", value: "phone-super-secret-pass"
    ))
    let createRes = server.respond(to: req("/v1/secrets", "POST", createBody, auth))
    try check(createRes.status == 200, "POST /v1/secrets creates account secret")
    let createText = String(data: createRes.body, encoding: .utf8) ?? ""
    try check(!createText.contains("phone-super-secret-pass"), "POST /v1/secrets reply never echoes secret value")
    let createdResp = try Companion.decoder.decode(Companion.SecretsResponse.self, from: createRes.body)
    let rs = createdResp.secrets.first(where: { $0.variable == "REVIEWSTUDIO" })
    try check(rs != nil && rs?.username == "shelby@usarchery.org" && rs?.hasValue == true && rs?.isAccount == true, "created account secret has normalized variable, username, and hasValue")
    try check(vault.value(forVariable: "REVIEWSTUDIO") == "phone-super-secret-pass", "created secret is immediately readable in service vault")

    // Duplicate variable rejected
    let dupBody = try Companion.encoder.encode(Companion.SecretSaveRequest(name: "Dup", variable: "REVIEWSTUDIO", value: "another-secret"))
    try check(server.respond(to: req("/v1/secrets", "POST", dupBody, auth)).status == 409, "duplicate variable is rejected with 409")
    // Empty value on new secret rejected
    let emptyBody = try Companion.encoder.encode(Companion.SecretSaveRequest(name: "Empty", variable: "EMPTY_KEY", value: ""))
    try check(server.respond(to: req("/v1/secrets", "POST", emptyBody, auth)).status == 400, "new secret without value is rejected with 400")

    // Edit metadata keeping saved password
    let editMetaBody = try Companion.encoder.encode(Companion.SecretSaveRequest(
        id: rs!.id, name: "ReviewStudio Team", variable: "REVIEWSTUDIO", note: "Updated note",
        username: "shelby@usarchery.org", value: nil
    ))
    let editMetaRes = server.respond(to: req("/v1/secrets", "POST", editMetaBody, auth))
    try check(editMetaRes.status == 200, "POST /v1/secrets edits metadata without changing value")
    try check(vault.value(forVariable: "REVIEWSTUDIO") == "phone-super-secret-pass", "metadata-only edit preserves stored value")

    // Edit replacing password
    let editValBody = try Companion.encoder.encode(Companion.SecretSaveRequest(
        id: rs!.id, name: "ReviewStudio Team", variable: "REVIEWSTUDIO", note: "Updated note",
        username: "shelby@usarchery.org", value: "rotated-secret-pass"
    ))
    let editValRes = server.respond(to: req("/v1/secrets", "POST", editValBody, auth))
    try check(editValRes.status == 200 && !(String(data: editValRes.body, encoding: .utf8) ?? "").contains("rotated-secret-pass"), "password update succeeds without echoing value")
    try check(vault.value(forVariable: "REVIEWSTUDIO") == "rotated-secret-pass", "password update writes new value to vault")

    // Delete secret
    let delRes = server.respond(to: req("/v1/secrets/\(rs!.id.uuidString)", "DELETE", Data(), auth))
    try check(delRes.status == 200, "DELETE /v1/secrets/<id> succeeds")
    let afterDel = try Companion.decoder.decode(Companion.SecretsResponse.self, from: delRes.body)
    try check(!afterDel.secrets.contains(where: { $0.id == rs!.id }) && vault.value(forVariable: "REVIEWSTUDIO") == nil, "deleted secret is gone from response and vault")
    try check(server.respond(to: req("/v1/secrets/\(rs!.id.uuidString)", "DELETE", Data(), auth)).status == 404, "deleting already-removed secret returns 404")
    print("PASS Companion /v1/secrets API")

    // Agent Browser login capture helper: naming, matching, duplicate suppression, and sites.json upsert.
    try check(BrowserCredentialHelper.suggestedSiteName(host: "dashboard.stripe.com") == "Stripe", "dashboard.stripe.com suggests Stripe")
    try check(BrowserCredentialHelper.suggestedSiteName(host: "login.microsoftonline.com") == "Microsoft", "login.microsoftonline.com suggests Microsoft")
    try check(BrowserCredentialHelper.suggestedSiteName(host: "app.clickup.com") == "ClickUp", "app.clickup.com suggests ClickUp")
    try check(BrowserCredentialHelper.suggestedSiteName(host: "portal.acme-corp.co.uk") == "Acme Corp", "multi-part TLD host suggests Acme Corp")
    try check(BrowserCredentialHelper.suggestedVariable(name: "Stripe", existingVariables: ["STRIPE"]) == "STRIPE_2", "colliding variable auto-suffixes")

    let sitesFile = RuntimePaths.data.appendingPathComponent("AgentBrowser/sites.json")
    try FileManager.default.createDirectory(at: sitesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    // Pre-seed a site with a custom totpSecret so we verify upsert preserves extra keys.
    try Data(#"{"stripe":{"name":"Stripe","url":"https://dashboard.stripe.com","totpSecret":"STRIPE_TOTP"}}"#.utf8).write(to: sitesFile)
    let stripeSiteID = try BrowserCredentialHelper.upsertSavedSite(
        name: "Stripe",
        originURL: "https://dashboard.stripe.com",
        loginURL: "https://dashboard.stripe.com/login",
        secretVariable: "STRIPE",
        sitesFileURL: sitesFile
    )
    try check(stripeSiteID == "stripe", "upsert reuses existing matching site ID")
    let rawSites = try JSONSerialization.jsonObject(with: Data(contentsOf: sitesFile)) as? [String: [String: Any]]
    try check(rawSites?["stripe"]?["totpSecret"] as? String == "STRIPE_TOTP"
              && rawSites?["stripe"]?["secret"] as? String == "STRIPE"
              && rawSites?["stripe"]?["loginUrl"] as? String == "https://dashboard.stripe.com/login",
              "upsert writes loginUrl & secret while preserving totpSecret")

    let stripeCapture = BrowserCredentialHelper.StagedCapture(
        host: "dashboard.stripe.com",
        originURL: "https://dashboard.stripe.com",
        loginURL: "https://dashboard.stripe.com/login",
        pageTitle: "Stripe Login",
        username: "shelby@example.com",
        password: "initial-stripe-password"
    )
    let newPrompt = vault.pendingBrowserLogin(for: stripeCapture, sitesFileURL: sitesFile)
    try check(newPrompt != nil && newPrompt?.isUpdate == false && newPrompt?.suggestedVariable == "STRIPE",
              "new login builds save prompt with suggested variable")

    let savedStripe = SecretEntry(name: "Stripe", variable: "STRIPE", note: "Login for https://dashboard.stripe.com", username: "shelby@example.com")
    try vault.save(savedStripe, value: "initial-stripe-password")
    try check(vault.pendingBrowserLogin(for: stripeCapture, sitesFileURL: sitesFile) == nil,
              "identical already-saved password suppresses duplicate prompt")

    var rotatedCapture = stripeCapture
    rotatedCapture.password = "rotated-stripe-password"
    let updatePrompt = vault.pendingBrowserLogin(for: rotatedCapture, sitesFileURL: sitesFile)
    try check(updatePrompt?.isUpdate == true && updatePrompt?.existingSecretID == savedStripe.id,
              "changed password for same site/user offers update prompt")
    vault.remove(savedStripe)

    let neverSuite = UserDefaults(suiteName: "chatterbox.browser.never.\(UUID().uuidString)")!
    try check(!BrowserCredentialHelper.isNeverSaveHost("www.example.com", defaults: neverSuite), "unlisted host is allowed")
    BrowserCredentialHelper.addNeverSaveHost("www.example.com", defaults: neverSuite)
    try check(BrowserCredentialHelper.isNeverSaveHost("example.com", defaults: neverSuite), "never-save host normalizes www prefix")
    print("PASS Agent Browser login capture & Save to Secrets helpers")
}

Task { @MainActor in
    do { try await test(); exit(0) }
    catch { print("FAIL \(error.localizedDescription)"); exit(1) }
}
RunLoop.main.run()
