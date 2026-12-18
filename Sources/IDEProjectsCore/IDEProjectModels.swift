import Foundation

public enum IDEKind: String, Equatable, Hashable, Sendable, CaseIterable {
    case intellijIDEA = "intellij"
    case openIDEA = "openidea"

    public var shortName: String {
        switch self {
        case .intellijIDEA: "IDEA"
        case .openIDEA: "OpenIDEA"
        }
    }

    public var displayName: String {
        switch self {
        case .intellijIDEA: "IntelliJ IDEA"
        case .openIDEA: "OpenIDEA"
        }
    }
}

public struct IDERecentProject: Equatable, Sendable {
    public let url: URL
    public let name: String
    public let lastOpenedTimestamp: Int64
    public let sourceKind: IDEKind
    public let gitBranch: String?

    public init(
        url: URL,
        name: String,
        lastOpenedTimestamp: Int64 = 0,
        sourceKind: IDEKind = .intellijIDEA,
        gitBranch: String? = nil
    ) {
        self.url = url
        self.name = name
        self.lastOpenedTimestamp = lastOpenedTimestamp
        self.sourceKind = sourceKind
        self.gitBranch = gitBranch
    }
}

public struct IDEApplicationCandidate: Equatable, Sendable {
    public let url: URL
    public let bundleID: String?
    public let name: String

    public init(url: URL, bundleID: String?, name: String) {
        self.url = url
        self.bundleID = bundleID
        self.name = name
    }
}

public struct IDEApplication: Equatable, Sendable {
    public let url: URL
    public let name: String
    public let version: String
    public let configurationPrefix: String
    public let kind: IDEKind

    public init(
        url: URL,
        name: String,
        version: String,
        configurationPrefix: String,
        kind: IDEKind = .intellijIDEA
    ) {
        self.url = url
        self.name = name
        self.version = version
        self.configurationPrefix = configurationPrefix
        self.kind = kind
    }
}

public struct IDEProjectDiscoveryResult: Equatable, Sendable {
    public let installedApplications: [IDEApplication]
    public let projects: [IDERecentProject]
    public let notice: String?

    public var application: IDEApplication? {
        installedApplications.first
    }

    public init(
        application: IDEApplication?,
        projects: [IDERecentProject],
        notice: String?
    ) {
        self.installedApplications = application.map { [$0] } ?? []
        self.projects = projects
        self.notice = notice
    }

    public init(
        installedApplications: [IDEApplication],
        projects: [IDERecentProject],
        notice: String?
    ) {
        self.installedApplications = installedApplications
        self.projects = projects
        self.notice = notice
    }
}

public protocol IDEProjectDiscovering: Sendable {
    func discover(
        applications: [IDEApplicationCandidate],
        manualPath: String?,
        targetKind: IDEKind?
    ) async -> IDEProjectDiscoveryResult
    func isLocalDirectory(_ url: URL) async -> Bool
}

public extension IDEProjectDiscovering {
    func discover(applications: [IDEApplicationCandidate], manualPath: String?) async -> IDEProjectDiscoveryResult {
        await discover(applications: applications, manualPath: manualPath, targetKind: nil)
    }
}

public protocol IDEProjectOpening: Sendable {
    func openProject(at project: URL, using application: URL, kind: IDEKind) async throws
}

public extension IDEProjectOpening {
    func openProject(at project: URL, using application: URL) async throws {
        try await openProject(at: project, using: application, kind: .intellijIDEA)
    }
}
