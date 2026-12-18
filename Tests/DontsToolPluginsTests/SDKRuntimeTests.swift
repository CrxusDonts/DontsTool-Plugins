import DontsToolPluginSDK
import Foundation
import XCTest

private actor StubEngine: PluginEngine {
    let delayMs: UInt64
    var searchCount = 0
    var executeCount = 0

    init(delayMs: UInt64 = 0) {
        self.delayMs = delayMs
    }

    func search(_ params: PluginSearchParams) async -> PluginSearchResultDTO {
        searchCount += 1
        if delayMs > 0 {
            try? await Task.sleep(for: .milliseconds(delayMs))
        }
        guard !Task.isCancelled else { return PluginSearchResultDTO(items: []) }
        return PluginSearchResultDTO(
            items: [
                PluginSearchItemDTO(
                    title: "Echo: \(params.query)",
                    subtitle: params.hostContext?["hostVersion"],
                    score: 1000,
                    canonicalKey: "stub:\(params.query)",
                    group: "file",
                    actions: [
                        PluginActionDTO(
                            id: "stub.reveal",
                            title: "Reveal",
                            effect: PluginActionEffectDTO(kind: "openInTerminal", value: "/tmp"),
                            fileAction: "reveal"
                        )
                    ]
                )
            ]
        )
    }

    func execute(_ params: PluginExecuteParams) async -> PluginExecuteResultDTO {
        executeCount += 1
        return PluginExecuteResultDTO(
            effect: PluginActionEffectDTO(kind: "openApplication", value: "/Applications/Safari.app"),
            toast: "ok:\(params.actionId):\(params.hostContext?["hostVersion"] ?? "")"
        )
    }
}

final class SDKRuntimeTests: XCTestCase {
    func testProtocolDTOsRoundTripWithNewFields() throws {
        let searchJSON = """
        {"mode":"keyword","keyword":"tf","query":"warp","rawQuery":"tf warp","frontmostBundleID":"com.apple.finder","preferences":{"k":"v"},"hostContext":{"preferredTerminalBundleID":"com.mitchellh.ghostty","hostVersion":"0.2.14"}}
        """
        let decodedSearch = try JSONDecoder().decode(PluginSearchParams.self, from: Data(searchJSON.utf8))
        XCTAssertEqual(decodedSearch.mode, "keyword")
        XCTAssertEqual(decodedSearch.keyword, "tf")
        XCTAssertEqual(decodedSearch.query, "warp")
        XCTAssertEqual(decodedSearch.frontmostBundleID, "com.apple.finder")
        XCTAssertEqual(decodedSearch.preferences["k"], "v")
        XCTAssertEqual(decodedSearch.hostContext?["preferredTerminalBundleID"], "com.mitchellh.ghostty")
        XCTAssertEqual(decodedSearch.hostContext?["hostVersion"], "0.2.14")

        // Minimal payload without optional fields decodes cleanly
        let minimalJSON = """
        {"query":"hello"}
        """
        let minimal = try JSONDecoder().decode(PluginSearchParams.self, from: Data(minimalJSON.utf8))
        XCTAssertEqual(minimal.mode, "keyword")
        XCTAssertEqual(minimal.query, "hello")
        XCTAssertEqual(minimal.rawQuery, "hello")
        XCTAssertTrue(minimal.preferences.isEmpty)
        XCTAssertNil(minimal.hostContext)

        let executeJSON = """
        {"actionId":"test.run","payload":{"a":"1"},"hostContext":{"hostVersion":"0.2.14"}}
        """
        let decodedExec = try JSONDecoder().decode(PluginExecuteParams.self, from: Data(executeJSON.utf8))
        XCTAssertEqual(decodedExec.actionId, "test.run")
        XCTAssertEqual(decodedExec.payload["a"], "1")
        XCTAssertEqual(decodedExec.hostContext?["hostVersion"], "0.2.14")

        // PluginActionEffectDTO options round-trip + backward compatibility when options omitted
        let effectWithOptions = PluginActionEffectDTO(
            kind: "openAI",
            value: "Explain Sendable",
            options: ["title": "解释代码", "systemPrompt": "Be concise", "autoSend": "true"]
        )
        let encodedEffect = try JSONEncoder().encode(effectWithOptions)
        let decodedEffect = try JSONDecoder().decode(PluginActionEffectDTO.self, from: encodedEffect)
        XCTAssertEqual(decodedEffect, effectWithOptions)

        let legacyEffectJSON = #"{"kind":"copy","value":"abc","toast":"已复制"}"#
        let decodedLegacy = try JSONDecoder().decode(PluginActionEffectDTO.self, from: Data(legacyEffectJSON.utf8))
        XCTAssertEqual(decodedLegacy.kind, "copy")
        XCTAssertEqual(decodedLegacy.value, "abc")
        XCTAssertNil(decodedLegacy.options)

        // PluginActionDTO refreshesResults round-trip + backward compatibility
        let refreshAction = PluginActionDTO(
            id: "test.refresh",
            title: "Refresh",
            presentation: "keepPanelOpen",
            callback: true,
            refreshesResults: true
        )
        let encodedAction = try JSONEncoder().encode(refreshAction)
        let decodedAction = try JSONDecoder().decode(PluginActionDTO.self, from: encodedAction)
        XCTAssertEqual(decodedAction.refreshesResults, true)

        let legacyActionJSON = #"{"id":"legacy.act","title":"Legacy"}"#
        let decodedLegacyAction = try JSONDecoder().decode(PluginActionDTO.self, from: Data(legacyActionJSON.utf8))
        XCTAssertNil(decodedLegacyAction.refreshesResults)
    }

