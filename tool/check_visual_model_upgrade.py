"""Exercise v1 -> default model migration against a disposable copy of the index."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def request(cache, model, operations):
    env = dict(os.environ, VISUAL_LIBRARY_CACHE=cache)
    env.pop('VISUAL_MODEL', None)
    if model:
        env['VISUAL_MODEL'] = model
    completed = subprocess.run([sys.executable, '-X', 'utf8', 'tool/visual_library_worker.py'],
                               cwd=ROOT, env=env, check=True, timeout=180,
                               input=''.join(json.dumps(op) + '\n' for op in operations),
                               capture_output=True, encoding='utf8')
    responses = [json.loads(line) for line in completed.stdout.splitlines()]
    assert len(responses) == len(operations), responses
    return responses


def main():
    refresh = dict(action='refresh', directory=str(ROOT / 'data/sample_images'))
    search = dict(action='search', photo=str(ROOT / 'build/visual-fixtures/chelsea.png'))
    with tempfile.TemporaryDirectory() as cache:
        old, = request(cache, 'mobileclip-s0', [refresh])
        status, blocked, rebuilt, hit, reused = request(
            cache, None, [dict(action='status'), search, refresh, search, refresh])
        assert old['result']['model'] == 'mobileclip-s0'
        assert status['result']['model'] == 'mobileclip2-s0' and status['result']['needs_refresh']
        assert not blocked['ok'] and '刷新' in blocked['error']
        count = old['result']['count']
        assert count > 0 and rebuilt['result']['encoded'] == count and rebuilt['result']['reused'] == 0
        assert Path(hit['result']['hits'][0]['path']).name == 'cat.jpg'
        assert reused['result']['encoded'] == 0 and reused['result']['reused'] == count
        print(f'PASS old-model search blocked, {count} rebuilt, cat retrieved, {count} reused.')


if __name__ == '__main__':
    main()
