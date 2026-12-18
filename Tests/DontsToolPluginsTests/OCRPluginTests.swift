import DontsToolPluginSDK
import Foundation
import OCRCore
import Testing

@Suite("OCR 识图插件")
struct OCRPluginTests {
    @Test func emptyQueryListsClipboardLocalMarkdownTranslateCaptureAndWorkspaceWithFogBadges() async {
        let engine = OCRPluginEngine()
        let result = await engine.search(PluginSearchParams(
            mode: "keyword",
            keyword: "ocr",
            query: "",
            rawQuery: "ocr",
            hostContext: ["aiConfigured": "true", "aiModel": "gemini-2.5-flash"]
        ))

        #expect(result.items.count == 6)
        #expect(result.items[0].title == "AI 识别剪贴板截图")
        #expect(result.items[0].badge == PluginBadgeDTO(text: "gemini-2.5-flash", tint: "sky"))
        #expect(result.items[0].actions.first?.effect?.kind == "openOCR")
        #expect(result.items[0].actions.first?.effect?.options?["source"] == "clipboard")
        #expect(result.items[0].actions.first?.effect?.options?["engine"] == "ai")

        #expect(result.items[1].title.contains("离线"))
        #expect(result.items[1].badge == PluginBadgeDTO(text: "离线", tint: "green"))
        #expect(result.items[1].actions.first?.effect?.options?["engine"] == "local")
        #expect(result.items[1].actions.first?.effect?.options?["immediateCopyOnly"] == "true")

        // Fog Stack neutral badges for secondary presets and no badge on workspace
        #expect(result.items[2].badge == PluginBadgeDTO(text: "Markdown", tint: "gray"))
        #expect(result.items[3].badge == PluginBadgeDTO(text: "翻译", tint: "gray"))
        #expect(result.items[4].badge == PluginBadgeDTO(text: "框选", tint: "gray"))
        #expect(result.items[5].badge == nil)
    }

    @Test func defaultEngineLocalReordersClipboardAndCaptureAndUnconfiguredMentionsNewSettingsTab() async {
        let engine = OCRPluginEngine()
        let result = await engine.search(PluginSearchParams(
            mode: "keyword",
            keyword: "ocr",
            query: "",
            rawQuery: "ocr",
            preferences: ["defaultEngine": "local"],
            hostContext: ["aiConfigured": "false"]
        ))

        #expect(result.items.count == 6)
        #expect(result.items[0].canonicalKey == "ocr:clipboard.local")
        #expect(result.items[0].score == 3450)
        #expect(result.items[1].canonicalKey == "ocr:clipboard.ai")
        #expect(result.items[1].subtitle?.contains("设置 → AI 与翻译") == true)
        #expect(result.items[1].subtitle?.contains("模型服务") == false)
        #expect(result.items[1].badge == PluginBadgeDTO(text: "未配置", tint: "amber"))

        let captureItem = result.items[4]
        #expect(captureItem.badge == PluginBadgeDTO(text: "离线", tint: "green"))
        #expect(captureItem.actions.first?.id == "ocr.capture.local")
        #expect(captureItem.actions[1].id == "ocr.capture.ai")
    }

    @Test func filterQueryAndFilePathResolveExpectedOpenOCREffectsAndInstantGroup() async {
        let engine = OCRPluginEngine()

        let md = await engine.search(PluginSearchParams(
            mode: "keyword",
            keyword: "ocr",
            query: "markdown",
            rawQuery: "ocr markdown"
        ))
        #expect(md.items.count == 1)
        #expect(md.items[0].actions.first?.effect?.options?["mode"] == "markdown")

        let file = await engine.search(PluginSearchParams(
            mode: "keyword",
            keyword: "ocr",
            query: "~/Desktop/demo.png",
            rawQuery: "ocr ~/Desktop/demo.png"
        ))
        #expect(file.items.count == 1)
        #expect(file.items[0].group == "instant")
        #expect(file.items[0].actions.first?.effect?.options?["source"] == "file")
        #expect(file.items[0].actions.first?.effect?.value == "~/Desktop/demo.png")
    }
}