    func testSidecarSessionRoutesSearchExecuteCancelAndShutdown() async throws {
        let pipe = Pipe()
        let writer = StdoutWriter(outputHandle: pipe.fileHandleForWriting, flushCStdout: false)
        let engine = StubEngine()
        let session = SidecarSession(engine: engine, writer: writer)

        let searchReq = """
        {"jsonrpc":"2.0","id":1,"method":"search","params":{"mode":"keyword","keyword":"k","query":"abc","rawQuery":"k abc","preferences":{},"hostContext":{"hostVersion":"0.2.14"}}}
        """
        let execReq = """
        {"jsonrpc":"2.0","id":2,"method":"execute","params":{"actionId":"run","payload":{},"preferences":{},"hostContext":{"hostVersion":"0.2.14"}}}
        """
        let unknownReq = """
        {"jsonrpc":"2.0","id":3,"method":"bogus","params":{}}
        """
        let shutdownReq = """
        {"jsonrpc":"2.0","method":"shutdown","params":{}}
        """

        let stop1 = await session.handleLine(Data(searchReq.utf8))
        XCTAssertFalse(stop1)
        let stop2 = await session.handleLine(Data(execReq.utf8))
        XCTAssertFalse(stop2)
        let stop3 = await session.handleLine(Data(unknownReq.utf8))
        XCTAssertFalse(stop3)
        let stop4 = await session.handleLine(Data(shutdownReq.utf8))
        XCTAssertTrue(stop4)

        await session.drainActiveTasks()
        try pipe.fileHandleForWriting.close()

        let outputData = try pipe.fileHandleForReading.readToEnd() ?? Data()
        let lines = String(decoding: outputData, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        XCTAssertEqual(lines.count, 3)

        var seenIDs: Set<Int> = []
        for line in lines {
            let env = try JSONDecoder().decode(PluginRPCEnvelope.self, from: Data(line.utf8))
            if let id = env.id {
                seenIDs.insert(id)
                if id == 1 {
                    let resp = try JSONDecoder().decode(PluginRPCResponse<PluginSearchResultDTO>.self, from: Data(line.utf8))
                    XCTAssertEqual(resp.result?.items.first?.title, "Echo: abc")
                    XCTAssertEqual(resp.result?.items.first?.group, "file")
                    XCTAssertEqual(resp.result?.items.first?.actions.first?.fileAction, "reveal")
                    XCTAssertEqual(resp.result?.items.first?.actions.first?.effect?.kind, "openInTerminal")
                } else if id == 2 {
                    let resp = try JSONDecoder().decode(PluginRPCResponse<PluginExecuteResultDTO>.self, from: Data(line.utf8))
                    XCTAssertEqual(resp.result?.toast, "ok:run:0.2.14")
                    XCTAssertEqual(resp.result?.effect?.kind, "openApplication")
                } else if id == 3 {
                    XCTAssertEqual(env.error?.code, -32601)
                }
            }
        }
        XCTAssertEqual(seenIDs, [1, 2, 3])
    }

    func testSidecarSessionCancelPreventsResponse() async throws {
        let pipe = Pipe()
        let writer = StdoutWriter(outputHandle: pipe.fileHandleForWriting, flushCStdout: false)
        let engine = StubEngine(delayMs: 300)
        let session = SidecarSession(engine: engine, writer: writer)

        let searchReq = """
        {"jsonrpc":"2.0","id":10,"method":"search","params":{"mode":"keyword","query":"slow","rawQuery":"slow","preferences":{}}}
        """
        let cancelNote = """
        {"jsonrpc":"2.0","method":"cancel","params":{"id":10}}
        """

        _ = await session.handleLine(Data(searchReq.utf8))
        _ = await session.handleLine(Data(cancelNote.utf8))
        await session.drainActiveTasks()
        try pipe.fileHandleForWriting.close()

        let outputData = try pipe.fileHandleForReading.readToEnd() ?? Data()
        XCTAssertTrue(outputData.isEmpty)
    }

    func testFuzzyMatcherHierarchy() {
        let exact = FuzzyMatcher.score(query: "chrome", candidate: "Chrome")
        let prefix = FuzzyMatcher.score(query: "chr", candidate: "Chrome")
        let word = FuzzyMatcher.score(query: "code", candidate: "Visual Studio Code")
        let subseq = FuzzyMatcher.score(query: "vsc", candidate: "Visual Studio Code")
        let none = FuzzyMatcher.score(query: "xyz", candidate: "Chrome")

        XCTAssertEqual(exact, 1000)
        XCTAssertEqual(prefix, 900)
        XCTAssertEqual(word, 800)
        XCTAssertNotNil(subseq)
        XCTAssertNil(none)
    }

    func testProcessCommandRunnerSuccessAndTimeout() async throws {
        let runner = ProcessCommandRunner()
        let ok = try await runner.run(executable: "/bin/echo", arguments: ["hello"], timeout: .seconds(2))
        XCTAssertFalse(ok.timedOut)
        XCTAssertEqual(ok.terminationStatus, 0)
        XCTAssertEqual(ok.output.trimmingCharacters(in: .whitespacesAndNewlines), "hello")

        let timedOut = try await runner.run(executable: "/bin/sleep", arguments: ["2"], timeout: .milliseconds(150))
        XCTAssertTrue(timedOut.timedOut)

        // Verify Task cancellation terminates running child process cleanly
        let cancelTask = Task {
            try await runner.run(executable: "/bin/sleep", arguments: ["5"], timeout: .seconds(5))
        }
        try await Task.sleep(for: .milliseconds(50))
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }
    }

