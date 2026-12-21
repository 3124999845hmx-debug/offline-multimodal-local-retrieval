"""Run the Windows Lite interpreters against frozen PyTorch inputs and embeddings."""
import json
from pathlib import Path
from statistics import median
from time import perf_counter

import numpy as np
from tensorflow import lite

from visual_model_config import OUT


def unit(vector):
    vector = vector.flatten()
    norm = np.linalg.norm(vector)
    if not np.isfinite(norm) or norm == 0:
        raise ValueError('Invalid embedding')
    return vector / norm


def main():
    cases = json.loads((OUT / 'cases.json').read_text(encoding='utf8'))
    vectors = {'pytorch': {}, 'lite': {}}
    report = dict(pytorch_ms=cases['pytorch_ms'], lite_ms={}, min_cosine={}, cases=[])
    with np.load(OUT / 'reference.npz') as data:
        for kind in ['image', 'text']:
            interpreter = lite.Interpreter(model_path=str(OUT / f'{kind}.tflite'), num_threads=2)
            interpreter.allocate_tensors()
            input_id = interpreter.get_input_details()[0]['index']
            output_id = interpreter.get_output_details()[0]['index']
            duration, similarities = [], []
            for i in range(sum(k.startswith(f'{kind}_input_') for k in data.files)):
                interpreter.set_tensor(input_id, data[f'{kind}_input_{i}'])
                interpreter.invoke()
                times = []
                for _ in range(3):
                    start = perf_counter()
                    interpreter.invoke()
                    times.append((perf_counter() - start) * 1000)
                duration.append(median(times))
                a = unit(data[f'{kind}_vector_{i}'])
                b = unit(interpreter.get_tensor(output_id))
                similarities.append(float(a @ b))
                vectors['pytorch'][kind, i] = a
                vectors['lite'][kind, i] = b
            report['lite_ms'][kind] = median(duration)
            report['min_cosine'][kind] = min(similarities)
    for case in cases['cases']:
        row = dict(case)
        for backend, entries in vectors.items():
            query = entries[case['kind'], case['index']]
            scores = [(name, float(entries['image', i] @ query))
                      for i, name in enumerate(cases['gallery'])]
            row[backend] = [name for name, _ in sorted(scores, key=lambda t: -t[1])]
        report['cases'].append(row)
        print(row['input'], row['expected'], row['pytorch'][0], row['lite'][0])
    report['top1_agreement'] = all(r['pytorch'][0] == r['lite'][0] for r in report['cases'])
    report['full_order_agreement'] = all(r['pytorch'] == r['lite'] for r in report['cases'])
    (OUT / 'results.json').write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf8')
    print({k: v for k, v in report.items() if k != 'cases'})
    if not report['top1_agreement'] or min(report['min_cosine'].values()) < 0.999:
        raise SystemExit('Runtime parity failed.')


if __name__ == '__main__':
    main()
