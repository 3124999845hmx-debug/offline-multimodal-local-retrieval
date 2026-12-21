"""Offline CPU and Chroma checks on synthetic chunks, using real BERT weights."""
import json
from pathlib import Path
import tempfile
from time import perf_counter
import unittest

from document_semantic_worker import DocumentLibrary
from local_vector_store import folder_store


def measure(library, folder, chunks):
    start = perf_counter()
    cold = library.sync(folder, chunks)
    cold_seconds = perf_counter() - start
    start = perf_counter()
    warm = library.sync(folder, chunks)
    warm_seconds = perf_counter() - start
    assert cold["encoded"] == len(chunks) and warm["encoded"] == 0
    assert library.search(chunks[0])["hits"][0]["row"] == 0
    return dict(chunks=len(chunks), cold_seconds=round(cold_seconds, 3),
                warm_seconds=round(warm_seconds, 3), warm_encoded=warm["encoded"])


def main():
    with tempfile.TemporaryDirectory(prefix="bert-timing-") as directory:
        root = Path(directory)
        library = DocumentLibrary(root / "cache")
        # Two windows per chunk, varying where the record ID appears.
        common = "处理服务申请并记录复核结果" * 5
        repeated = [f"{common}编号{i:04d}完成" for i in range(24)]
        varied = [f"编号{i:04d}{common}编号{i:04d}完成" for i in range(24)]
        for label, chunks in [("distinct", varied), ("shared_prefix", repeated)]:
            folder = root / label
            folder.mkdir()
            print(json.dumps({label: measure(library, folder, chunks)}), flush=True)


class BackgroundIndexTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="bert-interrupt-")
        cls.addClassCleanup(cls.temp.cleanup)
        cls.root = Path(cls.temp.name)
        cls.library = DocumentLibrary(cls.root / "cache")

    def test_interrupt_and_recover(self):
        folder = self.root / "resume"
        folder.mkdir()
        chunks = [f"物资采购记录编号{i}" for i in range(35)]
        job = self.library.sync_steps(folder, chunks)
        self.assertEqual(next(job)["completed"], 0)
        saved = next(job)["completed"]
        self.assertTrue(0 < saved < len(chunks))
        with self.assertRaises(ValueError):
            self.library.search(chunks[0])
        job.close()
        result = self.library.sync(folder, chunks[1:] + [chunks[0], chunks[0]])
        self.assertEqual(result["encoded"], len(chunks) - saved)
        self.assertEqual(result["unique"], len(chunks))
        rows = self.library.search(chunks[0])["hits"]
        self.assertEqual({row["row"] for row in rows[:2]}, {34, 35})

    def test_shared_store_available_during_inference(self):
        folder = self.root / "concurrent"
        folder.mkdir()
        encoder = self.library.encoder
        original = encoder.window_sum
        probes = []

        def check_lock(group):
            with folder_store(self.library.cache, folder) as client:
                gallery = client.get_or_create_collection("images-test", embedding_function=None)
                gallery.upsert(ids=["check"], embeddings=[[1., 0.]])
                probes.append(gallery.query(query_embeddings=[[1., 0.]], n_results=1)["ids"][0])
            return original(group)

        encoder.window_sum = check_lock
        try:
            self.library.sync(folder, ["校园图书借阅"])
            self.library.search("借书")
        finally:
            encoder.window_sum = original
        self.assertEqual(probes, [["check"], ["check"]])

    def test_newer_refresh_wins(self):
        folder = self.root / "conflict"
        folder.mkdir()
        stale = self.library.sync_steps(folder, ["旧记录"])
        self.assertFalse(next(stale)["done"])
        other = DocumentLibrary(self.library.cache)
        other.sync(folder, ["最新记录"])
        with self.assertRaisesRegex(ValueError, "其他窗口"):
            next(stale)
        self.assertEqual(other.search("最新记录")["hits"][0]["row"], 0)
        self.assertEqual(other.sync(folder, ["最新记录"])["removed"], 0)


if __name__ == "__main__":
    main()
    unittest.main(verbosity=2)
