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
            "last_error": "任务已取消。"
          }
        }
        """
        let decoded = try JSONDecoder().decode(InspectResult.self, from: Data(json.utf8))
        #expect(decoded.status == .resumable)
        #expect(decoded.pdfKindLabel == "扫描版 PDF")
        #expect(decoded.resume?.completedPages == 128)
        #expect(decoded.resume?.targetPages == 480)
    }

    @Test func decodesPreviewResultAndSortsLevels() throws {
        let json = """
        {
          "output": "/out",
          "document": "/out/document.md",
          "source_path": "/book.pdf",
          "page_count": 120,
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
            }
          ],
          "stats": {
            "ocr_blocks": 100,
            "output_blocks": 88,
            "dropped": 8,
            "merged": 4,
            "levels_changed": 1,
            "user_overrides": 1
          },
          "audit_samples": [],
          "has_ai_cache": true,
          "saved_cleaning": {
            "chapter_level": 2,
            "chapter_level_requested": 2,
            "cross_page_merge": true,
            "ai_model": "deepseek-chat",
            "heading_overrides": {"s001-0001": 2}
          }
        }
        """
        let decoded = try JSONDecoder().decode(PreviewResult.self, from: Data(json.utf8))
        #expect(decoded.sortedLevels.map(\.level) == [1, 2, 3])
        #expect(decoded.sortedLevels.map(\.count) == [4, 12, 20])
        #expect(decoded.chapters.count == 1)
        #expect(decoded.headings.first?.isSplitPoint == true)
        #expect(decoded.savedCleaning.headingOverrides == ["s001-0001": 2])
    }
}
