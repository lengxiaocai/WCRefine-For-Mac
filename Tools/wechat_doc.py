"""提取微信文件消息中常见文档的文本内容，供 AI 阅读与理解。

支持：
- 纯文本类：txt/md/csv/json/xml/conf/command/sh/py/js/yaml 等；
- PDF：优先本机 `pdftotext`，回退 `pypdf`；
- Word：`.docx` 用 `python-docx`（回退 macOS `textutil`），`.doc`/`.rtf` 用 `textutil`；
- Excel：`.xlsx`/`.xlsm` 用 `openpyxl`；
- PowerPoint：`.pptx` 用 `python-pptx`；
- OpenDocument `.odt`：直接解析 zip 内 `content.xml`（回退 `textutil`）；
- 压缩包：`.zip` 列出条目名称。

只读取本地文件，不联网；提取失败返回结构化错误，不抛出到整条历史查询之外。
"""

import shutil
import subprocess
import zipfile
import re
import xml.etree.ElementTree as ET
from pathlib import Path

__all__ = ["extract_document", "is_supported_document", "DOC_EXTENSIONS"]

MAX_DOCUMENT_BYTES = 30 * 1024 * 1024
MAX_DOCUMENT_CHARS = 500000
_TEXT_EXTENSIONS = {
    "txt", "md", "markdown", "csv", "tsv", "json", "xml", "html", "htm",
    "log", "yaml", "yml", "conf", "ini", "cfg", "properties", "command",
    "sh", "zsh", "bash", "py", "js", "mjs", "cjs", "ts", "tsx", "jsx",
    "java", "kt", "swift", "c", "cc", "cpp", "h", "hpp", "m", "mm",
    "rb", "go", "rs", "php", "sql", "css", "scss", "less", "patch",
    "diff", "srt", "vtt",
}
_OFFICE_EXTENSIONS = {
    "pdf", "doc", "docx", "rtf", "rtfd", "odt", "xlsx", "xlsm", "xls",
    "pptx", "ppt", "zip",
}
DOC_EXTENSIONS = _TEXT_EXTENSIONS | _OFFICE_EXTENSIONS


def is_supported_document(file_name):
    if not isinstance(file_name, str) or "." not in file_name:
        return False
    return file_name.rsplit(".", 1)[1].lower() in DOC_EXTENSIONS


