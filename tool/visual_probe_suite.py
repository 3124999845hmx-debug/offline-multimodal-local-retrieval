"""Run repeatable smoke checks against the standalone visual probe."""
import json
import subprocess
import sys
from pathlib import Path


def main():
    root = Path(__file__).resolve().parent.parent
    cases = [
        ('cat_en', ['--query', 'a photo of a cat'], 'cat.jpg'),
        ('car_en', ['--query', 'a photo of a car'], 'car.jpg'),
        ('mountain_en', ['--query', 'a mountain landscape'], 'mountain.jpg'),
        ('office_en', ['--query', 'an office with computers'], 'office.jpg'),
        ('cat_zh', ['--query', '\u4e00\u53ea\u732b'], 'cat.jpg'),
        ('car_zh', ['--query', '\u4e00\u8f86\u6c7d\u8f66'], 'car.jpg'),
        ('mountain_zh', ['--query', '\u5c71\u8109\u98ce\u666f'], 'mountain.jpg'),
        ('office_zh', ['--query', '\u6709\u7535\u8111\u7684\u529e\u516c\u5ba4'], 'office.jpg'),
        ('self_image_only', ['--query-image', 'data/sample_images/cat.jpg'], 'cat.jpg'),
    ]
    records = []
    for name, query, expected in cases:
        run = subprocess.run([
            sys.executable, '-X', 'utf8', str(root / 'tool/visual_probe.py'),
            '--images', 'data/sample_images', '--checkpoint', 'models/mobileclip_s0.pt',
            *query,
        ], cwd=root, capture_output=True, encoding='utf-8', timeout=300)
        record = {'case': name, 'expected': expected, 'exit_code': run.returncode,
                  'stderr': run.stderr}
        if run.returncode == 0:
            try:
                result = json.loads(run.stdout)
                record['output'] = result
                record['top1_pass'] = Path(result['results'][0]['file']).name == expected
            except (ValueError, KeyError, IndexError) as error:
                record['parse_error'] = str(error)
                record['stdout'] = run.stdout
        else:
            record['stdout'] = run.stdout
        records.append(record)
        print(name, record.get('top1_pass', False), flush=True)
        output = root / 'build/visual_probe_results.json'
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(records, ensure_ascii=False, indent=2), encoding='utf-8')
    print('Report:', output, flush=True)


if __name__ == '__main__':
    main()