    func testAllPluginManifestsAreValidUserPlugins() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let pluginsDir = packageRoot.appendingPathComponent("plugins", isDirectory: true)
        let allowedPermissions: Set<String> = [
            "clipboard.write", "openURL", "openFile", "revealInFinder",
            "openTerminal", "openApplication", "openAI", "prefill", "toast", "secrets", "refresh"
        ]
        let allowedCategories: Set<String> = ["ai", "developer", "system", "productivity", "example"]
        let allowedCompatibleTints: Set<String> = ["sky", "green", "teal", "amber", "orange", "red", "gray"]
        let allowedPrefTypes: Set<String> = ["string", "secret", "boolean", "select"]
        let expectedIDs: Set<String> = [
            "com.donts.kill-process",
            "com.donts.idea-projects",
            "com.donts.file-search",
            "com.donts.chrome",
            "com.donts.terminal-finder",
            "com.donts.quick-ai",
            "com.donts.ocr",
            "com.example.hello-sidecar"
        ]

        let entries = try FileManager.default.contentsOfDirectory(at: pluginsDir, includingPropertiesForKeys: [.isDirectoryKey])
        var manifestsByID: [String: PluginManifestDTO] = [:]
        for dir in entries {
            let manifestURL = dir.appendingPathComponent("manifest.json")
            guard FileManager.default.fileExists(atPath: manifestURL.path) else { continue }
            let data = try Data(contentsOf: manifestURL)
            let manifest = try JSONDecoder().decode(PluginManifestDTO.self, from: data)
            XCTAssertEqual(manifest.schemaVersion, 1)
            XCTAssertEqual(manifest.id, dir.lastPathComponent)
            XCTAssertEqual(manifest.version, "1.3.0")
            manifestsByID[manifest.id] = manifest
            XCTAssertNil(manifest.legacyProviderID, "User plugin \(manifest.id) must not declare legacyProviderID")
            XCTAssertFalse(manifest.runtime.command.isEmpty)
            XCTAssertFalse(manifest.runtime.command[0].contains("$HOST_HELPERS"), "User plugin \(manifest.id) must not use $HOST_HELPERS")
            XCTAssertTrue(manifest.runtime.command[0].hasPrefix("bin/"), "User plugin \(manifest.id) should use relative bin/ command")

            let category = try XCTUnwrap(manifest.category, "Missing category in \(manifest.id)")
            XCTAssertTrue(allowedCategories.contains(category), "Unexpected category \(category) in \(manifest.id)")

            let emptyHint = try XCTUnwrap(manifest.emptyQueryHint, "Missing emptyQueryHint in \(manifest.id)")
            XCTAssertFalse(emptyHint.title.isEmpty, "Empty emptyQueryHint.title in \(manifest.id)")
            XCTAssertFalse((emptyHint.example ?? "").isEmpty, "Missing emptyQueryHint.example in \(manifest.id)")

            let homeTint = try XCTUnwrap(manifest.homeEntry?.tint, "Missing homeEntry.tint in \(manifest.id)")
            XCTAssertTrue(allowedCompatibleTints.contains(homeTint), "Use legacy-compatible Fog tint in \(manifest.id), got \(homeTint)")

            for perm in manifest.permissions ?? [] {
                XCTAssertTrue(allowedPermissions.contains(perm), "Unknown permission \(perm) in \(manifest.id)")
            }

            for pref in manifest.preferences ?? [] {
                XCTAssertTrue(allowedPrefTypes.contains(pref.type), "Unknown preference type \(pref.type) in \(manifest.id)")
                if pref.type == "select" {
                    XCTAssertFalse((pref.options ?? []).isEmpty, "Select preference \(pref.key) in \(manifest.id) must define options")
                }
            }
        }
        XCTAssertEqual(Set(manifestsByID.keys), expectedIDs)

