import Foundation
import Testing
@testable import ScribeFlowCore

struct BackendModelsTests {
    @Test func decodesInspectResumableResult() throws {
        let json = """
        {
          "input": "/书/法学.pdf",
          "output": "/书/法学-Markdown",
          "page_count": 480,
          "file_size": 120000000,
          "text_ratio": 0.0,
          "pdf_kind": "scanned",
          "status": "resumable",
          "resume": {
            "completed_pages": 128,
            "target_pages": 480,
            "completed_segments": 16,
            "total_segments": 60,
            "start_page": 1,
            "end_page": 480,
            "last_error": "任务已取消。",
            "ocr": {
              "backend": "pipeline",
              "method": "auto",
              "language": "ch",
              "formula": "false"
            }
          }
        }
        """
        let decoded = try JSONDecoder().decode(InspectResult.self, from: Data(json.utf8))
        #expect(decoded.status == .resumable)
        #expect(decoded.pdfKindLabel == "扫描版 PDF")
        #expect(decoded.resume?.completedPages == 128)
        #expect(decoded.resume?.targetPages == 480)
        #expect(decoded.resume?.savedFormulaEnable == false)
        let ok = decoded.resume?.ocrMismatches(language: "ch", method: .auto, formulaEnable: false, tableEnable: true)
        #expect(ok == [])
        let diffs = decoded.resume?.ocrMismatches(language: "en", method: .ocr, formulaEnable: true, tableEnable: true) ?? []
        #expect(diffs.count == 3)
    }

    @Test func decodesPreviewResultAndSortsLevels() throws {
        let json = """
        {
          "output": "/out",
          "document": "/out/document.md",
          "source_path": "/book.pdf",
          "page_count": 120,
          "converted_pages": 10,
          "page_range": "1-10",
          "level_counts": {"3": 20, "1": 4, "2": 12},
          "auto_level": 1,
          "effective_level": 2,
          "chapters": [
            {
              "index": 1,
              "title": "第一章 总则",
              "filename": "001-第一章-总则.md",
              "start_page": 1,
              "end_page": 15,
              "block_count": 42,
              "char_count": 5200,
              "excerpt": "民事主体的人身权利受法律保护。"
            }
          ],
          "headings": [
            {
              "id": "s001-0001",
              "page": 1,
              "level": 2,
              "original_level": 3,
              "text": "第一章 总则",
              "is_split_point": true
            },
            {
              "id": "s001-0002",
              "page": 2,
              "level": 0,
              "original_level": 1,
              "text": "误标正文",
              "is_split_point": false
            }
          ],
          "stats": {
            "ocr_blocks": 100,
            "output_blocks": 88,
            "dropped": 8,
            "merged": 4,
            "levels_changed": 1,
            "demoted": 1,
            "user_overrides": 2
          },
          "audit_samples": [],
          "has_ai_cache": true,
          "saved_cleaning": {
            "chapter_level": 2,
            "chapter_level_requested": 2,
            "cross_page_merge": true,
            "heading_normalize": false,
            "ai_model": "deepseek-chat",
            "heading_overrides": {"s001-0001": 2, "s001-0002": 0}
          }
        }
        """
        let decoded = try JSONDecoder().decode(PreviewResult.self, from: Data(json.utf8))
        #expect(decoded.sortedLevels.map(\.level) == [1, 2, 3])
        #expect(decoded.sortedLevels.map(\.count) == [4, 12, 20])
        #expect(decoded.pageRange == "1-10")
        #expect(decoded.convertedPages == 10)
        #expect(decoded.chapters.count == 1)
        #expect(decoded.headings.first?.isSplitPoint == true)
        #expect(decoded.headings.last?.level == 0)
        #expect(decoded.stats.demoted == 1)
        #expect(decoded.savedCleaning.headingNormalize == false)
        #expect(decoded.savedCleaning.headingOverrides == ["s001-0001": 2, "s001-0002": 0])
    }
}
