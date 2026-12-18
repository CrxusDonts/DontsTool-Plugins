import DontsToolPluginSDK
import Foundation
import IDEProjectsCore
import XCTest

private actor MockIDELauncher: IDEProjectOpening {
    var opened: [(project: URL, app: URL, kind: IDEKind)] = []

    func openProject(at project: URL, using application: URL, kind: IDEKind) async throws {
        opened.append((project, application, kind))
    }
}

final class IDEProjectsPluginTests: XCTestCase {
    func testParseRecentProjectsXMLAndRejectsDTD() throws {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let xml = """
        <application>
          <component name="RecentProjectsManager">
            <option name="additionalInfo">
              <map>
                <entry key="$USER_HOME$/code/alpha">
                  <value>
                    <RecentProjectMetaInfo>
                      <option name="activationTimestamp" value="1000" />
                    </RecentProjectMetaInfo>
                  </value>
                </entry>
                <entry key="$USER_HOME$/code/beta">
                  <value>
                    <RecentProjectMetaInfo>
                      <option name="activationTimestamp" value="2000" />
                      <option name="customProjectName" value="Beta Service" />
                    </RecentProjectMetaInfo>
                  </value>
                </entry>
                <entry key="$USER_HOME$/code/hidden">
                  <value>
                    <RecentProjectMetaInfo hidden="true">
                      <option name="activationTimestamp" value="3000" />
                    </RecentProjectMetaInfo>
                  </value>
                </entry>
              </map>
            </option>
          </component>
        </application>
        """

        let parsed = try IDERecentProjectsParser.parse(Data(xml.utf8), homeDirectory: home)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].name, "Beta Service")
        XCTAssertEqual(parsed[0].url.path, "/Users/tester/code/beta")
        XCTAssertEqual(parsed[1].name, "alpha")
        XCTAssertEqual(parsed[1].url.path, "/Users/tester/code/alpha")

        let xxe = "<!DOCTYPE foo [<!ENTITY xxe \"bar\">]><application/>"
        XCTAssertThrowsError(try IDERecentProjectsParser.parse(Data(xxe.utf8), homeDirectory: home))
    }

    func testDiscoverySearchActionsAndExecute() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("idea-plugin-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let appURL = appsDir.appendingPathComponent("IntelliJ IDEA.app", isDirectory: true)
        try fm.createDirectory(at: appURL.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: appURL.appendingPathComponent("Contents/MacOS/idea"))
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>com.jetbrains.intellij</string>
          <key>CFBundleShortVersionString</key><string>2025.1.2</string>
          <key>CFBundleName</key><string>IntelliJ IDEA</string>
        </dict></plist>
        """
        try Data(plist.utf8).write(to: appURL.appendingPathComponent("Contents/Info.plist"))

        let projA = root.appendingPathComponent("projects/demo-api", isDirectory: true)
        let projB = root.appendingPathComponent("projects/other-web", isDirectory: true)
        try fm.createDirectory(at: projA, withIntermediateDirectories: true)
        try fm.createDirectory(at: projB, withIntermediateDirectories: true)

        let jbDir = root.appendingPathComponent("JetBrains", isDirectory: true)
        let optionsDir = jbDir.appendingPathComponent("IntelliJIdea2025.1/options", isDirectory: true)
        try fm.createDirectory(at: optionsDir, withIntermediateDirectories: true)
        let xml = """
        <application><component name="RecentProjectsManager"><option name="additionalInfo"><map>
          <entry key="\(projA.path)"><value><RecentProjectMetaInfo><option name="activationTimestamp" value="200" /></RecentProjectMetaInfo></value></entry>
          <entry key="\(projB.path)"><value><RecentProjectMetaInfo><option name="activationTimestamp" value="100" /></RecentProjectMetaInfo></value></entry>
        </map></option></component></application>
        """
        try Data(xml.utf8).write(to: optionsDir.appendingPathComponent("recentProjects.xml"))

        let discovery = IDEProjectDiscovery(
            homeDirectory: root,
            jetBrainsDirectory: jbDir,
            applicationRoots: [appsDir],
            includeLaunchServices: false
        )
        let launcher = MockIDELauncher()
        let engine = IDEProjectsEngine(discovery: discovery, launcher: launcher)

        let searchResult = await engine.search(PluginSearchParams(keyword: "idea", query: "demo-api"))
        XCTAssertEqual(searchResult.items.count, 1)
        let item = try XCTUnwrap(searchResult.items.first)
        XCTAssertEqual(item.title, "demo-api")
        XCTAssertEqual(item.subtitle, PathDisplay.abbreviated(projA.standardizedFileURL.path))
        XCTAssertEqual(item.badge, PluginBadgeDTO(text: "2025.1", tint: "gray"))
        XCTAssertEqual(item.score, 3000)
        XCTAssertEqual(item.actions.map(\.id), [
            "idea.project.open",
            "idea.project.reveal",
            "idea.project.copyPath",
            "idea.project.openInTerminal"
        ])
        XCTAssertEqual(item.actions.last?.effect?.kind, "openInTerminal")

        // Execute open action records home entry canonical key for Frecency
        let openAction = try XCTUnwrap(item.actions.first)
        let execResult = await engine.execute(PluginExecuteParams(
            actionId: openAction.id,
            payload: openAction.payload ?? [:]
        ))
        XCTAssertNil(execResult.error)
        XCTAssertEqual(execResult.recordUsageKey, IDEProjectsEngine.entryCanonicalKey)
        let opened = await launcher.opened
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(opened.first?.project.standardizedFileURL.path, projA.standardizedFileURL.path)

        // Manual directory path
        let manualResult = await engine.search(PluginSearchParams(keyword: "idea", query: projB.path))
        XCTAssertEqual(manualResult.items.first?.title, "other-web")

        // Custom IDE path preference works even when default roots are empty
        let customDiscovery = IDEProjectDiscovery(
            homeDirectory: root,
            jetBrainsDirectory: jbDir,
            applicationRoots: [],
            includeLaunchServices: false
        )
        let customEngine = IDEProjectsEngine(discovery: customDiscovery, launcher: launcher)
        let customResult = await customEngine.search(PluginSearchParams(
            keyword: "idea",
            query: "demo-api",
            preferences: ["customAppPath": appURL.path]
        ))
        XCTAssertEqual(customResult.items.first?.title, "demo-api")
        XCTAssertEqual(customResult.items.first?.badge?.text, "2025.1")
    }

    func testParseOpenIDEARecentJSONFiltersMissingAndRemote() throws {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let json = """
        [
          {
            "path": "/Users/tester/code/rust-app",
            "name": "rust-app",
            "openedAtMs": 1766060000000.0,
            "branch": "main",
            "missing": false
          },
          {
            "path": "ssh://dev@example.com/srv/app",
            "name": "remote-app",
            "openedAtMs": 1766069999000.0,
            "branch": "prod",
            "missing": false
          },
          {
            "path": "/Users/tester/code/deleted",
            "name": "deleted",
            "openedAtMs": 1766065000000.0,
            "missing": true
          },
          {
            "path": "~/code/swift-app",
            "name": "",
            "openedAtMs": 1766062000000.0,
            "branch": "feat/fog"
          }
        ]
        """

        let parsed = try IDERecentProjectsParser.parseOpenIDEARecentJSON(Data(json.utf8), homeDirectory: home)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].name, "swift-app")
        XCTAssertEqual(parsed[0].url.path, "/Users/tester/code/swift-app")
        XCTAssertEqual(parsed[0].sourceKind, .openIDEA)
        XCTAssertEqual(parsed[0].gitBranch, "feat/fog")
        XCTAssertEqual(parsed[1].name, "rust-app")
        XCTAssertEqual(parsed[1].gitBranch, "main")
    }

    func testUnifiedIntelliJAndOpenIDEADiscoveryMergingAndCrossLaunch() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("openidea-plugin-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)

        // Fake IntelliJ IDEA.app
        let ideaApp = appsDir.appendingPathComponent("IntelliJ IDEA.app", isDirectory: true)
        try fm.createDirectory(at: ideaApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: ideaApp.appendingPathComponent("Contents/MacOS/idea"))
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>com.jetbrains.intellij</string>
          <key>CFBundleShortVersionString</key><string>2025.2.1</string>
          <key>CFBundleName</key><string>IntelliJ IDEA</string>
        </dict></plist>
        """.utf8).write(to: ideaApp.appendingPathComponent("Contents/Info.plist"))

        // Fake OpenIDEA.app
        let openIDEAApp = appsDir.appendingPathComponent("OpenIDEA.app", isDirectory: true)
        try fm.createDirectory(at: openIDEAApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: openIDEAApp.appendingPathComponent("Contents/MacOS/openidea"))
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>ai.l0ng.openidea</string>
          <key>CFBundleShortVersionString</key><string>0.1.61</string>
          <key>CFBundleExecutable</key><string>openidea</string>
          <key>CFBundleName</key><string>OpenIDEA</string>
        </dict></plist>
        """.utf8).write(to: openIDEAApp.appendingPathComponent("Contents/Info.plist"))

        // Three local projects: shared (newer in OpenIDEA), idea-only, openidea-only
        let sharedProj = root.appendingPathComponent("projects/shared-core", isDirectory: true)
        let ideaOnlyProj = root.appendingPathComponent("projects/java-service", isDirectory: true)
        let openOnlyProj = root.appendingPathComponent("projects/rust-cli", isDirectory: true)
        for dir in [sharedProj, ideaOnlyProj, openOnlyProj] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let jbDir = root.appendingPathComponent("JetBrains", isDirectory: true)
        let jbOptions = jbDir.appendingPathComponent("IntelliJIdea2025.2/options", isDirectory: true)
        try fm.createDirectory(at: jbOptions, withIntermediateDirectories: true)
        try Data("""
        <application><component name="RecentProjectsManager"><option name="additionalInfo"><map>
          <entry key="\(sharedProj.path)"><value><RecentProjectMetaInfo><option name="activationTimestamp" value="1000" /></RecentProjectMetaInfo></value></entry>
          <entry key="\(ideaOnlyProj.path)"><value><RecentProjectMetaInfo><option name="activationTimestamp" value="2500" /></RecentProjectMetaInfo></value></entry>
        </map></option></component></application>
        """.utf8).write(to: jbOptions.appendingPathComponent("recentProjects.xml"))

        let openIDEAConfig = root.appendingPathComponent("ai.l0ng.openidea", isDirectory: true)
        try fm.createDirectory(at: openIDEAConfig, withIntermediateDirectories: true)
        try Data("""
        [
          {"path": "\(sharedProj.path)", "name": "shared-core", "openedAtMs": 3000.0, "branch": "main", "missing": false},
          {"path": "\(openOnlyProj.path)", "name": "rust-cli", "openedAtMs": 2000.0, "branch": "dev", "missing": false}
        ]
        """.utf8).write(to: openIDEAConfig.appendingPathComponent("recent.json"))

        let discovery = IDEProjectDiscovery(
            homeDirectory: root,
            jetBrainsDirectory: jbDir,
            openIDEAConfigDirectory: openIDEAConfig,
            applicationRoots: [appsDir],
            includeLaunchServices: false
        )
        let launcher = MockIDELauncher()
        let engine = IDEProjectsEngine(discovery: discovery, launcher: launcher)

        // 1) Unified `idea` merges & deduplicates, newest first: shared-core (3000, OpenIDEA) > java-service (2500, IDEA) > rust-cli (2000, OpenIDEA)
        let unified = await engine.search(PluginSearchParams(keyword: "idea", query: ""))
        XCTAssertEqual(unified.items.map(\.title), ["shared-core", "java-service", "rust-cli"])
        XCTAssertEqual(unified.items[0].badge, PluginBadgeDTO(text: "OpenIDEA", tint: "sky"))
        XCTAssertTrue(unified.items[0].subtitle?.contains("· main") == true)
        XCTAssertEqual(unified.items[0].actions[0].title, "用 OpenIDEA 打开")
        XCTAssertEqual(unified.items[0].actions[1].id, "idea.project.openAlternate")
        XCTAssertEqual(unified.items[0].actions[1].title, "用 IDEA 打开")
        XCTAssertEqual(unified.items[1].badge, PluginBadgeDTO(text: "IDEA", tint: "gray"))
        XCTAssertEqual(unified.items[1].actions[0].title, "用 IDEA 打开")
        XCTAssertEqual(unified.items[1].actions[1].title, "用 OpenIDEA 打开")

        // 2) `oidea` scopes strictly to OpenIDEA projects
        let openOnly = await engine.search(PluginSearchParams(keyword: "oidea", query: ""))
        XCTAssertEqual(openOnly.items.map(\.title), ["shared-core", "rust-cli"])

        // 3) preferredIDE=openidea makes OpenIDEA the primary action even for java-service
        let preferOpen = await engine.search(PluginSearchParams(
            keyword: "idea",
            query: "java-service",
            preferences: ["preferredIDE": "openidea"]
        ))
        XCTAssertEqual(preferOpen.items.first?.actions.first?.title, "用 OpenIDEA 打开")

        // 4) Execute primary (OpenIDEA) and alternate (IDEA) passes exact IDEKind to launcher
        let primaryAction = try XCTUnwrap(unified.items[0].actions[0])
        let altAction = try XCTUnwrap(unified.items[0].actions[1])
        let res1 = await engine.execute(PluginExecuteParams(actionId: primaryAction.id, payload: primaryAction.payload ?? [:]))
        let res2 = await engine.execute(PluginExecuteParams(actionId: altAction.id, payload: altAction.payload ?? [:]))
        XCTAssertNil(res1.error)
        XCTAssertNil(res2.error)
        let launched = await launcher.opened
        XCTAssertEqual(launched.count, 2)
        XCTAssertEqual(launched[0].kind, .openIDEA)
        XCTAssertEqual(launched[1].kind, .intellijIDEA)

        // 5) customOpenIDEAPath preference works when default roots are empty
        let customDiscovery = IDEProjectDiscovery(
            homeDirectory: root,
            jetBrainsDirectory: jbDir,
            openIDEAConfigDirectory: openIDEAConfig,
            applicationRoots: [],
            includeLaunchServices: false
        )
        let customEngine = IDEProjectsEngine(discovery: customDiscovery, launcher: launcher)
        let customOpenResult = await customEngine.search(PluginSearchParams(
            keyword: "oidea",
            query: "rust-cli",
            preferences: ["customOpenIDEAPath": openIDEAApp.path]
        ))
        XCTAssertEqual(customOpenResult.items.first?.title, "rust-cli")
        XCTAssertEqual(customOpenResult.items.first?.badge, PluginBadgeDTO(text: "0.1.61", tint: "gray"))
    }
}