        // Verify permission minimization & hygiene across refactored plugins
        XCTAssertFalse((manifestsByID["com.donts.chrome"]?.permissions ?? []).contains("openURL"))
        XCTAssertFalse((manifestsByID["com.donts.idea-projects"]?.permissions ?? []).contains("openApplication"))
        XCTAssertEqual(manifestsByID["com.donts.idea-projects"]?.homeEntry?.tint, "sky")

        let tfManifest = try XCTUnwrap(manifestsByID["com.donts.terminal-finder"])
        XCTAssertEqual(Set(tfManifest.permissions ?? []), ["clipboard.write", "prefill", "toast"])
        let tfAliases = Set((tfManifest.globalAliases ?? []).map { $0.lowercased() })
        for forbidden in ["otty", "finder", "terminal", "ghostty", "warp", "iterm", "iterm2", "访达", "终端"] {
            XCTAssertFalse(tfAliases.contains(forbidden), "terminal-finder globalAliases must not contain \(forbidden)")
        }

        let helloManifest = try XCTUnwrap(manifestsByID["com.example.hello-sidecar"])
        XCTAssertTrue((helloManifest.permissions ?? []).contains("refresh"))
        XCTAssertEqual(Set((helloManifest.preferences ?? []).map(\.type)), ["string", "select", "boolean"])
    }

    func testHelloSidecarScriptPreferencesInstantAndRefresh() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scriptURL = packageRoot.appendingPathComponent("plugins/com.example.hello-sidecar/bin/run")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: scriptURL.path))

        let requests: [[String: Any]] = [
            [
                "jsonrpc": "2.0",
                "id": 1,
                "method": "search",
                "params": [
                    "mode": "keyword",
                    "keyword": "hello",
                    "query": "Fog Stack",
                    "rawQuery": "hello Fog Stack",
                    "preferences": [
                        "greeting": "Hi",
                        "style": "formal",
                        "uppercase": "true"
                    ],
                    "hostContext": ["hostVersion": "0.6.0"]
                ]
            ],
            [
                "jsonrpc": "2.0",
                "id": 2,
                "method": "execute",
                "params": [
                    "actionId": "hello.echo",
                    "payload": ["text": "HI, FOG STACK."],
                    "preferences": [:]
                ]
            ],
            [
                "jsonrpc": "2.0",
                "id": 3,
                "method": "search",
                "params": [
                    "mode": "keyword",
                    "keyword": "hello",
                    "query": "",
                    "rawQuery": "hello",
                    "preferences": [:],
                    "hostContext": ["hostVersion": "0.6.0"]
                ]
            ],
            [
                "jsonrpc": "2.0",
                "method": "shutdown",
                "params": [:]
            ]
        ]

        var inputData = Data()
        for req in requests {
            inputData.append(try JSONSerialization.data(withJSONObject: req))
            inputData.append(UInt8(ascii: "\n"))
        }

        let process = Process()
        process.executableURL = scriptURL
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        try process.run()
        try stdinPipe.fileHandleForWriting.write(contentsOf: inputData)
        try stdinPipe.fileHandleForWriting.close()

        let outputData = try stdoutPipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let lines = String(decoding: outputData, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        XCTAssertEqual(lines.count, 3)

        let search1 = try JSONDecoder().decode(PluginRPCResponse<PluginSearchResultDTO>.self, from: Data(lines[0].utf8))
        let item1 = try XCTUnwrap(search1.result?.items.first)
        XCTAssertEqual(item1.title, "HI, FOG STACK.")
        XCTAssertEqual(item1.group, "instant")
        XCTAssertEqual(item1.badge?.tint, "green")
        XCTAssertEqual(item1.actions[1].id, "hello.echo")
        XCTAssertEqual(item1.actions[1].refreshesResults, true)

        let exec2 = try JSONDecoder().decode(PluginRPCResponse<PluginExecuteResultDTO>.self, from: Data(lines[1].utf8))
        XCTAssertEqual(exec2.result?.refresh, true)
        XCTAssertTrue(exec2.result?.toast?.contains("第 1 次") == true)

        let search3 = try JSONDecoder().decode(PluginRPCResponse<PluginSearchResultDTO>.self, from: Data(lines[2].utf8))
        let item3 = try XCTUnwrap(search3.result?.items.first)
        XCTAssertEqual(item3.group, "tool")
        XCTAssertTrue(item3.subtitle?.contains("已回调刷新 1 次") == true)
    }
}
