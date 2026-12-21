"""Export the two fixed-shape MobileCLIP-S0 inference graphs for the Windows converter."""
import json
from pathlib import Path

import mobileclip
import numpy as np
import torch
from torch.fx import Node
from torch.fx.experimental.proxy_tensor import make_fx

from visual_model_config import OUT, ROOT, load_reference


def encode_arg(value):
    if isinstance(value, Node):
        return {'ref': value.name}
    if isinstance(value, (tuple, list)):
        return [encode_arg(v) for v in value]
    if isinstance(value, (torch.dtype, torch.device, torch.memory_format, torch.layout)):
        return str(value)
    return value


@torch.no_grad()
def main():
    OUT.mkdir(parents=True, exist_ok=True)
    model, transform, tokenizer = load_reference()
    model.eval()
    from PIL import Image
    with Image.open(ROOT / 'data/sample_images/cat.jpg') as photo:
        pixel_input = transform(photo.convert('RGB')).unsqueeze(0)
    for kind, encoder, sample in [('image', model.encode_image, pixel_input),
                                  ('text', model.encode_text, tokenizer(['a cat']).int())]:
        torch.backends.mha.set_fastpath_enabled(False)
        with torch.nn.attention.sdpa_kernel(torch.nn.attention.SDPBackend.MATH):
            graph = make_fx(lambda value: encoder(value))(sample)
        nodes, weights = [], {}
        for node in graph.graph.nodes:
            if node.op == 'get_attr':
                weights[node.name] = getattr(graph, node.target).detach().numpy()
            nodes.append(dict(name=node.name, op=node.op, target=str(node.target),
                              args=encode_arg(node.args),
                              kwargs={k: encode_arg(v) for k, v in node.kwargs.items()}))
        np.savez(OUT / f'{kind}.npz', **weights)
        (OUT / f'{kind}.json').write_text(json.dumps(nodes), encoding='utf-8')
        print(kind, sorted({n['target'] for n in nodes if n['op'] == 'call_function'}))


if __name__ == '__main__':
    main()
