import DontsToolPluginSDK
import Foundation

public struct OCRPluginEngine: PluginEngine {
    public static let entryCanonicalKey = "plugin.com.donts.ocr.home"

    public init() {}

    public func search(_ params: PluginSearchParams) async -> PluginSearchResultDTO {
        let query = params.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let status = OCRHostStatus(hostContext: params.hostContext)
        let defaultEngine = normalizedEngine(params.preferences["defaultEngine"])
        let defaultMode = normalizedMode(params.preferences["defaultMode"])
        let autoCopy = normalizedAutoCopy(params.preferences["autoCopy"])

        // 1) 用户输入本地图片路径（支持拖拽路径或 ~/... / /...）
        if isLikelyFilePath(query) {
            return PluginSearchResultDTO(
                items: filePathItems(
                    path: query,
                    defaultEngine: defaultEngine,
                    defaultMode: defaultMode,
                    status: status,
                    autoCopy: autoCopy
                )
            )
        }

        // 2) 构建标准 OCR 动作列表，按 defaultEngine 决定首位引擎顺序
        let aiCandidate: (item: PluginSearchItemDTO, aliases: [String]) = (
            makeClipboardAIItem(
                mode: defaultMode,
                status: status,
                autoCopy: autoCopy,
                score: defaultEngine == "local" ? 3350 : 3400
            ),
            ["ai", "clip", "clipboard", "paste", "text", "剪贴板", "粘贴", "截图", "提取", "文字", "识图"]
        )
        let localCandidate: (item: PluginSearchItemDTO, aliases: [String]) = (
            makeClipboardLocalItem(
                autoCopy: autoCopy,
                score: defaultEngine == "local" ? 3450 : 3300
            ),
            ["local", "vision", "offline", "fast", "本地", "离线", "快速", "秒识", "剪贴板"]
        )
        let primaryEngineCandidates = defaultEngine == "local"
            ? [localCandidate, aiCandidate]
            : [aiCandidate, localCandidate]

        let allCandidates: [(item: PluginSearchItemDTO, aliases: [String])] = primaryEngineCandidates + [
            (
                makeClipboardMarkdownItem(status: status, autoCopy: autoCopy, score: 3200),
                ["md", "markdown", "table", "latex", "code", "表格", "公式", "代码", "还原"]
            ),
            (
                makeClipboardTranslateItem(status: status, autoCopy: autoCopy, score: 3100),
                ["tr", "translate", "翻译", "识图翻译", "中译英", "英译中"]
            ),
            (
                makeCaptureItem(engine: defaultEngine, mode: defaultMode, status: status, autoCopy: autoCopy, score: 3000),
                ["capture", "shot", "screen", "crop", "框选", "截屏", "截图", "选区"]
            ),
            (
                makeEmptyWorkspaceItem(engine: defaultEngine, mode: defaultMode, status: status, autoCopy: autoCopy, score: 2900),
                ["window", "studio", "open", "工作台", "窗口", "打开", "拖入"]
            )
        ]

        if query.isEmpty {
            return PluginSearchResultDTO(items: allCandidates.map(\.item))
        }

        let lowered = query.lowercased()
        let filtered = allCandidates.filter { candidate in
            candidate.item.title.lowercased().contains(lowered)
                || (candidate.item.subtitle?.lowercased().contains(lowered) ?? false)
                || candidate.aliases.contains { $0.lowercased().contains(lowered) }
        }
        return PluginSearchResultDTO(items: (filtered.isEmpty ? allCandidates : filtered).map(\.item))
    }

    // MARK: - Items

