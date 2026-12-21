"""Independent MobileCLIP probe. Never reads image tags or descriptions."""
import argparse
import json
import time
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--images', type=Path, required=True)
    parser.add_argument('--checkpoint', type=Path, required=True)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--query')
    group.add_argument('--query-image', type=Path)
    args = parser.parse_args()
    if not args.images.is_dir() or not args.checkpoint.is_file():
        parser.error('Image directory and local checkpoint must exist.')
    import torch
    import mobileclip
    from PIL import Image

    started = time.perf_counter()
    model, _, preprocess = mobileclip.create_model_and_transforms(
        'mobileclip_s0', pretrained=str(args.checkpoint))
    model.eval()
    tokenizer = mobileclip.get_tokenizer('mobileclip_s0')
    paths, features, failures = [], [], []
    with torch.inference_mode():
        for path in sorted(args.images.rglob('*')):
            if path.suffix.lower() not in {'.jpg', '.jpeg', '.png'}:
                continue
            try:
                with Image.open(path) as image:
                    tensor = preprocess(image.convert('RGB')).unsqueeze(0)
                features.append(model.encode_image(tensor))
                paths.append(path)
            except Exception as error:
                failures.append({'file': str(path), 'error': str(error)})
        if not features:
            raise RuntimeError('No images successfully encoded.')
        vectors = torch.cat(features)
        vectors = torch.nn.functional.normalize(vectors, dim=-1)
        indexed_seconds = time.perf_counter() - started
        query_started = time.perf_counter()
        if args.query_image:
            with Image.open(args.query_image) as image:
                query = model.encode_image(preprocess(image.convert('RGB')).unsqueeze(0))
        else:
            query = model.encode_text(tokenizer([args.query]))
        query = torch.nn.functional.normalize(query, dim=-1)
        scores = (vectors @ query.T).flatten().tolist()
    results = sorted(zip(paths, scores), key=lambda item: item[1], reverse=True)
    print(json.dumps({
        'model': 'mobileclip_s0', 'device': 'cpu',
        'index_seconds': indexed_seconds,
        'query_seconds': time.perf_counter() - query_started,
        'results': [{'file': str(path), 'cosine': score} for path, score in results],
        'failures': failures,
    }, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
