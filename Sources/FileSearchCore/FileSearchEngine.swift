import DontsToolPluginSDK
import Foundation

public struct FileSearchEngine: PluginEngine {
    private let service: FileSearchService
    private let timeout: Duration
    private let directoryValidator: @Sendable (URL) -> Bool

    public init(
        service: FileSearchService = FileSearchService(),
        timeout: Duration = .milliseconds(1800),
        directoryValidator: @escaping @Sendable (URL) -> Bool = { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        }
    ) {
        self.service = service
        self.timeout = timeout
        self.directoryValidator = directoryValidator
    }

    public func search(_ params: PluginSearchParams) async -> PluginSearchResultDTO {
        let query = params.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return PluginSearchResultDTO(items: [])
        }

        let searchRoots = parseSearchRoots(params.preferences["searchScope"])
        let excludedFolders = parseExcludedFolders(params.preferences["excludeFolders"])
        let maxResults = parseMaxResults(params.preferences["maxResults"])

        do {
            let result = try await service.search(
                query: query,
                timeout: timeout,
                searchRoots: searchRoots,
                excludedFolderNames: excludedFolders,
                maxResults: maxResults
            )
            guard !Task.isCancelled else { return PluginSearchResultDTO(items: []) }
            let notice: String? = if result.timedOut {
                result.hits.isEmpty
                    ? "Spotlight 检索超时，请缩小搜索词或在插件设置中配置「搜索范围目录」"
                    : "文件搜索较慢，已显示部分结果"
            } else {
                nil
            }
            return PluginSearchResultDTO(
                items: result.hits.map(makeItem),
                notice: notice
            )
        } catch is CancellationError {
            return PluginSearchResultDTO(items: [])
        } catch {
            guard !Task.isCancelled else { return PluginSearchResultDTO(items: []) }
            return PluginSearchResultDTO(
                items: [],
                notice: "Spotlight 检索不可用，请确认系统聚焦索引已开启或按需授予完全磁盘访问权限"
            )
        }
    }

    private func parseSearchRoots(_ raw: String?) -> [URL]? {
        guard let raw else { return nil }
        var seen: Set<String> = []
        var roots: [URL] = []
        for token in raw.split(separator: ",") {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let expanded = (trimmed as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else { continue }
            let url = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            guard directoryValidator(url), seen.insert(url.path).inserted else { continue }
            roots.append(url)
        }
        return roots.isEmpty ? nil : roots
    }

    private func parseExcludedFolders(_ raw: String?) -> Set<String> {
        guard let raw else { return [] }
        var folders: Set<String> = []
        for token in raw.split(separator: ",") {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                folders.insert(trimmed)
            }
        }
        return folders
    }

    private func parseMaxResults(_ raw: String?) -> Int {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let parsed = Int(raw) else {
            return 12
        }
        return min(max(parsed, 5), 50)
    }

    private func makeItem(_ hit: FileSearchHit) -> PluginSearchItemDTO {
        let path = hit.url.path
        let fileName = hit.url.lastPathComponent
        let actions: [PluginActionDTO] = [
            PluginActionDTO(
                id: "file.open",
                title: "打开",
                symbol: "arrow.up.forward.app",
                presentation: "dismissThenRun",
                effect: PluginActionEffectDTO(
                    kind: PluginActionEffectKind.openFile,
                    value: path,
                    recordUsageKey: path
                )
            ),
            PluginActionDTO(
                id: "file.reveal",
                title: "在访达中显示",
                symbol: "folder",
                presentation: "dismissThenRun",
                effect: PluginActionEffectDTO(
                    kind: PluginActionEffectKind.revealInFinder,
                    value: path
                ),
                fileAction: PluginFileAction.reveal
            ),
            PluginActionDTO(
                id: "file.copyPath",
                title: "复制路径",
                symbol: "doc.on.doc",
                presentation: "dismissThenRun",
                effect: PluginActionEffectDTO(
                    kind: PluginActionEffectKind.copy,
                    value: path,
                    toast: "已复制 \(fileName) 的路径"
                ),
                fileAction: PluginFileAction.copyPath
            ),
            PluginActionDTO(
                id: "file.openInTerminal",
                title: "在终端中打开",
                symbol: "terminal",
                presentation: "openWindow",
                effect: PluginActionEffectDTO(
                    kind: PluginActionEffectKind.openInTerminal,
                    value: path
                )
            )
        ]

        return PluginSearchItemDTO(
            title: fileName,
            subtitle: PathDisplay.parentDirectory(of: hit.url),
            score: hit.score,
            canonicalKey: path,
            group: PluginResultGroup.file,
            icon: PluginIconDTO(kind: "file", value: path),
            actions: actions
        )
    }
}
