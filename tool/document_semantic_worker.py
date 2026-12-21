"""Local-only Chinese BERT/TFLite inference and persistent Chroma chunk search."""
import hashlib
from contextlib import contextmanager
from functools import lru_cache
import json
import os
from pathlib import Path
import sys
from time import monotonic
from uuid import uuid4

MODELS = Path(__file__).resolve().parents[1] / "models"
sys.path.insert(0, str(MODELS / "litert-runtime"))
os.environ["ANONYMIZED_TELEMETRY"] = "False"
os.environ["HF_HUB_OFFLINE"] = "1"

import chromadb
from ai_edge_litert.interpreter import Interpreter
from chromadb.config import Settings
from filelock import FileLock
from local_vector_store import default_cache, folder_store
import numpy as np
from tokenizers import Tokenizer


def digest(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


class Encoder:
    def __init__(self):
        tokenizer = MODELS / "bert-base-chinese/tokenizer.json"
        self.tokenizer = Tokenizer.from_file(str(tokenizer))
        self.tokenizer.no_padding()
        self.tokenizer.no_truncation()
        self.blocks = []
        version = hashlib.sha256(tokenizer.read_bytes() + b"mean-content-window62-v1")
        for name in ["embeddings"] + [f"layer-{i}" for i in range(12)]:
            path = MODELS / "bert-base-chinese-lite" / (name + ".tflite")
            with path.open("rb") as stream:
                version.update(hashlib.file_digest(stream, "sha256").digest())
            runtime = Interpreter(model_path=str(path), num_threads=2)
            runtime.allocate_tensors()
            inputs = {entry["name"]: entry["index"] for entry in runtime.get_input_details()}
            self.blocks.append((runtime, inputs, runtime.get_output_details()[0]["index"]))
        self.version = version.hexdigest()

    def window_sum(self, group):
        ids = np.zeros(64, np.int32)
        ids[:len(group) + 2] = [101, *group, 102]
        mask = np.full(64, -10000, np.float32)
        mask[:len(group) + 2] = 0
        runtime, inputs, output = self.blocks[0]
        runtime.set_tensor(inputs["ids"], ids)
        runtime.invoke()
        hidden = runtime.get_tensor(output)
        for runtime, inputs, output in self.blocks[1:]:
            runtime.set_tensor(inputs["hidden"], hidden)
            runtime.set_tensor(inputs["mask"], mask)
            runtime.invoke()
            hidden = runtime.get_tensor(output)
        return hidden[1:len(group) + 1].sum(axis=0, dtype=np.float64)

    def encode(self, text, window_sum=None):
        tokens = self.tokenizer.encode(text, add_special_tokens=False).ids
        if not tokens:
            raise ValueError("没有可编码的词")
        pooled = np.zeros(768, np.float64)
        window_sum = window_sum or self.window_sum
        for offset in range(0, len(tokens), 62):
            pooled += window_sum(tuple(tokens[offset:offset + 62]))
        norm = np.linalg.norm(pooled)
        if not np.isfinite(norm) or norm == 0:
            raise ValueError("BERT 编码异常")
        return (pooled / norm).astype(np.float32)


class DocumentLibrary:
    def __init__(self, cache):
        self.encoder = Encoder()
        self.cache = cache
        self.cache.mkdir(parents=True, exist_ok=True)
        self.snapshot = None

    @contextmanager
    def collection(self):
        # Serialize the full client lifetime for this on-disk Chroma store.
        with folder_store(self.cache, self.directory) as client:
            yield client.get_or_create_collection("documents-" + self.encoder.version, embedding_function=None,
                configuration={"hnsw": {"space": "cosine"}})

    def sync(self, directory, chunks):
        for result in self.sync_steps(directory, chunks):
            if result["done"]:
                return {key: result[key] for key in ("encoded", "removed", "unique")}

    def sync_steps(self, directory, chunks):
        """Yield only outside the store lock, with each completed batch durable."""
        self.snapshot = None
        scope = digest(os.path.normcase(str(Path(directory).resolve())) + self.encoder.version)
        self.lock = FileLock(str(self.cache / (scope + ".lock")), timeout=10)
        self.directory = directory
        self.marker = self.cache / (scope + ".documents.snapshot")
        self.store = self.cache / scope
        rows = {}
        contents = {}
        for i, text in enumerate(chunks):
            key = digest(text)
            rows.setdefault(key, []).append(i)
            contents[key] = text
        snapshot = digest("".join(sorted(rows)))
        ticket = "building-" + uuid4().hex
        with self.collection() as collection:
            existing = set(collection.get(include=[])["ids"])
            missing = sorted(contents.keys() - existing)
            self.marker.write_text(ticket, encoding="ascii")
            # Reuse verified content-addressed vectors from the previous store.
            if missing and (self.store / "chroma.sqlite3").is_file():
                with self.lock:
                    old = chromadb.PersistentClient(path=str(self.store), settings=Settings(anonymized_telemetry=False))
                    try:
                        legacy = old.get_collection("document-chunks", embedding_function=None)
                        for start in range(0, len(missing), 256):
                            saved = legacy.get(ids=missing[start:start + 256], include=["embeddings"])
                            if saved["ids"]:
                                collection.upsert(ids=saved["ids"], embeddings=saved["embeddings"])
                                existing.update(saved["ids"])
                    finally:
                        old.close()
                missing = sorted(contents.keys() - existing)
            removed = sorted(existing - contents.keys())
            if not missing:
                self._finish(collection, removed, rows, snapshot)

        # Each 62-token window is encoded independently. Reuse only exact
        # token sequences, with a bounded cache local to this one sync.
        window_sum = lru_cache(maxsize=1024)(self.encoder.window_sum)
        encoded = 0
        while encoded < len(missing):
            yield {"done": False, "completed": len(rows) - len(missing) + encoded,
                   "unique": len(rows)}
            start = encoded
            vectors = []
            deadline = monotonic() + 1.5
            for key in missing[start:start + 32]:
                vectors.append(self.encoder.encode(contents[key], window_sum))
                if monotonic() >= deadline:
                    break
            encoded += len(vectors)
            with self.collection() as collection:
                # A different window may have refreshed this folder while
                # BERT was running. Never publish or prune a newer snapshot.
                if not self.marker.exists() or self.marker.read_text(encoding="ascii") != ticket:
                    raise ValueError("文档目录已在其他窗口更新，请刷新索引")
                collection.upsert(ids=missing[start:encoded], embeddings=vectors)
                if encoded == len(missing):
                    self._finish(collection, removed, rows, snapshot)
        yield {"done": True, "completed": len(rows), "encoded": encoded,
               "removed": len(removed), "unique": len(rows)}

    def _finish(self, collection, removed, rows, snapshot):
        for start in range(0, len(removed), 512):
            collection.delete(ids=removed[start:start + 512])
        self.marker.write_text(snapshot, encoding="ascii")
        self.rows, self.snapshot = rows, snapshot

    def search(self, query):
        if self.snapshot is None:
            raise ValueError("文档语义索引待刷新")
        vector = self.encoder.encode(query) if self.rows else None
        with self.collection() as collection:
            if not self.marker.exists() or self.marker.read_text(encoding="ascii") != self.snapshot:
                self.snapshot = None
                raise ValueError("文档目录已在其他窗口更新，请刷新索引")
            if not self.rows:
                return {"hits": []}
            result = collection.query(query_embeddings=[vector],
                                           n_results=min(30, len(self.rows)), include=["distances"])
            hits = [{"row": row, "score": 1.0 - distance}
                    for key, distance in zip(result["ids"][0], result["distances"][0])
                    for row in self.rows[key]]
            return {"hits": hits}


def main():
    library = None
    pending = None
    for line in sys.stdin:
        try:
            req = json.loads(line)
            if library is None:
                cache = os.environ.get("DOCUMENT_SEMANTIC_CACHE")
                library = DocumentLibrary(Path(cache) if cache else default_cache())
            action = req["action"]
            if action in ("sync", "begin", "cancel"):
                pending = None
            if action == "sync":
                result = library.sync(req["directory"], json.loads(req["chunks"]))
            elif action in ("begin", "next"):
                if action == "begin":
                    pending = library.sync_steps(req["directory"], json.loads(req["chunks"]))
                if pending is None:
                    raise ValueError("没有正在建立的语义索引")
                result = next(pending)
                if result["done"]:
                    pending = None
            elif action == "cancel":
                result = {}
            elif action == "search":
                result = library.search(req["query"])
            else:
                raise ValueError("未知操作")
            response = {"ok": True, "result": result}
        except Exception as exc:
            pending = None
            response = {"ok": False, "error": str(exc)}
        print(json.dumps(response, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