    private func makeClipboardAIItem(
        mode: String,
        status: OCRHostStatus,
        autoCopy: Bool,
        score: Double
    ) -> PluginSearchItemDTO {
        PluginSearchItemDTO(
            title: "AI 识别剪贴板截图",
            subtitle: status.aiSubtitle,
            score: score,
            canonicalKey: "ocr:clipboard.ai",
            group: PluginResultGroup.tool,
            icon: PluginIconDTO(kind: "symbol", value: "sparkles", tint: PluginTint.mist),
            badge: status.aiBadge,
            actions: [
                PluginActionDTO(
                    id: "ocr.clipboard.ai.text",
                    title: "提取文字（AI 视觉）",
                    symbol: "sparkles",
                    presentation: "openWindow",
                    callback: false,
                    effect: makeOpenOCREffect(source: "clipboard", engine: "ai", mode: mode, autoCopy: autoCopy)
                ),
                PluginActionDTO(
                    id: "ocr.clipboard.ai.markdown",
                    title: "还原 Markdown（表格 / 公式 / 代码）",
                    symbol: "doc.richtext",
                    presentation: "openWindow",
                    callback: false,
                    effect: makeOpenOCREffect(source: "clipboard", engine: "ai", mode: "markdown", autoCopy: autoCopy)
                ),
                PluginActionDTO(
                    id: "ocr.clipboard.ai.translate",
                    title: "识图并翻译",
                    symbol: "character.bubble",
                    presentation: "openWindow",
                    callback: false,
                    effect: makeOpenOCREffect(source: "clipboard", engine: "ai", mode: "translate", autoCopy: autoCopy)
                )
            ]
        )
    }

    private func makeClipboardLocalItem(autoCopy: Bool, score: Double) -> PluginSearchItemDTO {
        PluginSearchItemDTO(
            title: "本地快速识字（剪贴板离线）",
            subtitle: "Apple Vision · 零延迟离线提取并自动复制，截图不出本机",
            score: score,
            canonicalKey: "ocr:clipboard.local",
            group: PluginResultGroup.tool,
            icon: PluginIconDTO(kind: "symbol", value: "bolt.fill", tint: PluginTint.sage),
            badge: PluginBadgeDTO(text: "离线", tint: PluginTint.sage),
            actions: [
                PluginActionDTO(
                    id: "ocr.clipboard.local.quick",
                    title: "立即识字并复制",
                    symbol: "bolt.fill",
                    presentation: "dismissThenRun",
                    callback: false,
                    effect: makeOpenOCREffect(
                        source: "clipboard",
                        engine: "local",
                        mode: "text",
                        autoCopy: autoCopy,
                        immediateCopyOnly: true
                    )
                ),
                PluginActionDTO(
                    id: "ocr.clipboard.local.window",
                    title: "在 OCR 工作台打开",
                    symbol: "macwindow",
                    presentation: "openWindow",
                    callback: false,
                    effect: makeOpenOCREffect(
                        source: "clipboard",
                        engine: "local",
                        mode: "text",
                        autoCopy: autoCopy,
                        immediateCopyOnly: false
                    )
                )
            ]
        )
    }

    private func makeClipboardMarkdownItem(
        status: OCRHostStatus,
        autoCopy: Bool,
        score: Double
    ) -> PluginSearchItemDTO {
        PluginSearchItemDTO(
            title: "AI 还原 Markdown（剪贴板截图）",
            subtitle: status.isConfigured
                ? "还原表格、LaTeX 公式与代码块 · \(status.aiSubtitle)"
                : status.aiSubtitle,
            score: score,
            canonicalKey: "ocr:clipboard.markdown",
            group: PluginResultGroup.tool,
            icon: PluginIconDTO(kind: "symbol", value: "doc.richtext", tint: PluginTint.gray),
            badge: PluginBadgeDTO(text: "Markdown", tint: PluginTint.gray),
            actions: [
                PluginActionDTO(
                    id: "ocr.clipboard.markdown",
                    title: "还原 Markdown",
                    symbol: "doc.richtext",
                    presentation: "openWindow",
                    callback: false,
                    effect: makeOpenOCREffect(source: "clipboard", engine: "ai", mode: "markdown", autoCopy: autoCopy)
                )
            ]
        )
    }

