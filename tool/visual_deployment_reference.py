"""Freeze model inputs and score a small held-out retrieval set before conversion."""
import hashlib
import json
from pathlib import Path
from statistics import median
from time import perf_counter

import mobileclip
import numpy as np
from PIL import Image
import torch
from transformers import MarianMTModel, MarianTokenizer

from visual_model_config import OUT, ROOT, load_reference


def timed(encode, tensor):
    encode(tensor)
    durations = []
    for _ in range(3):
        start = perf_counter()
        vector = encode(tensor)
        durations.append((perf_counter() - start) * 1000)
    return vector.numpy(), median(durations)


@torch.inference_mode()
def main():
    torch.set_num_threads(2)
    OUT.mkdir(parents=True, exist_ok=True)
    model, preprocess, tokenizer = load_reference()
    model.eval()
    samples = ROOT / 'data/sample_images'
    extra = ROOT / 'build/visual-fixtures'
    files = sorted(p for p in samples.iterdir() if p.suffix.lower() in {'.jpg', '.png'})
    gallery = files + [extra / 'dog1.jpg']
    queries = [extra / 'dog2.jpg', extra / 'chelsea.png']
    photos = gallery + queries
    hashes = [hashlib.sha256(p.read_bytes()).hexdigest() for p in photos]
    if len(set(hashes)) != len(hashes):
        raise ValueError('Duplicate photo in gallery/query split')
    prompts = [('a household pet that meows', '家里养的猫咪', 'cat.jpg'),
               ('a canine pet with fur', '一只毛茸茸的狗', 'dog1.jpg'),
               ('a vehicle driven on a road', '一辆在路面行驶的车', 'car.jpg'),
               ('a view of mountain peaks', '高山上的山峰', 'mountain.jpg')]
    mt_dir = ROOT / 'models/opus-mt-zh-en'
    mt = MarianMTModel.from_pretrained(mt_dir, local_files_only=True).eval()
    mt_tok = MarianTokenizer.from_pretrained(mt_dir, local_files_only=True)
    translated = mt_tok.batch_decode(mt.generate(**mt_tok([p[1] for p in prompts],
        return_tensors='pt', padding=True), max_new_tokens=80), skip_special_tokens=True)
    texts, cases = [], []
    for (en, zh, target), translation in zip(prompts, translated, strict=True):
        for language, value in [('en', en), ('zh_native', zh), ('zh_translated', translation)]:
            cases.append(dict(kind='text', index=len(texts), language=language, input=value,
                              original=zh if language != 'en' else en, expected=target))
            texts.append(value)
    for i, (p, expected) in enumerate(zip(queries, ['dog1.jpg', 'cat.jpg'], strict=True)):
        cases.append(dict(kind='image', index=len(gallery)+i, input=p.name, expected=expected))
    arrays, times = {}, {}
    for kind, items, encoder in [('image', photos, model.encode_image), ('text', texts, model.encode_text)]:
        durations = []
        for i, item in enumerate(items):
            if kind == 'image':
                with Image.open(item) as photo:
                    tensor = preprocess(photo.convert('RGB')).unsqueeze(0)
            else:
                tensor = tokenizer([item]).int()
            vector, ms = timed(encoder, tensor)
            arrays[f'{kind}_input_{i}'] = tensor.numpy()
            arrays[f'{kind}_vector_{i}'] = vector
            durations.append(ms)
        times[kind] = median(durations)
    np.savez(OUT / 'reference.npz', **arrays)
    info = dict(gallery=[p.name for p in gallery], cases=cases, pytorch_ms=times,
                sha256=dict(zip([p.name for p in photos], hashes, strict=True)))
    (OUT / 'cases.json').write_text(json.dumps(info, ensure_ascii=False, indent=2), encoding='utf8')


if __name__ == '__main__':
    main()
