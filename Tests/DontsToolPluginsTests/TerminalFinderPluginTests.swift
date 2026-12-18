import DontsToolPluginSDK
import Foundation
import TerminalFinderCore
import XCTest

private final class MockTerminalFinderService: TerminalFinderControlling, @unchecked Sendable {
    let installed: [TerminalAppDescriptor]
    let running: [String]
    var finderDir = URL(fileURLWithPath: "/Users/tester/Desktop")
    var terminalDir = URL(fileURLWithPath: "/Users/tester/code/app")
    var openedTerminal: [(URL, String)] = []
    var openedFinder: [URL] = []

    init(installed: [TerminalAppDescriptor], running: [String] = []) {
        self.installed = installed
        self.running = running
    }

    func installedTerminals() -> [TerminalAppDescriptor] { installed }
    func runningTerminalBundleIDs() -> [String] { running }
    func currentFinderDirectory() async throws -> URL { finderDir }
    func currentTerminalDirectory(preferredBundleID: String?) async throws -> URL { terminalDir }
    func openInTerminal(directory: URL, terminalBundleID: String) async throws {
        openedTerminal.append((directory, terminalBundleID))
    }
    func openInFinder(directory: URL) async throws {
        openedFinder.append(directory)
    }
}

final class TerminalFinderPluginTests: XCTestCase {
    func testProcessSnapshotAndShellCandidateSelection() {
        let snapshot = """
          100     1 ??     Ss   /Applications/Ghostty.app/Contents/MacOS/ghostty
          101   100 s001   Ss   -zsh
          102   101 s001   S+   nvim
          200     1 s002   S+   zsh
        """
        let rows = SystemTerminalFinderService.parseProcessSnapshot(snapshot)
        XCTAssertEqual(rows.count, 4)

        let candidates = SystemTerminalFinderService.candidateShellPIDs(underRootPIDs: [100], rows: rows)
        XCTAssertEqual(candidates, [102, 101])

        let ttyCandidates = SystemTerminalFinderService.candidatePIDs(forTTY: "/dev/s001", rows: rows)
        XCTAssertEqual(ttyCandidates, [102, 101])
    }

    func testContextualRankingHostContextDirectPathAndExecute() async throws {
        let ghostty = TerminalAppCatalog.knownTerminals[0].withAppPath("/Applications/Ghostty.app")
        XCTAssertFalse(ghostty.aliases.contains("otty"))
        let warp = TerminalAppCatalog.knownTerminals[1].withAppPath("/Applications/Warp.app")
        let mock = MockTerminalFinderService(installed: [ghostty, warp], running: [ghostty.bundleID])
        let engine = TerminalFinderEngine(service: mock)

        // When Finder is frontmost and Warp is preferred via hostContext
        let finderSearch = await engine.search(PluginSearchParams(
            keyword: "tf",
            query: "",
            frontmostBundleID: TerminalAppCatalog.finderBundleID,
            hostContext: ["preferredTerminalBundleID": warp.bundleID]
        ))
        let finderPrimary = try XCTUnwrap(finderSearch.items.first)
        XCTAssertEqual(finderPrimary.group, "instant")
        XCTAssertEqual(finderPrimary.badge, PluginBadgeDTO(text: "当前访达", tint: "green"))
        XCTAssertTrue(finderPrimary.title.contains("Warp"))
        // Symmetric ⌘↵ / ⌘⇧C copyPath as second action, other terminals moved to ⌘K (index >= 2)
        XCTAssertEqual(finderPrimary.actions[1].id, "tf.finder.copyPath")
        XCTAssertEqual(finderPrimary.actions[2].id, "tf.finderToTerminal.\(ghostty.bundleID)")

        // Non-contextual item stays in "tool" with neutral gray badge
        let nonContextualT2F = try XCTUnwrap(finderSearch.items.first { $0.canonicalKey == "terminal-finder:terminal-to-finder" })
        XCTAssertEqual(nonContextualT2F.group, "tool")
        XCTAssertEqual(nonContextualT2F.badge, PluginBadgeDTO(text: "终端→访达", tint: "gray"))

        // When Ghostty is frontmost
        let termSearch = await engine.search(PluginSearchParams(
            keyword: "tf",
            query: "",
            frontmostBundleID: ghostty.bundleID,
            hostContext: ["preferredTerminalBundleID": warp.bundleID]
        ))
        let termPrimary = try XCTUnwrap(termSearch.items.first)
        XCTAssertEqual(termPrimary.group, "instant")
        XCTAssertEqual(termPrimary.badge, PluginBadgeDTO(text: "当前终端", tint: "green"))
        XCTAssertTrue(termPrimary.title.contains("Ghostty"))
        XCTAssertEqual(termPrimary.actions[1].id, "tf.terminal.copyPath")

        // Direct path argument emits group: "instant", Mist ("sky") badge, and symmetric copyPath
        let directPath = await engine.search(PluginSearchParams(
            keyword: "tf",
            query: "/tmp",
            hostContext: ["preferredTerminalBundleID": ghostty.bundleID]
        ))
        XCTAssertEqual(directPath.items.count, 1)
        XCTAssertEqual(directPath.items.first?.group, "instant")
        XCTAssertEqual(directPath.items.first?.badge, PluginBadgeDTO(text: "目录", tint: "sky"))
        XCTAssertEqual(directPath.items.first?.subtitle, "/tmp")
        XCTAssertEqual(directPath.items.first?.actions[1].id, "tf.openPath.copyPath")

        // Execute Finder -> Terminal
        let f2t = await engine.execute(PluginExecuteParams(
            actionId: "tf.finderToTerminal.\(ghostty.bundleID)",
            payload: ["terminalBundleID": ghostty.bundleID]
        ))
        XCTAssertNil(f2t.error)
        XCTAssertEqual(mock.openedTerminal.first?.0.path, "/Users/tester/Desktop")
        XCTAssertEqual(mock.openedTerminal.first?.1, ghostty.bundleID)

        // Execute new symmetric tf.finder.copyPath returns copy effect
        let copyFinder = await engine.execute(PluginExecuteParams(actionId: "tf.finder.copyPath"))
        XCTAssertNil(copyFinder.error)
        XCTAssertEqual(copyFinder.effect?.kind, "copy")
        XCTAssertEqual(copyFinder.effect?.value, "/Users/tester/Desktop")

        // Execute new symmetric tf.terminal.copyPath returns copy effect
        let copyTerminal = await engine.execute(PluginExecuteParams(actionId: "tf.terminal.copyPath"))
        XCTAssertNil(copyTerminal.error)
        XCTAssertEqual(copyTerminal.effect?.kind, "copy")
        XCTAssertEqual(copyTerminal.effect?.value, "/Users/tester/code/app")

        // Execute Terminal -> Finder
        let t2f = await engine.execute(PluginExecuteParams(
            actionId: "tf.terminalToFinder",
            payload: ["preferredBundleID": ghostty.bundleID]
        ))
        XCTAssertNil(t2f.error)
        XCTAssertEqual(mock.openedFinder.first?.path, "/Users/tester/code/app")
    }
}