    private func makeClipboardTranslateItem(
        status: OCRHostStatus,
        autoCopy: Bool,
        score: Double
    ) -> PluginSearchItemDTO {
        PluginSearchItemDTO(
            title: "AI 识图并翻译（剪贴板截图）",
            subtitle: status.isConfigured
                ? "提取图片文字并翻译为目标语言 · \(status.aiSubtitle)"
                : status.aiSubtitle,
            score: score,
            canonicalKey: "ocr:clipboard.translate",
            group: PluginResultGroup.tool,
            icon: PluginIconDTO(kind: "symbol", value: "character.bubble", tint: PluginTint.gray),
            badge: PluginBadgeDTO(text: "翻译", tint: PluginTint.gray),
            actions: [
                PluginActionDTO(
                    id: "ocr.clipboard.translate",
                    title: "识图翻译",
                    symbol: "character.bubble",
                    presentation: "openWindow",
                    callback: false,
                    effect: makeOpenOCREffect(source: "clipboard", engine: "ai", mode: "translate", autoCopy: autoCopy)
                )
            ]
        )
    }

    private func makeCaptureItem(
        engine: String,
        mode: String,
        status: OCRHostStatus,
        autoCopy: Bool,
        score: Double
    ) -> PluginSearchItemDTO {
        let aiAction = PluginActionDTO(
            id: "ocr.capture.ai",
            title: "框选截屏（AI 视觉）",
            symbol: "sparkles",
            presentation: "openWindow",
            callback: false,
            effect: makeOpenOCREffect(source: "capture", engine: "ai", mode: mode, autoCopy: autoCopy)
        )
        let localAction = PluginActionDTO(
            id: "ocr.capture.local",
            title: "框选截屏（本地离线秒识）",
            symbol: "bolt.fill",
            presentation: "dismissThenRun",
            callback: false,
            effect: makeOpenOCREffect(
                source: "capture",
                engine: "local",
                mode: "text",
                autoCopy: autoCopy,
                immediateCopyOnly: true
            )
        )
        let actions = engine == "local" ? [localAction, aiAction] : [aiAction, localAction]

        return PluginSearchItemDTO(
            title: "框选截屏识图",
            subtitle: "呼出系统交互式选区截屏后立即识别，完成后自动复制",
            score: score,
            canonicalKey: "ocr:capture",
            group: PluginResultGroup.tool,
            icon: PluginIconDTO(kind: "symbol", value: "crop", tint: PluginTint.gray),
            badge: engine == "local"
                ? PluginBadgeDTO(text: "离线", tint: PluginTint.sage)
                : PluginBadgeDTO(text: "框选", tint: PluginTint.gray),
            actions: actions
        )
    }

    private func makeEmptyWorkspaceItem(
        engine: String,
        mode: String,
        status: OCRHostStatus,
        autoCopy: Bool,
        score: Double
    ) -> PluginSearchItemDTO {
        PluginSearchItemDTO(
            title: "打开 OCR 识图工作台",
            subtitle: "支持在窗口内连续 ⌘V 粘贴截图、拖入图片或随时切换 AI / 离线引擎",
            score: score,
            canonicalKey: "ocr:workspace",
            group: PluginResultGroup.tool,
            icon: PluginIconDTO(kind: "symbol", value: "text.viewfinder", tint: PluginTint.gray),
            badge: nil,
            actions: [
                PluginActionDTO(
                    id: "ocr.workspace.open",
                    title: "打开 OCR 工作台",
                    symbol: "text.viewfinder",
                    presentation: "openWindow",
                    callback: false,
                    effect: makeOpenOCREffect(source: "empty", engine: engine, mode: mode, autoCopy: autoCopy)
                )
            ]
        )
    }

