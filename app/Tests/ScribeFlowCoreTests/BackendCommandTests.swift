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

    @Test func reprocessWithOverridesHasCleanEnvironment() {
        var options = ConversionOptions()
        options.chapterLevel = 2
        options.overridesFile = URL(fileURLWithPath: "/tmp/overrides.json")
        let command = BackendCommand.reprocess(output: URL(fileURLWithPath: "/out"), options: options)
        #expect(command.arguments == [
            "-m", "scribeflow", "reprocess", "/out",
            "--chapter-level", "2", "--overrides-json", "/tmp/overrides.json",
            "--events", "jsonl",
        ])
        #expect(command.environment.isEmpty)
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
            headingNormalize: false,
            overridesFile: URL(fileURLWithPath: "/ov.json"),
            useSaved: false
        )
        #expect(preview.arguments == [
            "-m", "scribeflow", "preview", "/out",
            "--chapter-level", "2", "--no-cross-page-merge", "--no-heading-normalize",
            "--overrides-json", "/ov.json",
        ])
        #expect(preview.environment.isEmpty)

        let savedPreview = BackendCommand.preview(output: URL(fileURLWithPath: "/out"), useSaved: true)
        #expect(savedPreview.arguments == ["-m", "scribeflow", "preview", "/out", "--use-saved"])
    }
}
