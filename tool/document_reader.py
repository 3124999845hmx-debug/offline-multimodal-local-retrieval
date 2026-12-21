"""Extract searchable content from local documents for the Windows app."""
import hashlib
import csv
import io
import json
import math
import os
import posixpath
import re
import subprocess
from pathlib import Path
import sys
from html.parser import HTMLParser
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'models/document-runtime'))

TEXT_LIMIT = 8 * 1024 * 1024
CONTAINER_LIMIT = 128 * 1024 * 1024
OFFICE_FORMATS = {'.docx', '.xlsx', '.pptx'}
IMAGE_FORMATS = {'.png', '.jpg', '.jpeg', '.bmp', '.webp'}


def recognize(data):
    shell = Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe'
    args = [str(shell), '-NoProfile', '-NonInteractive', '-File', str(ROOT / 'tool/windows_ocr.ps1')]
    response = subprocess.run(args, input=data, capture_output=True, timeout=38,
                              creationflags=subprocess.CREATE_NO_WINDOW)
    if response.returncode:
        raise ValueError('Windows 本地 OCR 不可用，请检查识别语言及系统脚本策略')
    lines = [json.loads(line) or '' for line in response.stdout.decode('utf-8-sig').splitlines()]
    if len(lines) != 1:
        raise ValueError('OCR 返回的页数不完整')
    return re.sub(r'(?<=[\u3400-\u9fff])[ \t]+(?=[\u3400-\u9fff])', '', lines[0])


def image_text(stream):
    from PIL import Image, ImageOps
    with Image.open(stream) as photo:
        if photo.width * photo.height > 40_000_000:
            raise ValueError('图片超过 OCR 像素上限')
        photo.thumbnail((2400, 2400))
        output = io.BytesIO()
        ImageOps.exif_transpose(photo).convert('RGB').save(output, format='PNG')
    return recognize(output.getvalue())


def validate_office(stream, max_total=256 * 1024 * 1024, max_entry=64 * 1024 * 1024,
                    require_word=False):
    with ZipFile(stream) as package:
        members = package.infolist()
        if len(members) > 10000:
            raise ValueError('Office 文件内条目超过读取上限')
        if any(member.flag_bits & 1 for member in members):
            raise ValueError('Office 文件需要密码')
        if (sum(member.file_size for member in members) > max_total
                or any(member.file_size > max_entry for member in members)):
            raise ValueError('Office 文件解压大小超过读取上限')
        if require_word:
            from defusedxml import ElementTree
            manifest = ElementTree.fromstring(package.read('[Content_Types].xml'), forbid_dtd=True)
            word_main = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml'
            if not any(part.get('ContentType') == word_main for part in manifest):
                raise ValueError('文件内容与 DOCX 格式不符')
    stream.seek(0)


def decode_text(stream):
    data = stream.read(TEXT_LIMIT + 1)
    if len(data) > TEXT_LIMIT:
        raise ValueError('文本文件超过读取上限')
    if data.startswith((b'\xff\xfe', b'\xfe\xff')):
        return data.decode('utf-16')
    try:
        return data.decode('utf-8-sig')
    except UnicodeDecodeError:
        return data.decode('gb18030')


class VisibleText(HTMLParser):
    hidden = {'script', 'style', 'head', 'template'}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.depth = 0
        self.parts = []

    def handle_starttag(self, tag, attrs):
        if tag in self.hidden:
            self.depth += 1

    def handle_endtag(self, tag):
        if tag in self.hidden and self.depth:
            self.depth -= 1

    def handle_data(self, data):
        if not self.depth and data.strip():
            self.parts.append(data.strip())


def read_structured(ext, stream):
    from defusedxml import ElementTree

    if ext == '.xml':
        root = ElementTree.fromstring(decode_text(stream), forbid_dtd=True)
        yield from root.itertext()
    elif ext in ('.html', '.htm'):
        parser = VisibleText()
        parser.feed(decode_text(stream))
        parser.close()
        yield from parser.parts
    elif ext == '.csv':
        for row in csv.reader(io.StringIO(decode_text(stream), newline=''), strict=True):
            yield ' '.join(row)
    elif ext == '.json':
        def fields(value):
            if isinstance(value, dict):
                for name, child in value.items():
                    yield name
                    yield from fields(child)
            elif isinstance(value, list):
                for child in value:
                    yield from fields(child)
            elif value is not None:
                yield value if isinstance(value, str) else json.dumps(value)
        yield from fields(json.loads(decode_text(stream)))
    else:
        yield decode_text(stream)


def read_slides(stream):
    from defusedxml import ElementTree

    with ZipFile(stream) as package:
        def xml(name):
            return ElementTree.fromstring(package.read(name), forbid_dtd=True)

        targets = {r.get('Id'): r.get('Target') for r in
                   xml('ppt/_rels/presentation.xml.rels')
                   if r.get('Type', '').endswith('/slide') and r.get('TargetMode') != 'External'}
        slides = xml('ppt/presentation.xml').findall('{*}sldIdLst/{*}sldId')
        for number, slide in enumerate(slides, 1):
            rel_id = next((v for k, v in slide.attrib.items() if k.endswith('}id')), None)
            target = targets.get(rel_id)
            if not target:
                raise ValueError('幻灯片缺少本地关系')
            part = posixpath.normpath(posixpath.join('ppt', target)).lstrip('/')
            if not part.startswith('ppt/slides/'):
                raise ValueError('幻灯片路径无效')
            paragraphs = xml(part).iterfind('.//{*}p')
            yield (f'幻灯片 {number}', '\n'.join(
                ''.join(node.text or '' for node in paragraph.iterfind('.//{*}t'))
                for paragraph in paragraphs))


