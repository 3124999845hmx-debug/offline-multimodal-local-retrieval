"""Local JSON-lines worker for the Windows visual library screen."""
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys
import subprocess
import uuid
from functools import cached_property
from visual_model_config import MODEL, V2, LITE_DIR

os.environ['HF_HUB_OFFLINE'] = '1'
ROOT = Path(__file__).resolve().parents[1]
MODELS = ROOT / 'models'
sys.path.insert(0, str(MODELS / 'litert-runtime'))

import numpy as np
from PIL import Image
from ai_edge_litert.interpreter import Interpreter

IMAGE_SUFFIXES = ('.jpg', '.jpeg', '.png', '.bmp', '.webp')


# A specific document type can share its layout with any printed page.
# Compare the two descriptions on the same image before promoting it.
DOCUMENT_TYPE = re.compile(
    r'收据|小票|发票|合同|协议书|凭证|凭据|订单|签章|签名|护照|登机牌|'
    r'\b(?:receipts?|invoices?|contracts?|vouchers?|passports?|signatures?|'
    r'purchase orders?|boarding pass(?:es)?)\b', re.IGNORECASE)


class Library:
    indexed_minimum = 256
    def __init__(self, cache, vector_cache=None):
        cache.mkdir(parents=True, exist_ok=True)
        self.db = sqlite3.connect(cache / 'visual-library.sqlite3', timeout=10)
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS library(root TEXT PRIMARY KEY, version TEXT);
            CREATE TABLE IF NOT EXISTS image(path TEXT PRIMARY KEY, size INTEGER,
                modified INTEGER, vector BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS image_generation(id INTEGER PRIMARY KEY, token TEXT NOT NULL);
            INSERT OR IGNORE INTO image_generation VALUES(1,lower(hex(randomblob(16))));
        """)
        self.encoders = {}
        self.source_db = cache / 'visual-library.sqlite3'
        self.vector_cache = vector_cache or cache / 'document-chroma'
        self.chroma = None

    def indexed_paths(self, library, vector=None):
        if self.chroma is None or self.chroma.poll() is not None:
            self.chroma = subprocess.Popen(
                [str(MODELS / 'semantic-runtime/Scripts/python.exe'), '-X', 'utf8', '-u',
                 str(ROOT / 'tool/image_chroma_worker.py')], stdin=subprocess.PIPE,
                stdout=subprocess.PIPE, text=True, encoding='utf-8')
        token, = self.db.execute('SELECT token FROM image_generation WHERE id=1').fetchone()
        req = dict(source=str(self.source_db), cache=str(self.vector_cache), root=library[0],
                   version=library[1], snapshot=token)
        if vector is not None:
            req['vector'] = vector.tolist()
        self.chroma.stdin.write(json.dumps(req) + '\n')
        self.chroma.stdin.flush()
        reply = json.loads(self.chroma.stdout.readline())
        if 'error' in reply:
            raise ValueError(reply['error'])
        return reply['ids']

    def close(self):
        if self.chroma is not None:
            self.chroma.stdin.close()
            self.chroma.wait()
            self.chroma.stdout.close()
        self.db.close()

    @cached_property
    def version(self):
        with (LITE_DIR / 'image.tflite').open('rb') as f:
            prefix = MODEL + ':' if V2 else ''
            return prefix + 'rgb-bilinear-centercrop-v1:' + hashlib.file_digest(f, 'sha256').hexdigest()

    def encode(self, kind, array):
        if kind not in self.encoders:
            runtime = Interpreter(model_path=str(LITE_DIR / f'{kind}.tflite'),
                                  num_threads=2)
            runtime.allocate_tensors()
            self.encoders[kind] = runtime
        runtime = self.encoders[kind]
        runtime.set_tensor(runtime.get_input_details()[0]['index'], array)
        runtime.invoke()
        vector = runtime.get_tensor(runtime.get_output_details()[0]['index']).ravel()
        norm = np.linalg.norm(vector)
        if not np.isfinite(norm) or norm == 0:
            raise ValueError('模型返回无效向量')
        return vector / norm

    def image_vector(self, path):
        # Same short-side resize and rounded center crop as the S0 torchvision pipeline.
        with Image.open(path) as photo:
            width, height = photo.size
            if width * height > 40_000_000 or max(width, height) > 128 * min(width, height):
                raise OSError('图片超出解码像素或宽高比限制')
            rgb = photo.convert('RGB')
            w, h = rgb.size
            edge = 256
            size = (edge, h * edge // w) if w <= h else (w * edge // h, edge)
            rgb = rgb.resize(size, Image.Resampling.BILINEAR)
            x, y = [round((n - edge) / 2) for n in size]
            pixels = np.asarray(rgb.crop((x, y, x + edge, y + edge)), dtype=np.float32)
        return self.encode('image', np.ascontiguousarray(pixels.transpose(2, 0, 1)[None] / 255))

    @cached_property
    def tokenizer(self):
        if V2:
            import open_clip
            return open_clip.get_tokenizer('MobileCLIP2-S0')
        import mobileclip
        return mobileclip.get_tokenizer('mobileclip_s0')

    @cached_property
    def translator(self):
        from transformers import MarianMTModel, MarianTokenizer
        folder = MODELS / 'opus-mt-zh-en'
        return (MarianTokenizer.from_pretrained(folder, local_files_only=True),
                MarianMTModel.from_pretrained(folder, local_files_only=True).eval())

    @cached_property
    def printed_page_vector(self):
        tokens = self.tokenizer(['a page of ordinary printed text'])
        return self.encode('text', tokens.int().numpy())

    def status(self):
        row = self.db.execute('SELECT root,version FROM library').fetchone()
        return dict(root=row[0] if row else '', model=MODEL,
                    needs_refresh=bool(row and row[1] != self.version), count=self.db.execute(
            'SELECT COUNT(*) FROM image').fetchone()[0])

    def refresh(self, directory, only_if_unset=False):
        root = Path(directory).resolve(strict=True)
        if not root.is_dir():
            raise ValueError('请选择文件夹')
        reused = encoded = 0
        failures, seen = [], set()
        def scan_error(error):
            raise error  # Roll back rather than interpret inaccessible subtrees as deletions.
        with self.db:
            self.db.execute('BEGIN IMMEDIATE')
            prior = self.db.execute('SELECT root,version FROM library').fetchone()
            if only_if_unset and prior:
                return
            if prior != (str(root), self.version):
                self.db.execute('DELETE FROM image')
            old = {p: (s, m) for p, s, m in self.db.execute('SELECT path,size,modified FROM image')}
            for parent, dirs, names in os.walk(root, onerror=scan_error):
                dirs[:] = [d for d in dirs if not (Path(parent, d).is_junction() or
                                                    Path(parent, d).is_symlink())]
                for name in names:
                    path = Path(parent, name)
                    if path.suffix.lower() not in IMAGE_SUFFIXES or path.is_symlink():
                        continue
                    key = str(path)
                    try:
                        info = path.stat()
                        if not stat.S_ISREG(info.st_mode):
                            continue
                        fingerprint = (info.st_size, info.st_mtime_ns)
                        if old.get(key) == fingerprint:
                            reused += 1
                        else:
                            vector = self.image_vector(path)
                            self.db.execute('INSERT OR REPLACE INTO image VALUES(?,?,?,?)',
                                            (key, *fingerprint, vector.tobytes()))
                            encoded += 1
                        seen.add(key)
                    except (OSError, Image.DecompressionBombError) as error:
                        failures.append(f'{name}: {error}')
            removed = old.keys() - seen
            self.db.executemany('DELETE FROM image WHERE path=?', ((p,) for p in removed))
            self.db.execute('DELETE FROM library')
            self.db.execute('INSERT INTO library VALUES(?,?)', (str(root), self.version))
            if encoded or removed or prior != (str(root), self.version):
                self.db.execute('UPDATE image_generation SET token=?', (uuid.uuid4().hex,))
        if seen or removed:
            try:
                self.indexed_paths((str(root), self.version))
            except (ValueError, OSError) as error:
                failures.append(f'图片向量索引暂不可用，使用精确搜索 · {error}')
        return dict(**self.status(), reused=reused, encoded=encoded, removed=len(removed),
                    failures=failures)

    def search(self, query='', photo='', name_root=None):
        import heapq
        from contextlib import closing
        library = self.db.execute('SELECT root,version FROM library').fetchone()
        if not library or library[1] != self.version:
            raise ValueError('请先刷新图库索引')
        root = Path(library[0])
        text = query.strip()
        name_terms = re.split(r'\s+|(?<=[\u3400-\u9fff])的(?=[\u3400-\u9fff])', text.casefold())
        # A page's appearance cannot establish its issuer or year, even
        # when the user appends the date after the document type.
        undated = re.sub(r'(?<![0-9])(?:19|20)[0-9]{2}(?![0-9])\s*年?', ' ', text).strip()
        kind = re.search(r'(?:实习证明|在职证明|离职证明|工作证明|实践证明|推荐信|录用通知书)$', undated)
        qualified_certificate = name_root is not None and kind and (
            kind.start() > 0 or undated != text)
        translated = ''
        if photo:
            source = Path(photo).resolve(strict=True)
            vector = self.image_vector(source)
        elif text:
            source = None
            if re.search(r'[\u3400-\u9fff]', text):
                import torch
                tokens, model = self.translator
                with torch.inference_mode():
                    output = model.generate(**tokens(text, return_tensors='pt', truncation=True),
                                            max_new_tokens=80)
                translated = tokens.decode(output[0], skip_special_tokens=True).strip()
                if not translated:
                    raise ValueError('本地翻译没有返回查询文本')
            description = translated or text
            vector = self.encode('text', self.tokenizer([description]).int().numpy())
        else:
            raise ValueError('请输入搜索内容')
        def candidates(rows):
            for p, size, modified, blob in rows:
                path = Path(p)
                if source == path or not path.is_relative_to(root):
                    continue
                try:
                    if path.resolve(strict=True) != path:
                        continue
                    with path.open('rb') as stream:
                        info = os.fstat(stream.fileno())
                    if (size, modified) != (info.st_size, info.st_mtime_ns):
                        continue
                except (OSError, RuntimeError):
                    continue
                named = False
                if name_root is not None:
                    relative = path.relative_to(name_root).with_suffix('').as_posix().casefold()
                    named = all(term in relative for term in name_terms)
                yield named, float(vector @ np.frombuffer(blob, dtype=np.float32)), p

        total, = self.db.execute('SELECT COUNT(*) FROM image').fetchone()
        hits = None
        # Small libraries are cheaper to scan. Exact scoring and access checks
        # still run on every HNSW candidate before any result is displayed.
        if total >= self.indexed_minimum:
            try:
                paths = set(self.indexed_paths(library, vector))
                if name_root is not None and text:
                    for (p,) in self.db.execute('SELECT path FROM image'):
                        relative = Path(p).relative_to(name_root).with_suffix('').as_posix().casefold()
                        if all(term in relative for term in name_terms):
                            paths.add(p)
                def selected_rows():
                    for p in paths:
                        yield from self.db.execute('SELECT path,size,modified,vector FROM image WHERE path=?', (p,))
                nearest = heapq.nlargest(20, candidates(selected_rows()))
                if len(nearest) >= min(20, total - int(source is not None and str(source) in paths)):
                    hits = nearest
            except (ValueError, OSError) as error:
                print(f'Chroma unavailable: {error}', file=sys.stderr)
        backend = 'sqlite' if hits is None else 'chroma'
        if hits is None:
            with closing(self.db.execute('SELECT path,size,modified,vector FROM image ORDER BY path')) as rows:
                hits = heapq.nlargest(20, candidates(rows))
        # Keep exact path evidence independent from visual confidence.
        cutoff = 0.40 if photo else 0.23
        if hits:
            cutoff = max(cutoff, 0.80 * max(s for _, s, _ in hits))
        if not photo and len(hits) >= 2:
            (first, path), (second, _) = heapq.nlargest(2, ((s, p) for _, s, p in hits))
            if 0.175 <= first < cutoff and first - second >= 0.06:
                # A weak leader must also match a photo-caption phrasing.
                prompt = 'a photo of ' + description.rstrip('.')
                check = self.encode('text', self.tokenizer([prompt]).int().numpy())
                row = self.db.execute('SELECT vector FROM image WHERE path=?', (path,)).fetchone()
                if row and float(check @ np.frombuffer(row[0], dtype=np.float32)) >= 0.18:
                    cutoff = first
        specific_document = not photo and DOCUMENT_TYPE.search(text + ' ' + translated)
        matches, alternatives = [], []
        for named, score, path in hits:
            accepted = named or (not qualified_certificate and score >= cutoff)
            if accepted and not named and specific_document:
                row = self.db.execute('SELECT vector FROM image WHERE path=?', (path,)).fetchone()
                accepted = row is not None and score > float(
                    self.printed_page_vector @ np.frombuffer(row[0], dtype=np.float32))
            if accepted:
                matches.append(dict(path=path, score=score, named=named))
            else:
                alternatives.append(dict(path=path, score=score))
        return dict(translation=translated, hits=matches, low_hits=alternatives, backend=backend)


def pick_path(folder):
    import tkinter as tk
    from tkinter import filedialog
    dialog = tk.Tk()
    dialog.withdraw()
    dialog.attributes('-topmost', True)
    try:
        if folder:
            return filedialog.askdirectory(parent=dialog, mustexist=True, title='选择图片文件夹')
        return filedialog.askopenfilename(parent=dialog, title='选择查询图片',
                                          filetypes=[('图片', ' '.join('*' + ext for ext in IMAGE_SUFFIXES))])
    finally:
        dialog.destroy()


def main():
    cache = Path(os.environ.get('VISUAL_LIBRARY_CACHE') or
                 (Path(os.environ['LOCALAPPDATA']) / 'OfflineMultimodalRetrieval'))
    vector_cache = Path(os.environ.get('DOCUMENT_SEMANTIC_CACHE') or cache / 'document-chroma')
    library = Library(cache, vector_cache)
    folder_library = None
    folder_root = None
    for line in sys.stdin:
        try:
            request = json.loads(line)
            action = request['action']
            if action == 'status':
                result = library.status()
            elif action in ('pickFolder', 'pickPhoto'):
                result = dict(path=pick_path(action == 'pickFolder'))
            elif action == 'refresh':
                result = library.refresh(request['directory'])
            elif action == 'search':
                result = library.search(request.get('query', ''), request.get('photo', ''))
            elif action in ('indexHomeFolder', 'homeSearch') and request.get('directory'):
                root = Path(request['directory']).resolve(strict=True)
                if folder_root != root:
                    if folder_library is not None:
                        folder_library.close()
                    key = hashlib.sha256(os.path.normcase(str(root)).encode()).hexdigest()[:24]
                    folder_library = Library(cache / key, vector_cache)
                    folder_root = root
                if action == 'indexHomeFolder':
                    result = folder_library.refresh(root)
                else:
                    status = folder_library.status()
                    if Path(status['root']) != root or status['needs_refresh']:
                        raise ValueError('当前搜索目录已更改，请刷新索引')
                    result = (folder_library.search(query=request['query'], name_root=root)
                              if status['count'] else dict(hits=[], low_hits=[], translation=''))
            elif action == 'homeSearch':
                if not library.status()['root']:
                    library.refresh(ROOT / 'data/sample_images', only_if_unset=True)
                result = library.search(query=request['query'])
            else:
                raise ValueError('未知操作')
            response = dict(ok=True, result=result)
        except Exception as error:
            response = dict(ok=False, error=str(error))
        print(json.dumps(response, ensure_ascii=False), flush=True)
    library.close()
    if folder_library is not None:
        folder_library.close()


if __name__ == '__main__':
    main()
