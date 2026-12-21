"""Score one ranked list per (group, query); synthetic and held-out runs stay separate."""
import argparse
import json
import math
from collections import defaultdict
from pathlib import Path
from statistics import mean


def evaluate(records, k):
    if k < 1:
        raise ValueError('k must be positive')
    seen = set()
    positive, empty = defaultdict(list), defaultdict(list)
    for record in records:
        group, query = record['group'], record['query']
        if (group, query) in seen:
            raise ValueError(f'duplicate judgment in {group}: {query}')
        seen.add((group, query))
        labels, ranked = record['relevance'], record['ranked']
        if len(ranked) != len(set(ranked)) or any(type(v) is not int or v < 0 for v in labels.values()):
            raise ValueError('invalid ranking or relevance grade')
        grades = sorted((v for v in labels.values() if v > 0), reverse=True)
        gains = [labels.get(file, 0) for file in ranked[:k]]
        if not grades:
            empty[group].append(int(bool(ranked)))
            continue
        hits = sum(g > 0 for g in gains)
        def dcg(scores):
            return sum((2**score - 1) / math.log2(i + 2) for i, score in enumerate(scores))
        positive[group].append({
            'precision': hits / k, 'recall': hits / len(grades), 'hit': int(bool(hits)),
            'mrr': next((1 / i for i, g in enumerate(gains, 1) if g > 0), 0),
            'ndcg': dcg(gains) / dcg(grades[:k]),
        })
    output = {}
    for group in sorted(positive.keys() | empty.keys()):
        rows = positive[group]
        output[group] = {
            'answerable': len(rows), 'unanswerable': len(empty[group]),
            'false_return_rate': mean(empty[group]) if empty[group] else None,
            **{key: mean(r[key] for r in rows) if rows else None
               for key in ('precision', 'recall', 'hit', 'mrr', 'ndcg')},
        }
    return output


def evaluate_folder(data, k):
    """Evaluate the same file order used by the labeled folder runner."""
    records = []
    for row in data['queries']:
        records.append({
            'group': row['group'], 'query': row['query'],
            'relevance': dict.fromkeys(row['expected'], 1), 'ranked': row['returned'],
        })
    result = {'k': k, 'groups': evaluate(records, k), 'files': data['metrics']}
    rows = data['queries']
    if 'timings' in data and rows:
        result['index_ms'] = data['timings']
        result['cold_ms'] = {key: value / 1000 for key, value in rows[0]['elapsedUs'].items()}
        # The first query also initialises the local models and semantic index.
        if len(rows) > 1:
            result['warm_count'] = len(rows) - 1
            warm = {}
            for channel in rows[0]['elapsedUs']:
                times = sorted(row['elapsedUs'][channel] / 1000 for row in rows[1:])
                warm[channel] = {
                    f'p{p}': times[math.ceil(p * len(times) / 100) - 1] for p in (50, 95, 99)
                }
            result['warm_ms'] = warm
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('records', type=Path)
    parser.add_argument('-k', type=int, default=5)
    args = parser.parse_args()
    data = json.loads(args.records.read_text(encoding='utf-8'))
    result = (evaluate_folder(data, args.k) if isinstance(data, dict)
              else {'k': args.k, 'groups': evaluate(data, args.k)})
    print(json.dumps(result, ensure_ascii=False, indent=2))
