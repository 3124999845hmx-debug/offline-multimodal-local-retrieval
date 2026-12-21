"""Compare exact and HNSW image retrieval in fresh, isolated local libraries."""
import json
import statistics
import tempfile
from pathlib import Path
import time

import numpy as np
from visual_library_worker import Library, ROOT


def ordered(result):
    return [hit['path'] for group in ('hits', 'low_hits') for hit in result[group]]


def real_images(temp):
    lib = Library(temp / 'real')
    root = ROOT / 'data/sample_images'
    cases = [dict(query=q, name_root=root) for q in ('猫', '车', '雪山', 'office', '微信截图')]
    cases += [dict(photo=str(root / 'cat.jpg')), dict(photo=str(ROOT / 'build/visual-fixtures/chelsea.png'))]
    try:
        assert not lib.refresh(root)['failures']
        for case in cases:
            lib.indexed_minimum = 999
            exact = lib.search(**case)
            lib.indexed_minimum = 1
            indexed = lib.search(**case)
            assert indexed.pop('backend') == 'chroma'
            exact.pop('backend')
            assert exact == indexed, case
        def unavailable(*args):
            raise OSError('test: index unavailable')
        lib.indexed_paths = unavailable
        recovered = lib.search(**cases[-1])
        assert recovered.pop('backend') == 'sqlite' and recovered == exact
        return len(cases)
    finally:
        lib.close()


def bench(temp, size):
    root = temp / f'photos-{size}'
    root.mkdir()
    lib = Library(temp / f'cache-{size}')
    rng = np.random.default_rng(42)
    vectors = rng.normal(size=(size, 512)).astype('float32')
    vectors /= np.linalg.norm(vectors, axis=1, keepdims=True)
    queries = rng.normal(size=(15, 512)).astype('float32')
    queries /= np.linalg.norm(queries, axis=1, keepdims=True)
    photo = temp / 'query.jpg'
    photo.touch()
    try:
        with lib.db:
            for i, vector in enumerate(vectors):
                p = root / f'{i:05}.jpg'
                p.touch()
                lib.db.execute('INSERT INTO image VALUES(?,?,?,?)',
                               (str(p), 0, p.stat().st_mtime_ns, vector.tobytes()))
            lib.db.execute('INSERT INTO library VALUES(?,?)', (str(root), lib.version))
        start = time.perf_counter()
        lib.indexed_paths((str(root), lib.version))
        sync_seconds = time.perf_counter() - start
        timings, baseline, recall = {}, [], []
        for backend, threshold in [('sqlite', size + 1), ('chroma', 1)]:
            lib.indexed_minimum = threshold
            ms = []
            for i, query in enumerate(queries):
                lib.image_vector = lambda _, v=query: v
                start = time.perf_counter()
                result = lib.search(photo=photo)
                ms.append(1000 * (time.perf_counter() - start))
                assert result['backend'] == backend
                ids = ordered(result)[:10]
                if backend == 'sqlite':
                    baseline.append(set(ids))
                else:
                    recall.append(len(baseline[i].intersection(ids)) / 10)
            timings[backend] = round(float(np.percentile(ms, 95)), 2)
        return dict(size=size, queries=len(queries), import_seconds=round(sync_seconds, 2),
                    p95_ms=timings, recall_at_10=statistics.mean(recall))
    finally:
        lib.close()


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as folder:
        temp = Path(folder)
        report = dict(real_queries=real_images(temp),
                      synthetic=[bench(temp, size) for size in (256, 2048)])
        print(json.dumps(report), flush=True)
        if any(row['recall_at_10'] < 0.95 for row in report['synthetic']):
            raise SystemExit('Top-10 overlap with the exact reference fell below 95%')
