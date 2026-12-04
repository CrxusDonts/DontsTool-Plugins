import DontsToolPluginSDK
import Foundation
import OCRCore
import Testing

@Suite("OCR 识图插件")
struct OCRPluginTests {
    @Test func emptyQueryListsClipboardLocalMarkdownTranslateCaptureAndWorkspace() async {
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
        #expect(result.items[0].badge?.text == "gemini-2.5-flash")
        #expect(result.items[0].actions.first?.effect?.kind == "openOCR")
        #expect(result.items[0].actions.first?.effect?.options?["source"] == "clipboard")
        #expect(result.items[0].actions.first?.effect?.options?["engine"] == "ai")

        #expect(result.items[1].title.contains("离线"))
        #expect(result.items[1].actions.first?.effect?.options?["engine"] == "local")
        #expect(result.items[1].actions.first?.effect?.options?["immediateCopyOnly"] == "true")
    }

    @Test func filterQueryAndFilePathResolveExpectedOpenOCREffects() async {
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
        #expect(file.items[0].actions.first?.effect?.options?["source"] == "file")
        #expect(file.items[0].actions.first?.effect?.value == "~/Desktop/demo.png")
    }
}
