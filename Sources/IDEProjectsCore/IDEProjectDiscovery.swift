import AppKit
import Foundation

public actor IDEProjectDiscovery: IDEProjectDiscovering {
    public static let intellijBundleIDs: Set<String> = [
        "com.jetbrains.intellij",
        "com.jetbrains.intellij.ce"
    ]
    public static let openIDEABundleID = "ai.l0ng.openidea"

    private let homeDirectory: URL
    private let jetBrainsDirectory: URL
    private let openIDEAConfigDirectory: URL
    private let applicationRoots: [URL]
    private let includeLaunchServices: Bool
    private var historyCache: [URL: HistorySnapshot] = [:]
    private var applicationCache: [URL: (FileStamp, IDEApplication)] = [:]

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        jetBrainsDirectory: URL? = nil,
        openIDEAConfigDirectory: URL? = nil,
        applicationRoots: [URL]? = nil,
        includeLaunchServices: Bool = true
    ) {
        self.homeDirectory = homeDirectory
        self.jetBrainsDirectory = jetBrainsDirectory
            ?? homeDirectory.appendingPathComponent("Library/Application Support/JetBrains", isDirectory: true)
        if let openIDEAConfigDirectory {
            self.openIDEAConfigDirectory = openIDEAConfigDirectory
        } else if let envDir = ProcessInfo.processInfo.environment["OPENIDEA_CONFIG_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !envDir.isEmpty {
            let expanded = (envDir as NSString).expandingTildeInPath
            self.openIDEAConfigDirectory = URL(fileURLWithPath: expanded, isDirectory: true)
        } else {
            self.openIDEAConfigDirectory = homeDirectory.appendingPathComponent(
                "Library/Application Support/\(Self.openIDEABundleID)",
                isDirectory: true
            )
        }
        self.applicationRoots = applicationRoots ?? [
            homeDirectory.appendingPathComponent("Applications", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications/JetBrains Toolbox", isDirectory: true),
            URL(fileURLWithPath: "/Applications", isDirectory: true)
        ]
        self.includeLaunchServices = includeLaunchServices
    }

    public func discover(
        applications: [IDEApplicationCandidate],
        manualPath: String?,
        targetKind: IDEKind?
    ) async -> IDEProjectDiscoveryResult {
        var allCandidates = applications

        if includeLaunchServices {
            let lsCandidates = await MainActor.run { Self.launchServicesCandidates() }
            allCandidates.append(contentsOf: lsCandidates)
        }

        let fallbackNames = [
            "IntelliJ IDEA.app",
            "IntelliJ IDEA CE.app",
            "IntelliJ IDEA Community Edition.app",
            "IntelliJ IDEA Ultimate.app",
            "OpenIDEA.app"
        ]
        let fallback = applicationRoots.flatMap { root in
            fallbackNames.map {
                IDEApplicationCandidate(
                    url: root.appendingPathComponent($0),
                    bundleID: nil,
                    name: $0.replacingOccurrences(of: ".app", with: "")
                )
            }
        }
        allCandidates.append(contentsOf: fallback)

        var seenPaths: Set<String> = []
        var uniqueCandidates: [IDEApplicationCandidate] = []
        for candidate in allCandidates {
            let normalized = candidate.url.standardizedFileURL.path
            if seenPaths.insert(normalized).inserted {
                uniqueCandidates.append(candidate)
            }
        }

        let allInstalled = uniqueCandidates.compactMap(application)
        let bestByKind = selectBestApplicationPerKind(allInstalled)
        let filteredApps: [IDEApplication] = if let targetKind {
            bestByKind.filter { $0.kind == targetKind }
        } else {
            bestByKind
        }

        guard !filteredApps.isEmpty else {
            let missingMessage: String = switch targetKind {
            case .openIDEA: "未找到 OpenIDEA，请先安装或在插件设置中指定路径"
            case .intellijIDEA: "未找到 IntelliJ IDEA，请先安装"
            case nil: "未找到 IntelliJ IDEA 或 OpenIDEA，请先安装"
            }
            return IDEProjectDiscoveryResult(
                installedApplications: bestByKind,
                projects: [],
                notice: missingMessage
            )
        }

        if let manualPath {
            guard let url = IDERecentProjectsParser.localURL(manualPath, homeDirectory: homeDirectory),
                  localDirectory(url) else {
                return IDEProjectDiscoveryResult(
                    installedApplications: bestByKind,
                    projects: [],
                    notice: "请输入已存在的本地项目目录；不支持远程路径"
                )
            }
            let primaryKind = filteredApps.first?.kind ?? .intellijIDEA
            return IDEProjectDiscoveryResult(
                installedApplications: bestByKind,
                projects: [IDERecentProject(url: url, name: url.lastPathComponent, sourceKind: primaryKind)],
                notice: nil
            )
        }

        var mergedByPath: [String: IDERecentProject] = [:]
        var notices: [String] = []

        for app in filteredApps {
            let snapshot: HistorySnapshot
            switch app.kind {
            case .intellijIDEA:
                let historyURL = jetBrainsDirectory
                    .appendingPathComponent("\(app.configurationPrefix)\(app.version)/options/recentProjects.xml")
                snapshot = readJetBrainsHistory(historyURL)
            case .openIDEA:
                let historyURL = openIDEAConfigDirectory.appendingPathComponent("recent.json")
                snapshot = readOpenIDEAHistory(historyURL)
            }

            if let notice = snapshot.notice {
                notices.append(notice)
            }

            for project in snapshot.projects where localDirectory(project.url) {
                let key = project.url.standardizedFileURL.path
                if let existing = mergedByPath[key] {
                    if project.lastOpenedTimestamp > existing.lastOpenedTimestamp {
                        mergedByPath[key] = IDERecentProject(
                            url: project.url,
                            name: project.name,
                            lastOpenedTimestamp: project.lastOpenedTimestamp,
                            sourceKind: project.sourceKind,
                            gitBranch: project.gitBranch ?? existing.gitBranch
                        )
                    } else if existing.gitBranch == nil, let branch = project.gitBranch {
                        mergedByPath[key] = IDERecentProject(
                            url: existing.url,
                            name: existing.name,
                            lastOpenedTimestamp: existing.lastOpenedTimestamp,
                            sourceKind: existing.sourceKind,
                            gitBranch: branch
                        )
                    }
                } else {
                    mergedByPath[key] = project
                }
            }
        }

        let sortedProjects = mergedByPath.values.sorted {
            if $0.lastOpenedTimestamp != $1.lastOpenedTimestamp {
                return $0.lastOpenedTimestamp > $1.lastOpenedTimestamp
            }
            return $0.url.path < $1.url.path
        }

        let notice = sortedProjects.isEmpty ? notices.first : nil
        return IDEProjectDiscoveryResult(
            installedApplications: bestByKind,
            projects: sortedProjects,
            notice: notice
        )
    }

    public func isLocalDirectory(_ url: URL) async -> Bool {
        localDirectory(url)
    }

    private func selectBestApplicationPerKind(_ apps: [IDEApplication]) -> [IDEApplication] {
        var result: [IDEApplication] = []
        for kind in [IDEKind.intellijIDEA, IDEKind.openIDEA] {
            let matching = apps.filter { $0.kind == kind }.sorted {
                let comparison = $0.version.compare($1.version, options: .numeric)
                if comparison != .orderedSame { return comparison == .orderedDescending }
                return $0.url.path < $1.url.path
            }
            if let best = matching.first {
                result.append(best)
            }
        }
        return result
    }

    @MainActor
    private static func launchServicesCandidates() -> [IDEApplicationCandidate] {
        let bundleIDs = ["com.jetbrains.intellij", "com.jetbrains.intellij.ce", openIDEABundleID]
        var result: [IDEApplicationCandidate] = []
        for bundleID in bundleIDs {
            for url in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID) {
                let name = url.deletingPathExtension().lastPathComponent
                result.append(IDEApplicationCandidate(url: url, bundleID: bundleID, name: name))
            }
        }
        return result
    }

    private func localDirectory(_ url: URL) -> Bool {
        guard url.isFileURL, url.host == nil || url.host == "", !url.path.hasPrefix("//") else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return false
        }
        let freshURL = URL(fileURLWithPath: url.path, isDirectory: true)
        guard let values = try? freshURL.resourceValues(forKeys: [.volumeIsLocalKey]) else { return false }
        return values.volumeIsLocal != false
    }

    private func application(_ candidate: IDEApplicationCandidate) -> IDEApplication? {
        let infoURL = candidate.url.appendingPathComponent("Contents/Info.plist")
        guard let stamp = FileStamp(infoURL) else {
            return nil
        }
        if let cached = applicationCache[candidate.url], cached.0 == stamp {
            return cached.1
        }
        guard let data = try? Data(contentsOf: infoURL),
              data.count <= 1024 * 1024,
              let info = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String else {
            return nil
        }

        let displayName = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? candidate.name

        if Self.intellijBundleIDs.contains(bundleID) {
            guard FileManager.default.fileExists(atPath: candidate.url.appendingPathComponent("Contents/MacOS/idea").path),
                  let rawVersion = info["CFBundleShortVersionString"] as? String else {
                return nil
            }
            let parts = rawVersion.split(separator: ".")
            guard parts.count >= 2, Int(parts[0]) != nil, Int(parts[1]) != nil else { return nil }
            let app = IDEApplication(
                url: candidate.url.standardizedFileURL,
                name: displayName,
                version: "\(parts[0]).\(parts[1])",
                configurationPrefix: bundleID == "com.jetbrains.intellij.ce" ? "IdeaIC" : "IntelliJIdea",
                kind: .intellijIDEA
            )
            applicationCache[candidate.url] = (stamp, app)
            return app
        }

        if bundleID == Self.openIDEABundleID {
            let executableName = (info["CFBundleExecutable"] as? String) ?? "openidea"
            guard FileManager.default.fileExists(
                atPath: candidate.url.appendingPathComponent("Contents/MacOS/\(executableName)").path
            ) else {
                return nil
            }
            let rawVersion = (info["CFBundleShortVersionString"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let version = (rawVersion?.isEmpty == false) ? rawVersion! : "OpenIDEA"
            let app = IDEApplication(
                url: candidate.url.standardizedFileURL,
                name: displayName,
                version: version,
                configurationPrefix: Self.openIDEABundleID,
                kind: .openIDEA
            )
            applicationCache[candidate.url] = (stamp, app)
            return app
        }

        return nil
    }

    private func readJetBrainsHistory(_ url: URL) -> HistorySnapshot {
        readHistoryFile(
            url,
            missingNotice: "当前 IDEA 版本还没有最近项目，可输入 idea 后加完整项目目录",
            errorNotice: "IDEA 最近项目记录暂时无法读取，请稍后重试或输入完整项目目录"
        ) { data in
            try IDERecentProjectsParser.parse(data, homeDirectory: homeDirectory)
        }
    }

    private func readOpenIDEAHistory(_ url: URL) -> HistorySnapshot {
        readHistoryFile(
            url,
            missingNotice: "OpenIDEA 还没有最近项目，可输入 oidea 后加完整项目目录",
            errorNotice: "OpenIDEA 最近项目记录暂时无法读取，请稍后重试或输入完整项目目录"
        ) { data in
            try IDERecentProjectsParser.parseOpenIDEARecentJSON(data, homeDirectory: homeDirectory)
        }
    }

    private func readHistoryFile(
        _ url: URL,
        missingNotice: String,
        errorNotice: String,
        parse: (Data) throws -> [IDERecentProject]
    ) -> HistorySnapshot {
        let previous = historyCache[url]
        guard let stamp = FileStamp(url) else {
            return HistorySnapshot(stamp: nil, projects: [], notice: missingNotice)
        }
        if previous?.stamp == stamp {
            return previous!
        }
        do {
            guard stamp.size <= IDERecentProjectsParser.maximumDocumentSize else {
                throw HistoryError.invalidSnapshot
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: IDERecentProjectsParser.maximumDocumentSize + 1) ?? Data()
            guard FileStamp(url) == stamp else {
                throw HistoryError.invalidSnapshot
            }
            let projects = try parse(data)
            let snapshot = HistorySnapshot(stamp: stamp, projects: projects, notice: nil)
            historyCache[url] = snapshot
            return snapshot
        } catch {
            let snapshot = HistorySnapshot(
                stamp: stamp,
                projects: previous?.projects ?? [],
                notice: errorNotice
            )
            historyCache[url] = snapshot
            return snapshot
        }
    }

    private struct HistorySnapshot {
        let stamp: FileStamp?
        let projects: [IDERecentProject]
        let notice: String?
    }

    private enum HistoryError: Error {
        case invalidSnapshot
    }

    private struct FileStamp: Equatable {
        let size: Int
        let modified: Date
        let inode: UInt64

        init?(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attributes[.size] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date,
                  let inode = attributes[.systemFileNumber] as? NSNumber else {
                return nil
            }
            self.size = size.intValue
            self.modified = modified
            self.inode = inode.uint64Value
        }
    }
}