    private func filePathItems(
        path: String,
        defaultEngine: String,
        defaultMode: String,
        status: OCRHostStatus,
        autoCopy: Bool
    ) -> [PluginSearchItemDTO] {
        let expanded = (path as NSString).expandingTildeInPath
        let displayPath = PathDisplay.abbreviated(expanded)
        let name = URL(fileURLWithPath: expanded).lastPathComponent
        let aiTextAction = PluginActionDTO(
            id: "ocr.file.ai.text",
            title: "提取文字（AI 视觉）",
            symbol: "sparkles",
            presentation: "openWindow",
            callback: false,
            effect: makeOpenOCREffect(source: "file", value: path, engine: "ai", mode: defaultMode, autoCopy: autoCopy)
        )
        let aiMarkdownAction = PluginActionDTO(
            id: "ocr.file.ai.markdown",
            title: "还原 Markdown",
            symbol: "doc.richtext",
            presentation: "openWindow",
            callback: false,
            effect: makeOpenOCREffect(source: "file", value: path, engine: "ai", mode: "markdown", autoCopy: autoCopy)
        )
        let localAction = PluginActionDTO(
            id: "ocr.file.local",
            title: "本地离线快速识字",
            symbol: "bolt.fill",
            presentation: "dismissThenRun",
            callback: false,
            effect: makeOpenOCREffect(
                source: "file",
                value: path,
                engine: "local",
                mode: "text",
                autoCopy: autoCopy,
                immediateCopyOnly: true
            )
        )
        let actions = defaultEngine == "local"
            ? [localAction, aiTextAction, aiMarkdownAction]
            : [aiTextAction, aiMarkdownAction, localAction]

        return [
            PluginSearchItemDTO(
                title: defaultEngine == "local" ? "离线识别图片：\(name)" : "AI 识别图片：\(name)",
                subtitle: defaultEngine == "local"
                    ? "\(displayPath) · Apple Vision 离线识别"
                    : "\(displayPath) · \(status.aiSubtitle)",
                score: 3500,
                canonicalKey: "ocr:file:\(path)",
                group: PluginResultGroup.instant,
                icon: PluginIconDTO(
                    kind: "symbol",
                    value: defaultEngine == "local" ? "bolt.fill" : "sparkles",
                    tint: defaultEngine == "local" ? PluginTint.sage : PluginTint.mist
                ),
                badge: defaultEngine == "local"
                    ? PluginBadgeDTO(text: "离线", tint: PluginTint.sage)
                    : status.aiBadge,
                actions: actions
            )
        ]
    }

    // MARK: - Helpers

    private func makeOpenOCREffect(
        source: String,
        value: String? = nil,
        engine: String,
        mode: String,
        autoCopy: Bool,
        immediateCopyOnly: Bool = false
    ) -> PluginActionEffectDTO {
        var options: [String: String] = [
            "source": source,
            "engine": engine,
            "mode": mode,
            "autoCopy": autoCopy ? "true" : "false"
        ]
        if immediateCopyOnly {
            options["immediateCopyOnly"] = "true"
        }
        return PluginActionEffectDTO(
            kind: PluginActionEffectKind.openOCR,
            value: value,
            options: options,
            recordUsageKey: Self.entryCanonicalKey
        )
    }

    private func isLikelyFilePath(_ query: String) -> Bool {
        query.hasPrefix("/") || query.hasPrefix("~/")
    }

    private func normalizedEngine(_ raw: String?) -> String {
        raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "local" ? "local" : "ai"
    }

    private func normalizedMode(_ raw: String?) -> String {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "markdown", "md": "markdown"
        case "translate", "tr": "translate"
        default: "text"
        }
    }

    private func normalizedAutoCopy(_ raw: String?) -> Bool {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !(value == "false" || value == "0")
    }
}

private struct OCRHostStatus: Sendable {
    let isConfigured: Bool
    let modelName: String?

    init(hostContext: [String: String]?) {
        isConfigured = hostContext?["aiConfigured"]?.lowercased() == "true"
        let rawModel = hostContext?["aiModel"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        modelName = (rawModel?.isEmpty == false) ? rawModel : nil
    }

    var aiSubtitle: String {
        guard isConfigured else {
            return "尚未配置模型，回车前往「设置 → AI 与翻译」绑定视觉模型"
        }
        if let modelName {
            return "使用 \(modelName) 识别截图，完成后自动复制"
        }
        return "使用已配置的视觉模型识别截图，完成后自动复制"
    }

    var aiBadge: PluginBadgeDTO? {
        guard isConfigured else {
            return PluginBadgeDTO(text: "未配置", tint: PluginTint.oat)
        }
        return modelName.map { PluginBadgeDTO(text: $0, tint: PluginTint.mist) }
    }
}