def _normalize_text(text, max_chars=MAX_DOCUMENT_CHARS):
    if not isinstance(text, str):
        text = str(text)
    text = text.replace("\x00", "")
    text = re.sub(r"[ \t]+\n", "\n", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    text = text.strip()
    if len(text) > max_chars:
        return text[:max_chars], True
    return text, False


def _decode_plain(raw):
    for encoding in ("utf-8-sig", "utf-16", "gb18030"):
        try:
            return raw.decode(encoding)
        except (UnicodeDecodeError, LookupError):
            continue
    return raw.decode("utf-8", errors="replace")


def _extract_plain(path):
    return _decode_plain(path.read_bytes()), "plain"


def _extract_pdf(path):
    errors = []
    pdftotext = shutil.which("pdftotext")
    if pdftotext:
        try:
            result = subprocess.run(
                [pdftotext, "-layout", "-enc", "UTF-8", str(path), "-"],
                capture_output=True, timeout=60, check=False,
            )
            if result.returncode == 0 and result.stdout:
                return result.stdout.decode("utf-8", errors="replace"), "pdftotext"
            errors.append(
                "pdftotext 失败：%s" % (
                    result.stderr.decode("utf-8", "replace").strip()[-120:]
                    or "无输出"
                )
            )
        except (OSError, subprocess.SubprocessError) as exc:
            errors.append("pdftotext 不可用：%s" % exc)
    try:
        from pypdf import PdfReader  # type: ignore
        reader = PdfReader(str(path))
        if reader.is_encrypted:
            try:
                reader.decrypt("")
            except Exception as exc:
                raise RuntimeError("PDF 已加密，无法读取") from exc
        parts = []
        for page in reader.pages:
            parts.append(page.extract_text() or "")
            if sum(len(item) for item in parts) >= MAX_DOCUMENT_CHARS:
                break
        return "\n".join(parts), "pypdf"
    except ImportError:
        errors.append("未安装 pypdf")
    except Exception as exc:
        errors.append("pypdf 失败：%s" % exc)
    raise RuntimeError("；".join(errors) or "无法提取 PDF 文本")


def _extract_docx(path):
    try:
        import docx  # type: ignore
        document = docx.Document(str(path))
        parts = [paragraph.text for paragraph in document.paragraphs]
        for table in document.tables:
            for row in table.rows:
                cells = [cell.text.strip() for cell in row.cells]
                if any(cells):
                    parts.append("\t".join(cells))
        return "\n".join(parts), "python-docx"
    except ImportError:
        pass
    except Exception as exc:
        # 某些 docx 可能不标准，尝试 textutil 兜底
        textutil = shutil.which("textutil")
        if textutil:
            result = subprocess.run(
                [textutil, "-convert", "txt", "-stdout", "-encoding", "UTF-8", str(path)],
                capture_output=True, timeout=60, check=False,
            )
            if result.returncode == 0:
                return result.stdout.decode("utf-8", errors="replace"), "textutil"
        raise RuntimeError("docx 提取失败：%s" % exc) from exc
    raise RuntimeError("未安装 python-docx")


def _extract_textutil(path, label):
    textutil = shutil.which("textutil")
    if not textutil:
        raise RuntimeError("未找到 textutil，无法提取 %s" % label)
    result = subprocess.run(
        [textutil, "-convert", "txt", "-stdout", "-encoding", "UTF-8", str(path)],
        capture_output=True, timeout=60, check=False,
    )
    if result.returncode != 0:
        raise RuntimeError(
            "textutil 提取失败：%s" % (
                result.stderr.decode("utf-8", "replace").strip()[-160:]
                or "无输出"
            )
        )
    return result.stdout.decode("utf-8", errors="replace"), "textutil"


def _extract_odt(path):
    try:
        with zipfile.ZipFile(path) as archive:
            with archive.open("content.xml") as stream:
                root = ET.parse(stream).getroot()
        parts = []
        for element in root.iter():
            tag = element.tag.split("}")[-1]
            if tag in ("p", "h"):
                text = "".join(element.itertext()).strip()
                if text:
                    parts.append(text)
        return "\n".join(parts), "odt-xml"
    except Exception as exc:
        try:
            return _extract_textutil(path, "ODT")
        except Exception:
            raise RuntimeError("ODT 提取失败：%s" % exc) from exc


def _extract_xlsx(path):
    try:
        import openpyxl  # type: ignore
    except ImportError as exc:
        raise RuntimeError("未安装 openpyxl，无法提取 Excel") from exc
    try:
        workbook = openpyxl.load_workbook(
            filename=str(path), read_only=True, data_only=True
        )
        parts = []
        chars = 0
        for sheet in workbook.worksheets:
            parts.append("[工作表] %s" % sheet.title)
            for row_number, row in enumerate(sheet.iter_rows(values_only=True), 1):
                values = ["" if value is None else str(value) for value in row]
                if not any(values):
                    continue
                line = "\t".join(values).rstrip()
                parts.append(line)
                chars += len(line)
                if chars >= MAX_DOCUMENT_CHARS or row_number >= 20000:
                    break
            if chars >= MAX_DOCUMENT_CHARS:
                break
        workbook.close()
        return "\n".join(parts), "openpyxl"
    except Exception as exc:
        raise RuntimeError("Excel 提取失败：%s" % exc) from exc


def _extract_pptx(path):
    try:
        from pptx import Presentation  # type: ignore
    except ImportError as exc:
        raise RuntimeError("未安装 python-pptx，无法提取 PowerPoint") from exc
    try:
        presentation = Presentation(str(path))
        parts = []
        for index, slide in enumerate(presentation.slides, 1):
            texts = []
            for shape in slide.shapes:
                if getattr(shape, "has_text_frame", False):
                    value = shape.text_frame.text.strip()
                    if value:
                        texts.append(value)
            if texts:
                parts.append("[幻灯片 %d]\n%s" % (index, "\n".join(texts)))
        return "\n\n".join(parts), "python-pptx"
    except Exception as exc:
        raise RuntimeError("PowerPoint 提取失败：%s" % exc) from exc


def _extract_zip(path):
    try:
        with zipfile.ZipFile(path) as archive:
            names = archive.namelist()
    except Exception as exc:
        raise RuntimeError("zip 读取失败：%s" % exc) from exc
    lines = ["压缩包条目（%d）：" % len(names)]
    lines.extend("  " + name for name in names[:200])
    if len(names) > 200:
        lines.append("  ... 其余 %d 项省略" % (len(names) - 200))
    return "\n".join(lines), "zip-list"


def extract_document(path, max_chars=MAX_DOCUMENT_CHARS):
    """提取文档文本，返回 dict：supported / text / extractor / error / truncated。"""
    path = Path(path)
    if not isinstance(max_chars, int) or max_chars < 1:
        raise ValueError("max_chars 必须大于 0")
    if not path.name or "." not in path.name:
        return {"supported": False}
    ext = path.name.rsplit(".", 1)[1].lower()
    if ext not in DOC_EXTENSIONS:
        return {"supported": False}
    if path.is_symlink() or not path.is_file():
        return {"supported": True, "error": "文件不存在或不是普通文件"}
    try:
        size = path.stat().st_size
    except OSError as exc:
        return {"supported": True, "error": "无法读取文件信息：%s" % exc}
    if size == 0:
        return {"supported": True, "text": "", "extractor": "empty", "truncated": False}
    if size > MAX_DOCUMENT_BYTES:
        return {
            "supported": True,
            "error": "文件过大（%.1fMB > %dMB），跳过正文提取" % (
                size / 1024 / 1024, MAX_DOCUMENT_BYTES // 1024 // 1024
            ),
        }
    try:
        if ext in _TEXT_EXTENSIONS:
            text, extractor = _extract_plain(path)
        elif ext == "pdf":
            text, extractor = _extract_pdf(path)
        elif ext == "docx":
            text, extractor = _extract_docx(path)
        elif ext == "odt":
            text, extractor = _extract_odt(path)
        elif ext in ("xlsx", "xlsm"):
            text, extractor = _extract_xlsx(path)
        elif ext == "pptx":
            text, extractor = _extract_pptx(path)
        elif ext == "zip":
            text, extractor = _extract_zip(path)
        elif ext in ("doc", "rtf", "rtfd"):
            text, extractor = _extract_textutil(path, ext.upper())
        else:
            return {
                "supported": True,
                "error": "暂不支持提取 .%s 文档正文" % ext,
            }
    except Exception as exc:
        return {"supported": True, "error": str(exc)}
    text, truncated = _normalize_text(text, max_chars)
    return {
        "supported": True,
        "text": text,
        "extractor": extractor,
        "truncated": truncated,
    }
