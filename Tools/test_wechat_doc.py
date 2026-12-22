"""Fictional-data tests for local document text extraction."""

import tempfile
import unittest
import zipfile
from pathlib import Path

import wechat_doc
import wechat_media


class DocumentExtractionTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.tmp = Path(directory.name)

    def test_plain_text_formats(self):
        txt = self.tmp / "虚构说明.txt"
        txt.write_text("虚构中文内容\n第二行", encoding="utf-8")
        result = wechat_doc.extract_document(txt)
        self.assertTrue(result["supported"])
        self.assertEqual(result["extractor"], "plain")
        self.assertIn("虚构中文内容", result["text"])
        config = self.tmp / "虚构配置.conf"
        config.write_text("key=fictional\n", encoding="utf-8")
        self.assertIn("key=fictional", wechat_doc.extract_document(config)["text"])

    def test_docx(self):
        import docx
        path = self.tmp / "虚构需求.docx"
        document = docx.Document()
        document.add_paragraph("虚构 Word 段落内容")
        table = document.add_table(rows=1, cols=2)
        table.cell(0, 0).text = "虚构表格单元A"
        table.cell(0, 1).text = "虚构表格单元B"
        document.save(str(path))
        result = wechat_doc.extract_document(path)
        self.assertTrue(result["supported"], result)
        self.assertIn("虚构 Word 段落内容", result["text"])
        self.assertIn("虚构表格单元A", result["text"])

    def test_xlsx_and_pptx(self):
        import openpyxl
        from pptx import Presentation
        from pptx.util import Inches

        xlsx = self.tmp / "虚构表格.xlsx"
        workbook = openpyxl.Workbook()
        sheet = workbook.active
        sheet.title = "虚构工作表"
        sheet.append(["项目", "状态"])
        sheet.append(["虚构导出", "完成"])
        workbook.save(str(xlsx))
        result = wechat_doc.extract_document(xlsx)
        self.assertIn("虚构工作表", result["text"])
        self.assertIn("虚构导出", result["text"])

        pptx_path = self.tmp / "虚构演示.pptx"
        presentation = Presentation()
        slide = presentation.slides.add_slide(presentation.slide_layouts[5])
        shape = slide.shapes.add_textbox(Inches(1), Inches(1), Inches(4), Inches(1))
        shape.text_frame.text = "虚构幻灯片标题"
        presentation.save(str(pptx_path))
        result = wechat_doc.extract_document(pptx_path)
        self.assertIn("虚构幻灯片标题", result["text"])

    def test_pdf(self):
        from reportlab.pdfgen import canvas

        path = self.tmp / "虚构报告.pdf"
        pdf = canvas.Canvas(str(path))
        pdf.drawString(72, 720, "Fictional PDF Requirement 2026")
        pdf.save()
        result = wechat_doc.extract_document(path)
        self.assertTrue(result["supported"], result)
        self.assertNotIn("error", result, result)
        self.assertIn("Fictional PDF Requirement 2026", result["text"])
        self.assertIn(result["extractor"], ("pdftotext", "pypdf"))

    def test_zip_and_unsupported(self):
        archive_path = self.tmp / "虚构压缩包.zip"
        with zipfile.ZipFile(archive_path, "w") as archive:
            archive.writestr("虚构说明.txt", "fictional")
        result = wechat_doc.extract_document(archive_path)
        self.assertIn("虚构说明.txt", result["text"])
        self.assertEqual(result["extractor"], "zip-list")
        dmg = self.tmp / "fictional.dmg"
        dmg.write_bytes(b"not-a-doc")
        self.assertFalse(wechat_doc.extract_document(dmg)["supported"])

    def test_media_resolver_pdf_integration(self):
        account = self.tmp / "xwechat_files" / "wxid_self_abcd"
        db_storage = account / "db_storage"
        db_storage.mkdir(parents=True)
        file_dir = account / "msg" / "file" / "2026-12"
        file_dir.mkdir(parents=True)
        pdf_path = file_dir / "虚构需求.pdf"
        from reportlab.pdfgen import canvas
        pdf = canvas.Canvas(str(pdf_path))
        pdf.drawString(72, 720, "Fictional Document Text")
        pdf.save()
        out_dir = self.tmp / "doc-out"
        resolver = wechat_media.MediaResolver(
            account, "wxid_target", out_dir
        )
        info = resolver.resolve_app({
            "app_type": 6,
            "title": "虚构需求.pdf",
            "total_len": pdf_path.stat().st_size,
            "file_ext": "pdf",
        }, local_id=42)
        self.assertEqual(info["kind"], "file")
        self.assertEqual(info["file_path"], str(pdf_path))
        self.assertTrue(info["file_extraction_supported"])
        self.assertIn("Fictional Document Text", info["file_text"])
        self.assertTrue(Path(info["file_text_path"]).is_file())
        self.assertEqual(
            Path(info["file_text_path"]).read_text(encoding="utf-8").strip(),
            "Fictional Document Text",
        )
        self.assertEqual(Path(info["file_text_path"]).stat().st_mode & 0o777, 0o600)


if __name__ == "__main__":
    unittest.main()
