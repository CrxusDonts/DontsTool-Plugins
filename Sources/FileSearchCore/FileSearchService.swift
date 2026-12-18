import DontsToolPluginSDK
import Foundation

public struct FileSearchHit: Sendable, Equatable {
    public let url: URL
    public let score: Double

    public init(url: URL, score: Double) {
        self.url = url
        self.score = score
    }
}

public struct FileSearchResult: Sendable, Equatable {
    public let hits: [FileSearchHit]
    public let timedOut: Bool

    public init(hits: [FileSearchHit], timedOut: Bool) {
        self.hits = hits
        self.timedOut = timedOut
    }

    public var paths: [URL] {
        hits.map(\.url)
    }
}

public enum FileSearchError: LocalizedError, Equatable, Sendable {
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            "Spotlight 检索不可用，请确认系统聚焦索引已开启或按需授予完全磁盘访问权限"
        }
    }
}

public struct FileSearchService: Sendable {
    private let runner: any CommandRunning
    private let searchRoot: URL

    public init(
        runner: any CommandRunning = ProcessCommandRunner(),
        searchRoot: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.runner = runner
        self.searchRoot = searchRoot
    }

    public func search(
        query: String,
        timeout: Duration = .milliseconds(1800),
        searchRoots: [URL]? = nil,
        excludedFolderNames: Set<String> = [],
        maxResults: Int = 12
    ) async throws -> FileSearchResult {
        try Task.checkCancellation()
        let effectiveRoots = (searchRoots?.isEmpty == false) ? searchRoots! : [searchRoot]
        var arguments = ["-name", query]
        for root in effectiveRoots {
            arguments.append(contentsOf: ["-onlyin", root.path])
        }

        let result = try await runner.run(
            executable: "/usr/bin/mdfind",
            arguments: arguments,
            timeout: timeout,
            captureStderr: false
        )
        try Task.checkCancellation()

        if result.output.isEmpty && result.terminationStatus != 0 && !result.timedOut {
            throw FileSearchError.unavailable
        }

        let excludedPrefixes = ["/System/", "/Library/", "/private/", "/Users/Shared/"]
        let normalizedExcludedFolders = Set(excludedFolderNames.map { $0.lowercased() })
        let limit = min(max(maxResults, 1), 50)
        var seen: Set<String> = []
        var hits: [FileSearchHit] = []

        for line in result.output.split(whereSeparator: \.isNewline) {
            let path = String(line)
            guard !path.isEmpty,
                  !excludedPrefixes.contains(where: { path.hasPrefix($0) }),
                  !path.hasSuffix(".app"),
                  !path.contains(".app/") else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let components = url.pathComponents.dropFirst()
            guard components.allSatisfy({ !$0.hasPrefix(".") }) else { continue }
            if !normalizedExcludedFolders.isEmpty,
               components.contains(where: { normalizedExcludedFolders.contains($0.lowercased()) }) {
                continue
            }
            guard seen.insert(url.path).inserted else { continue }

            guard let score = FuzzyMatcher.score(query: query, candidate: url.lastPathComponent) else {
                continue
            }
            hits.append(FileSearchHit(url: url, score: score))
            if hits.count >= 200 { break }
        }

        let top = hits
            .sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
            .prefix(limit)

        return FileSearchResult(hits: Array(top), timedOut: result.timedOut)
    }
}
