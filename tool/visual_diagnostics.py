"""Inspect Chinese tokenization and test transformed queries without self matches."""
import json
from pathlib import Path

import mobileclip
import torch
from PIL import Image


def main():
    root = Path(__file__).resolve().parent.parent
    tokenizer = mobileclip.get_tokenizer('mobileclip_s0')
    texts = ['a photo of a cat', 'a photo of a car', 'a mountain landscape',
             'an office with computers', '\u4e00\u53ea\u732b', '\u4e00\u8f86\u6c7d\u8f66',
             '\u5c71\u8109\u98ce\u666f', '\u6709\u7535\u8111\u7684\u529e\u516c\u5ba4']
    tokens = tokenizer(texts)
    report = {'tokenizer': type(tokenizer).__name__, 'tokens': [
        {'text': text, 'non_padding_ids': row[row != 0].tolist()}
        for text, row in zip(texts, tokens)], 'transformed_image_checks': []}
    model, _, preprocess = mobileclip.create_model_and_transforms(
        'mobileclip_s0', pretrained=str(root / 'models/mobileclip_s0.pt'))
    model.eval()
    paths = sorted(p for p in (root / 'data/sample_images').iterdir()
                   if p.suffix.lower() in {'.jpg', '.jpeg', '.png'})
    with torch.inference_mode():
        images = []
        for path in paths:
            with Image.open(path) as image:
                images.append(preprocess(image.convert('RGB')))
        vectors = torch.nn.functional.normalize(model.encode_image(torch.stack(images)), dim=-1)
        for path in paths:
            with Image.open(path) as image:
                image = image.convert('RGB')
                w, h = image.size
                # Query is a different pixel image, kept outside the candidate set.
                cropped = image.crop((w // 10, h // 10, w - w // 10, h - h // 10))
                query = preprocess(cropped).unsqueeze(0)
            vector = torch.nn.functional.normalize(model.encode_image(query), dim=-1)
            scores = (vectors @ vector.T).flatten().tolist()
            ranked = sorted(zip(paths, scores), key=lambda x: x[1], reverse=True)
            report['transformed_image_checks'].append({
                'source': path.name, 'query': 'central 80% crop (not indexed)',
                'top1_pass': ranked[0][0] == path,
                'ranking': [{'file': p.name, 'cosine': s} for p, s in ranked]})
    output = root / 'build/visual_diagnostics.json'
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
