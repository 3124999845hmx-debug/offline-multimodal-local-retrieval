"""Model identity shared by the exporter, parity checks, and Windows gallery."""
from pathlib import Path
import os

ROOT = Path(__file__).resolve().parents[1]
MODEL = os.environ.get('VISUAL_MODEL', 'mobileclip2-s0')
if MODEL not in {'mobileclip2-s0', 'mobileclip-s0'}:
    raise ValueError(f'Unsupported VISUAL_MODEL: {MODEL}')
V2 = MODEL == 'mobileclip2-s0'
OUT = ROOT / 'build' / ('visual-deployment-v2' if V2 else 'visual-deployment')
LITE_DIR = ROOT / 'models' / (MODEL + '-lite')


def load_reference():
    if V2:
        import open_clip
        from timm.utils.model import reparameterize_model
        checkpoint = ROOT / 'models/mobileclip2-s0/mobileclip2_s0.pt'
        model, _, preprocess = open_clip.create_model_and_transforms(
            'MobileCLIP2-S0', pretrained=str(checkpoint), image_mean=(0, 0, 0),
            image_std=(1, 1, 1), image_interpolation='bilinear', image_resize_mode='shortest')
        model.eval()
        model = reparameterize_model(model)
        return model, preprocess, open_clip.get_tokenizer('MobileCLIP2-S0')
    import mobileclip
    model, _, preprocess = mobileclip.create_model_and_transforms(
        'mobileclip_s0', pretrained=str(ROOT / 'models/mobileclip_s0.pt'))
    return model.eval(), preprocess, mobileclip.get_tokenizer('mobileclip_s0')
