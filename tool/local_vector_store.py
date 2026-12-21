"""One local Chroma store per selected folder, shared by the search workers."""
from contextlib import contextmanager
import hashlib
import os
from pathlib import Path

import chromadb
from chromadb.config import Settings
from filelock import FileLock


def default_cache():
    return Path(os.environ["LOCALAPPDATA"]) / "OfflineMultimodalRetrieval" / "document-chroma"


@contextmanager
def folder_store(cache, root):
    cache.mkdir(parents=True, exist_ok=True)
    scope = hashlib.sha256(os.path.normcase(str(Path(root).resolve())).encode()).hexdigest()
    with FileLock(str(cache / (scope + ".lock")), timeout=10):
        client = chromadb.PersistentClient(path=str(cache / scope), settings=Settings(anonymized_telemetry=False))
        try:
            yield client
        finally:
            client.close()
