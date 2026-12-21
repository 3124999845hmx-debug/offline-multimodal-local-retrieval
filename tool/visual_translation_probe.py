"""Compare native Chinese and offline OPUS-MT translations on the same image index."""
import argparse
import json
from pathlib import Path

import mobileclip
import torch
from PIL import Image
from transformers import MarianMTModel, MarianTokenizer


ROOT = Path(__file__).resolve().parent.parent
CASES = [('一只猫', 'cat.jpg'), ('一辆汽车', 'car.jpg'), ('山脉风景', 'mountain.jpg'),
         ('有电脑的办公室', 'office.jpg')]


@torch.inference_mode()
def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--query', help='Test one freeform Chinese query')
    args = parser.parse_args()
    if args.query is not None and not args.query.strip():
        parser.error('Query must contain text.')
    cases = [(args.query, None)] if args.query else CASES
    texts = [text for text, _ in cases]
    directory = ROOT / 'models/opus-mt-zh-en'
    mt_tokens = MarianTokenizer.from_pretrained(directory, local_files_only=True)
    translator = MarianMTModel.from_pretrained(directory, local_files_only=True).eval()
    inputs = mt_tokens(texts, padding=True, return_tensors='pt')
    translated = mt_tokens.batch_decode(translator.generate(**inputs, max_new_tokens=80),
                                        skip_special_tokens=True)
    model, _, transform = mobileclip.create_model_and_transforms(
        'mobileclip_s0', pretrained=str(ROOT / 'models/mobileclip_s0.pt'))
    model.eval()
    tokenizer = mobileclip.get_tokenizer('mobileclip_s0')
    files = sorted(p for p in (ROOT / 'data/sample_images').iterdir()
                   if p.suffix.lower() in {'.jpg', '.jpeg', '.png'})
    images = []
    for path in files:
        with Image.open(path) as image:
            images.append(transform(image.convert('RGB')))
    normalize = torch.nn.functional.normalize
    vectors = normalize(model.encode_image(torch.stack(images)), dim=-1)

    def ranking(query):
        vector = normalize(model.encode_text(tokenizer([query])), dim=-1)
        order = (vectors @ vector.T).flatten().argsort(descending=True)
        return [files[i].name for i in order.tolist()]

    rows = []
    for (query, expected), english in zip(cases, translated, strict=True):
        rows.append(dict(query=query, translation=english, expected=expected,
                         direct=ranking(query), translated=ranking(english)))
    report = json.dumps(rows, ensure_ascii=False, indent=2)
    if not args.query:
        output = ROOT / 'build/visual_translation_results.json'
        output.parent.mkdir(exist_ok=True)
        output.write_text(report, encoding='utf-8')
    print(report)


if __name__ == '__main__':
    main()
