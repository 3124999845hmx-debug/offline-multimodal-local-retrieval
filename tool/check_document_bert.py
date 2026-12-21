"""Offline conversion parity and persisted Chroma acceptance with synthetic documents."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "models/bert-base-chinese"
DOCS = ["华为技术有限公司 实习证明 软件开发岗位。",
        "中航工业 实习证明 飞机装配岗位。",
        "仓库盘点记录，核对货架上剩余的商品数量。",
        "火车票改签需要携带身份证前往车站窗口。",
        "白色的小猫趴在窗台上晒太阳。"]
CASES = [("华为实习证明", 0), ("中航的实习证明", 1), ("清点仓库库存", 2),
         ("如何更改铁路车票的日期", 3), ("在窗边晒太阳的小猫", 4),
         ("腾讯的实习证明", None), ("足球比赛的最终比分", None)]
PARITY = ["华为的实习证明", "检查 inventory 203", "核对商品数量。" * 24]


def reference(path):
    import torch
    from safetensors.torch import load_file
    from transformers import BertConfig, BertModel
    torch.set_num_threads(2)
    model = BertModel(BertConfig.from_json_file(str(SOURCE / "config.json")), add_pooling_layer=False)
    state = {k[5:].replace(".gamma", ".weight").replace(".beta", ".bias"): v
             for k, v in load_file(str(SOURCE / "model.safetensors")).items()
             if k.startswith(("bert.encoder.", "bert.embeddings."))}
    model.load_state_dict(state, strict=True)
    model.eval()
    from tokenizers import Tokenizer
    tokenizer = Tokenizer.from_file(str(SOURCE / "tokenizer.json"))
    vectors = []
    with torch.inference_mode():
        for text in PARITY:
            ids = tokenizer.encode(text, add_special_tokens=False).ids
            vectors_for_text = []
            for start in range(0, len(ids), 62):
                window = torch.tensor([[101, *ids[start:start + 62], 102]])
                vectors_for_text.append(model(input_ids=window).last_hidden_state[0, 1:-1])
            vector = torch.cat(vectors_for_text).mean(dim=0)
            vectors.append(torch.nn.functional.normalize(vector, dim=0).numpy())
    np.save(path, vectors)


def check_shared_store(library, folder):
    import os
    import sqlite3
    import chromadb
    from document_semantic_worker import digest
    from image_chroma_worker import run
    from local_vector_store import folder_store

    folder = Path(folder) / "migration"
    folder.mkdir()
    # Seed the exact Chroma layout of the November document release.
    scope = digest(os.path.normcase(str(folder.resolve())) + library.encoder.version)
    old = chromadb.PersistentClient(path=str(library.cache / scope))
    try:
        legacy = old.create_collection("document-chunks", embedding_function=None)
        legacy.upsert(ids=[digest(DOCS[0])], embeddings=[library.encoder.encode(DOCS[0])])
    finally:
        old.close()
    assert library.sync(folder, DOCS[:1])["encoded"] == 0
    source = folder / "fixture.sqlite3"
    request = dict(root=str(folder), version="synthetic", snapshot="first",
                   source=str(source), cache=str(library.cache), vector=[1.0, 0.0])
    db = sqlite3.connect(source)
    try:
        db.executescript("CREATE TABLE library(root,version); CREATE TABLE image_generation(token);"
                         "CREATE TABLE image(path PRIMARY KEY,size,modified,vector);")
        db.execute("INSERT INTO library VALUES(?,?)", (str(folder), "synthetic"))
        db.execute("INSERT INTO image_generation VALUES('first')")
        db.execute("INSERT INTO image VALUES('one',1,1,?)", (np.array([1, 0], np.float32).tobytes(),))
        db.commit()
        assert run(request) == ["one"]
        with folder_store(library.cache, folder) as client:
            names = [c.name for c in client.list_collections()]
            assert len(names) == 2 and any(n.startswith("images-") for n in names)
        db.execute("DELETE FROM image")
        db.execute("UPDATE image_generation SET token='empty'")
        db.commit()
        assert run(dict(request, snapshot="empty")) == []
        assert library.search("华为")["hits"][0]["row"] == 0
    finally:
        db.close()


def check():
    from document_semantic_worker import DocumentLibrary
    with tempfile.TemporaryDirectory(prefix="bert-reference-") as temp:
        ref = Path(temp) / "reference.npy"
        subprocess.run([str(ROOT / ".venv-mobileclip/Scripts/python.exe"), "-X", "utf8",
                        __file__, "--reference", str(ref)], check=True)
        with tempfile.TemporaryDirectory(prefix="bert-db-") as db:
            library = DocumentLibrary(Path(db))
            dots = [float(expected @ library.encoder.encode(text))
                    for expected, text in zip(np.load(ref), PARITY)]
            assert min(dots) > 0.9999, dots
            started = time.perf_counter()
            cold = library.sync(temp, DOCS)
            seconds = time.perf_counter() - started
            assert cold["encoded"] == len(DOCS)
            rankings = []
            for query, expected in CASES:
                started = time.perf_counter()
                hits = library.search(query)["hits"]
                rankings.append(dict(query=query, expected=expected, hits=hits,
                                     ms=round(1000 * (time.perf_counter() - started), 1)))
            assert library.sync(temp, DOCS)["encoded"] == 0
            assert library.sync(temp, DOCS[:-1])["removed"] == 1
            assert all(h["row"] < 4 for h in library.search("小猫")["hits"])
            assert library.sync(temp + "-other", [DOCS[-1]])["encoded"] == 1
            assert library.search("小猫")["hits"][0]["row"] == 0
            assert library.sync(temp, DOCS[:-1])["encoded"] == 0
            check_shared_store(library, temp)
            report = dict(parity_cosines=dots, cold_seconds=seconds, rankings=rankings)
            log = ROOT / "build/rc-audit/bert-chroma.json"
            log.parent.mkdir(parents=True, exist_ok=True)
            log.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
            print(json.dumps(report, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--reference")
    args = parser.parse_args()
    if args.reference:
        reference(args.reference)
    else:
        check()