def pdf_sections(stream, warnings):
    import pypdfium2 as pdfium

    with pdfium.PdfDocument(stream, autoclose=False) as doc:
        attempted = 0
        for i in range(len(doc)):
            page = doc[i]
            label = f'第 {i + 1} 页'
            try:
                text_page = page.get_textpage()
                try:
                    if text_page.count_chars() > TEXT_LIMIT:
                        raise ValueError('PDF 页面文字超过读取上限')
                    text = text_page.get_text_bounded()
                finally:
                    text_page.close()
                if text.strip():
                    yield label, text
                    continue
                attempted += 1
                if attempted > 100:
                    if attempted == 101:
                        warnings.append('超出 100 页 OCR 预算，剩余页面仅提取文字层')
                    continue
                width, height = page.get_size()
                if not all(math.isfinite(x) and x > 0 for x in (width, height)):
                    raise ValueError('PDF 页面尺寸无效')
                bitmap = page.render(scale=2000 / max(width, height))
                try:
                    png = io.BytesIO()
                    bitmap.to_pil().save(png, format='PNG')
                finally:
                    bitmap.close()
                yield label + ' · OCR', recognize(png.getvalue())
            except (OSError, ValueError, subprocess.TimeoutExpired, pdfium.PdfiumError) as error:
                warnings.append(f'{label}：{error}')
            finally:
                page.close()


def read_word_compat(path):
    from docx import Document
    from docx.table import Table

    def blocks(container):
        for item in container.iter_inner_content():
            if isinstance(item, Table):
                for row in item.rows:
                    for cell in row.cells:
                        yield from blocks(cell)
            else:
                yield item.text

    yield from blocks(Document(path))


def read_excel(path):
    from openpyxl import load_workbook

    workbook = load_workbook(path, read_only=True, data_only=True)
    try:
        for sheet in workbook.worksheets:
            sheet.reset_dimensions()
            for row in sheet.values:
                values = [str(value) for value in row if value is not None]
                if values:
                    yield ' '.join(values)
    finally:
        workbook.close()


def extract(path, stream, locations=None, warnings=None):
    ext = path.suffix.lower()
    if ext in OFFICE_FORMATS:
        validate_office(stream, require_word=ext == '.docx')
    if ext == '.pdf':
        blocks = pdf_sections(stream, warnings if warnings is not None else [])
    elif ext == '.docx':
        import tika_docx
        try:
            blocks = [(None, tika_docx.read_word(stream))]
        except tika_docx.TikaNotInstalled as error:
            # Older installations retain their local Word parser during setup.
            if warnings is None:
                print(str(error), file=sys.stderr)
            else:
                warnings.append(f'{error}；本文件已用兼容解析器读取')
            stream.seek(0)
            blocks = ((None, part) for part in read_word_compat(stream))
    elif ext == '.pptx':
        blocks = read_slides(stream)
    elif ext in IMAGE_FORMATS:
        blocks = [('图片文字 · OCR', image_text(stream))]
    else:
        reader = {'.xlsx': read_excel}.get(ext)
        parts = reader(stream) if reader else read_structured(ext, stream)
        blocks = ((None, part) for part in parts)
    output = io.StringIO()
    for location, part in blocks:
        if part and part.strip():
            if output.tell() + len(part) + 1 > TEXT_LIMIT:
                raise ValueError('提取文字超过单文件索引上限')
            if output.tell():
                output.write('\n')
            if location and locations is not None:
                locations.append({'location': location, 'text': part})
            output.write(part)
    text = output.getvalue()
    if not text and warnings:
        raise ValueError(warnings[0])
    if not text:
        raise ValueError('未提取到可搜索的文字')
    return text


def read_batch():
    for item in json.load(sys.stdin):
        path = Path(item['path'])
        try:
            with path.open('rb') as stream:
                before = os.fstat(stream.fileno())
                if not before.st_size:
                    raise ValueError('空文件')
                if before.st_size > CONTAINER_LIMIT:
                    raise ValueError('文件超过读取上限（128 MiB）')
                digest = hashlib.file_digest(stream, 'sha256').hexdigest()
                result = {'digest': digest}
                if digest != item.get('digest'):
                    stream.seek(0)
                    result['sections'] = []
                    result['warnings'] = []
                    result['text'] = extract(path, stream, result['sections'], result['warnings'])
                after = os.fstat(stream.fileno())
                if (before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
                    raise ValueError('文件正在更改，请刷新')
        except Exception as error:
            result = {'error': str(error)}
        print(json.dumps(result, ensure_ascii=False), flush=True)


def pick_folder():
    import tkinter as tk
    from tkinter import filedialog
    window = tk.Tk()
    window.withdraw()
    window.attributes('-topmost', True)
    try:
        return filedialog.askdirectory(parent=window, mustexist=True, title='选择搜索文件夹')
    finally:
        window.destroy()


if __name__ == '__main__':
    try:
        if sys.argv[1] == '--batch':
            read_batch()
            sys.exit(0)
        elif sys.argv[1] == '--pick-folder':
            result = pick_folder()
        else:
            path = Path(sys.argv[1])
            with path.open('rb') as stream:
                result = extract(path, stream)
        print(json.dumps(result, ensure_ascii=False))
    except Exception as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
