"""Search a folder's HNSW image collection, importing existing MobileCLIP vectors."""
import json
import os
from pathlib import Path
import sqlite3
import sys

os.environ["ANONYMIZED_TELEMETRY"] = "False"
import hashlib
import numpy as np
from local_vector_store import folder_store


def run(req):
    source = Path(req["source"]).resolve(strict=True)
    version = req["version"]
    name = "images-" + hashlib.sha256(version.encode()).hexdigest()
    with folder_store(Path(req["cache"]), req["root"]) as client:
        collection = client.get_or_create_collection(name, embedding_function=None,
            configuration={"hnsw": {"space": "cosine", "ef_search": 320}})
        if (collection.metadata or {}).get("snapshot") != req["snapshot"]:
            db = sqlite3.connect(source.as_uri() + "?mode=ro", uri=True)
            try:
                db.execute("BEGIN")
                state = db.execute("SELECT root,version,token FROM library CROSS JOIN image_generation").fetchone()
                if state != (req["root"], version, req["snapshot"]):
                    raise ValueError("图库刚刚更新，请重试")
                collection.modify(metadata={"snapshot": "updating"})
                known = {}
                for offset in range(0, collection.count(), 512):
                    batch = collection.get(limit=512, offset=offset, include=["metadatas"])
                    known.update(zip(batch["ids"], batch["metadatas"]))
                rows = db.execute("SELECT path,size,modified FROM image ORDER BY path")
                while batch := rows.fetchmany(256):
                    ids, embeddings, metadata = [], [], []
                    for path, size, modified in batch:
                        stamp = {"stamp": f"{size}:{modified}"}
                        if known.pop(path, None) == stamp:
                            continue
                        blob, = db.execute("SELECT vector FROM image WHERE path=?", (path,)).fetchone()
                        ids.append(path)
                        embeddings.append(np.frombuffer(blob, dtype=np.float32))
                        metadata.append(stamp)
                    if ids:
                        collection.upsert(ids=ids, embeddings=embeddings, metadatas=metadata)
                removed = list(known)
                for start in range(0, len(removed), 512):
                    collection.delete(ids=removed[start:start + 512])
                collection.modify(metadata={"snapshot": req["snapshot"]})
            finally:
                db.close()
        if "vector" not in req or not collection.count():
            return []
        hits = collection.query(query_embeddings=[req["vector"]],
                                n_results=min(80, collection.count()), include=[])
        return hits["ids"][0]


if __name__ == "__main__":
    for line in sys.stdin:
        try:
            reply = {"ids": run(json.loads(line))}
        except Exception as exc:
            reply = {"error": str(exc)}
        print(json.dumps(reply), flush=True)
