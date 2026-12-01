import Foundation
import Testing
@testable import ScribeFlowCore

struct BackendCommandTests {
    @Test func convertArgumentsWithProfileAndOptions() {
        var options = ConversionOptions()
        options.profile = .quiet
        options.overwrite = true
        options.pageRange = "1-10"
        options.formulaEnable = false
        options.chapterLevel = 2
        options.crossPageMerge = false
        let command = BackendCommand.convert(
            input: URL(fileURLWithPath: "/书/民法 讲义.pdf"),
            output: URL(fileURLWithPath: "/书/民法 讲义-Markdown"),
            options: options
        )
        #expect(command.arguments == [
            "-m", "scribeflow", "convert", "/书/民法 讲义.pdf", "--output", "/书/民法 讲义-Markdown",
            "--profile", "quiet", "--method", "auto", "--lang", "ch", "--model-source", "modelscope",
            "--page-range", "1-10", "--no-formula", "--overwrite",
            "--chapter-level", "2", "--no-cross-page-merge",
            "--events", "jsonl",
        ])
        #expect(command.environment.isEmpty)
    }

    @Test func aiKeyGoesToEnvironmentNotArguments() {
        var options = ConversionOptions()
        options.overridesFile = URL(fileURLWithPath: "/tmp/overrides.json")
        options.ai = AIOptions(model: "deepseek-chat", baseURL: " https://api.deepseek.com/v1 ", apiKey: "sk-secret", concurrency: 6)
        let command = BackendCommand.reprocess(output: URL(fileURLWithPath: "/out"), options: options)
        #expect(command.arguments == [
            "-m", "scribeflow", "reprocess", "/out",
            "--overrides-json", "/tmp/overrides.json",
            "--ai", "--ai-model", "deepseek-chat", "--ai-base-url", "https://api.deepseek.com/v1", "--ai-concurrency", "6",
            "--events", "jsonl",
        ])
        #expect(!command.arguments.contains("sk-secret"))
        #expect(command.environment == ["SCRIBEFLOW_AI_API_KEY": "sk-secret"])
    }

    @Test func utilityCommandsFormatCleanly() {
        let inspect = BackendCommand.inspect(
            input: URL(fileURLWithPath: "/a.pdf"),
            output: URL(fileURLWithPath: "/out")
        )
        #expect(inspect.arguments == ["-m", "scribeflow", "inspect", "/a.pdf", "--output", "/out"])

        let preview = BackendCommand.preview(
            output: URL(fileURLWithPath: "/out"),
            chapterLevel: 2,
            crossPageMerge: false,
            overridesFile: URL(fileURLWithPath: "/ov.json"),
            useCachedAI: true,
            aiModel: "deepseek-chat"
        )
        #expect(preview.arguments == [
            "-m", "scribeflow", "preview", "/out",
            "--chapter-level", "2", "--no-cross-page-merge",
            "--overrides-json", "/ov.json",
            "--use-cached-ai", "--ai-model", "deepseek-chat",
        ])

        let testAI = BackendCommand.testAI(AIOptions(model: "deepseek-chat", baseURL: "https://api.deepseek.com/v1", apiKey: "sk-topsecret"))
        #expect(testAI.arguments == ["-m", "scribeflow", "test-ai", "--ai-model", "deepseek-chat", "--ai-base-url", "https://api.deepseek.com/v1"])
        #expect(!testAI.arguments.contains("sk-topsecret"))
        #expect(testAI.environment == ["SCRIBEFLOW_AI_API_KEY": "sk-topsecret"])
    }
}
