import DontsToolPluginSDK
import OCRCore

@main
struct OCRPluginMain {
    static func main() async {
        let engine = OCRPluginEngine()
        await SidecarRuntime.runDaemon(engine: engine, threadName: "com.donts.ocr.stdin")
    }
}
