import AppKit
import Foundation

public struct SystemIDEProjectLauncher: IDEProjectOpening {
    public init() {}

    public func openProject(at project: URL, using application: URL, kind: IDEKind) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true

        switch kind {
        case .intellijIDEA:
            configuration.createsNewApplicationInstance = true
            configuration.arguments = [project.path]
            _ = try await NSWorkspace.shared.openApplication(at: application, configuration: configuration)
        case .openIDEA:
            // OpenIDEA 注册了 public.folder 并在 macOS 通过 Tauri RunEvent::Opened { urls } 处理打开目录，
            // 使用 open(_:withApplicationAt:) 在冷启动和热复用单实例场景下都能正确唤起并打开对应工程。
            _ = try await NSWorkspace.shared.open(
                [project],
                withApplicationAt: application,
                configuration: configuration
            )
        }
    }
}
