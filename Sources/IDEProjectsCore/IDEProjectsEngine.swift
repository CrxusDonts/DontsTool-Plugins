import DontsToolPluginSDK
import Foundation

public actor IDEProjectsEngine: PluginEngine {
    public static let entryCanonicalKey = "idea-project:entry"
    private static let openIDEAKeywords: Set<String> = ["oidea", "openidea"]

    private let discovery: any IDEProjectDiscovering
    private let launcher: any IDEProjectOpening
    private let extraApplications: [IDEApplicationCandidate]

    public init(
        discovery: any IDEProjectDiscovering = IDEProjectDiscovery(),
        launcher: any IDEProjectOpening = SystemIDEProjectLauncher(),
        extraApplications: [IDEApplicationCandidate] = []
    ) {
        self.discovery = discovery
        self.launcher = launcher
        self.extraApplications = extraApplications
    }

    public func search(_ params: PluginSearchParams) async -> PluginSearchResultDTO {
        let keyword = params.keyword?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "idea"
        let targetKind: IDEKind? = Self.openIDEAKeywords.contains(keyword) ? .openIDEA : nil
        let preferredKind = parsePreferredIDE(params.preferences["preferredIDE"])

        let query = params.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let manual = query.hasPrefix("/") || query.hasPrefix("~") || query.contains("://")

        var candidates = extraApplications
        if let customOpenIDEA = candidateFromPreference(params.preferences["customOpenIDEAPath"]) {
            candidates.insert(customOpenIDEA, at: 0)
        }
        if let customIDEA = candidateFromPreference(params.preferences["customAppPath"]) {
            candidates.insert(customIDEA, at: 0)
        }

        let result = await discovery.discover(
            applications: candidates,
            manualPath: manual ? query : nil,
            targetKind: targetKind
        )
        guard !Task.isCancelled else { return PluginSearchResultDTO(items: []) }

        let installedApps = result.installedApplications
        let activeApps = targetKind.map { kind in installedApps.filter { $0.kind == kind } } ?? installedApps
        guard !activeApps.isEmpty else {
            let fallbackMessage = targetKind == .openIDEA ? "未找到 OpenIDEA" : "未找到 IntelliJ IDEA 或 OpenIDEA"
            let message = result.notice ?? fallbackMessage
            return PluginSearchResultDTO(
                items: [hintItem(message, keyword: keyword, targetKind: targetKind)],
                notice: result.notice
            )
        }

        let scored = result.projects.enumerated().compactMap { offset, project -> (IDERecentProject, Double)? in
            if query.isEmpty || manual {
                return (project, 1500 - Double(offset))
            }
            guard let best = [project.name, project.url.lastPathComponent, project.url.path]
                .compactMap({ FuzzyMatcher.score(query: query, candidate: $0) })
                .max() else {
                return nil
            }
            let exact = project.name.compare(query, options: .caseInsensitive) == .orderedSame
                || project.url.lastPathComponent.compare(query, options: .caseInsensitive) == .orderedSame
            return (project, exact ? 3000 : min(best, 2500))
        }.sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            if $0.0.lastOpenedTimestamp != $1.0.lastOpenedTimestamp {
                return $0.0.lastOpenedTimestamp > $1.0.lastOpenedTimestamp
            }
            return $0.0.url.path < $1.0.url.path
        }

        guard !scored.isEmpty else {
            let message = result.notice ?? (query.isEmpty
                ? "暂无可打开的最近项目；可输入完整项目目录"
                : "没有匹配的项目；可输入完整项目目录")
            return PluginSearchResultDTO(
                items: [hintItem(message, keyword: keyword, targetKind: targetKind)],
                notice: result.notice
            )
        }

        let hasMultipleIDEs = installedApps.count > 1
        let items = scored.prefix(30).map { project, score in
            let primary = resolvePrimaryApplication(
                for: project,
                installedApps: installedApps,
                targetKind: targetKind,
                preferredKind: preferredKind
            ) ?? activeApps[0]
            let secondary = installedApps.first { $0.kind != primary.kind }
            return makeProjectItem(
                project,
                primaryApplication: primary,
                secondaryApplication: secondary,
                showsIDEKindBadge: hasMultipleIDEs,
                score: score
            )
        }
        return PluginSearchResultDTO(items: items, notice: result.notice)
    }

    public func execute(_ params: PluginExecuteParams) async -> PluginExecuteResultDTO {
        switch params.actionId {
        case "idea.project.open", "idea.project.openAlternate":
            guard let projectPath = params.payload["projectPath"], !projectPath.isEmpty,
                  let applicationPath = params.payload["applicationPath"], !applicationPath.isEmpty else {
                return PluginExecuteResultDTO(error: "缺少项目路径或 IDE 应用路径")
            }
            let kind = params.payload["ideKind"].flatMap(IDEKind.init(rawValue:)) ?? .intellijIDEA
            let projectURL = URL(fileURLWithPath: projectPath, isDirectory: true).standardizedFileURL
            let appURL = URL(fileURLWithPath: applicationPath).standardizedFileURL
            let isLocal = await discovery.isLocalDirectory(projectURL)
            guard isLocal else {
                return PluginExecuteResultDTO(error: "项目目录不存在或不是本地目录")
            }
            do {
                try await launcher.openProject(at: projectURL, using: appURL, kind: kind)
                return PluginExecuteResultDTO(
                    effect: PluginActionEffectDTO(kind: "none"),
                    recordUsageKey: Self.entryCanonicalKey
                )
            } catch {
                return PluginExecuteResultDTO(error: "无法用 \(kind.shortName) 打开项目：\(error.localizedDescription)")
            }

        default:
            return PluginExecuteResultDTO(error: "未知操作：\(params.actionId)")
        }
    }

    // MARK: - Helpers

    private func candidateFromPreference(_ raw: String?) -> IDEApplicationCandidate? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        let displayName = url.deletingPathExtension().lastPathComponent
        return IDEApplicationCandidate(url: url, bundleID: nil, name: displayName)
    }

    private func parsePreferredIDE(_ raw: String?) -> IDEKind? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "intellij", "idea": .intellijIDEA
        case "openidea", "oidea": .openIDEA
        default: nil
        }
    }

    private func resolvePrimaryApplication(
        for project: IDERecentProject,
        installedApps: [IDEApplication],
        targetKind: IDEKind?,
        preferredKind: IDEKind?
    ) -> IDEApplication? {
        if let targetKind, let exact = installedApps.first(where: { $0.kind == targetKind }) {
            return exact
        }
        if let preferredKind, let preferred = installedApps.first(where: { $0.kind == preferredKind }) {
            return preferred
        }
        if let sourceMatch = installedApps.first(where: { $0.kind == project.sourceKind }) {
            return sourceMatch
        }
        return installedApps.first
    }

    private func makeProjectItem(
        _ project: IDERecentProject,
        primaryApplication: IDEApplication,
        secondaryApplication: IDEApplication?,
        showsIDEKindBadge: Bool,
        score: Double
    ) -> PluginSearchItemDTO {
        let key = "idea-project:\(project.url.path)"
        var actions: [PluginActionDTO] = [
            PluginActionDTO(
                id: "idea.project.open",
                title: "用 \(primaryApplication.kind.shortName) 打开",
                symbol: "arrow.up.forward.app",
                presentation: "openWindow",
                callback: true,
                payload: [
                    "projectPath": project.url.path,
                    "applicationPath": primaryApplication.url.path,
                    "ideKind": primaryApplication.kind.rawValue
                ]
            )
        ]

        if let secondaryApplication {
            actions.append(PluginActionDTO(
                id: "idea.project.openAlternate",
                title: "用 \(secondaryApplication.kind.shortName) 打开",
                symbol: "arrow.triangle.2.circlepath",
                presentation: "openWindow",
                callback: true,
                payload: [
                    "projectPath": project.url.path,
                    "applicationPath": secondaryApplication.url.path,
                    "ideKind": secondaryApplication.kind.rawValue
                ]
            ))
        }

        actions.append(contentsOf: [
            PluginActionDTO(
                id: "idea.project.reveal",
                title: "在访达中显示",
                symbol: "folder",
                presentation: "dismissThenRun",
                effect: PluginActionEffectDTO(
                    kind: "revealInFinder",
                    value: project.url.path,
                    recordUsageKey: Self.entryCanonicalKey
                )
            ),
            PluginActionDTO(
                id: "idea.project.copyPath",
                title: "复制路径",
                symbol: "doc.on.doc",
                presentation: "dismissThenRun",
                effect: PluginActionEffectDTO(
                    kind: "copy",
                    value: project.url.path,
                    toast: "已复制路径",
                    recordUsageKey: Self.entryCanonicalKey
                )
            ),
            PluginActionDTO(
                id: "idea.project.openInTerminal",
                title: "在终端中打开",
                symbol: "terminal",
                presentation: "openWindow",
                effect: PluginActionEffectDTO(
                    kind: "openInTerminal",
                    value: project.url.path,
                    recordUsageKey: Self.entryCanonicalKey
                )
            )
        ])

        let abbreviatedPath = PathDisplay.abbreviated(project.url.path)
        let subtitle: String = if let branch = project.gitBranch, !branch.isEmpty {
            "\(abbreviatedPath) · \(branch)"
        } else {
            abbreviatedPath
        }

        let badge: PluginBadgeDTO = if showsIDEKindBadge {
            PluginBadgeDTO(
                text: primaryApplication.kind.shortName,
                tint: primaryApplication.kind == .openIDEA ? PluginTint.mist : PluginTint.gray
            )
        } else {
            PluginBadgeDTO(text: primaryApplication.version, tint: PluginTint.gray)
        }

        return PluginSearchItemDTO(
            title: project.name,
            subtitle: subtitle,
            score: score,
            canonicalKey: key,
            group: PluginResultGroup.tool,
            icon: PluginIconDTO(kind: "application", value: primaryApplication.url.path),
            badge: badge,
            actions: actions
        )
    }

    private func hintItem(_ message: String, keyword: String, targetKind: IDEKind?) -> PluginSearchItemDTO {
        PluginSearchItemDTO(
            title: targetKind == .openIDEA ? "OpenIDEA 项目" : "IDEA 项目",
            subtitle: message,
            score: 1000,
            canonicalKey: "idea-project:hint",
            keyword: keyword,
            group: PluginResultGroup.tool,
            icon: PluginIconDTO(kind: "symbol", value: "folder", tint: PluginTint.mist),
            actions: [
                PluginActionDTO(
                    id: "idea.project.hint",
                    title: "提示",
                    symbol: "info.circle",
                    presentation: "keepPanelOpen",
                    effect: PluginActionEffectDTO(kind: "toast", value: message),
                    refreshesResults: false
                )
            ]
        )
    }
}
