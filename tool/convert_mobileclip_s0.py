"""Lower the fixed-shape S0 inference operators from export_visual_graph.py to Lite."""
import json
from pathlib import Path

import numpy as np
import tensorflow as tf

from visual_model_config import OUT


def convolution(x, weight, bias, stride, pad, dilation, transposed, out_pad, groups):
    assert not transposed and out_pad == [0, 0] and dilation == [1, 1]
    channels = int(x.shape[1])
    x = tf.transpose(x, [0, 2, 3, 1])
    x = tf.pad(x, [[0, 0], [pad[0]] * 2, [pad[1]] * 2, [0, 0]])
    if groups != channels or weight.shape[1] != 1:
        assert channels == groups * weight.shape[1]
        y = tf.nn.conv2d(x, tf.transpose(weight, [2, 3, 1, 0]), stride, 'VALID')
    else:
        kernel = tf.reshape(tf.transpose(weight, [2, 3, 0, 1]),
                            [weight.shape[2], weight.shape[3], channels, weight.shape[0] // channels])
        y = tf.nn.depthwise_conv2d(x, kernel, [1, *stride, 1], 'VALID')
    if bias is not None:
        y = tf.nn.bias_add(y, bias)
    return tf.transpose(y, [0, 3, 1, 2])


def batch_norm(x, weight, bias, mean, var, training, momentum, eps):
    assert not training
    shape = [1, -1] + [1] * (len(x.shape) - 2)
    scale = weight * tf.math.rsqrt(var + eps)
    return (x * tf.reshape(scale, shape) + tf.reshape(bias - mean * scale, shape), None, None)


def layer_norm(x, shape, weight, bias, eps):
    axes = list(range(len(x.shape) - len(shape), len(x.shape)))
    mean, var = tf.nn.moments(x, axes, keepdims=True)
    inv = tf.math.rsqrt(var + eps)
    return (x - mean) * inv * weight + bias, mean, inv


def transpose_axes(x, a, b):
    axes = list(range(len(x.shape)))
    axes[a], axes[b] = axes[b], axes[a]
    return tf.transpose(x, axes)


def slice_axis(x, axis, start=0, end=None, step=1):
    indices = [slice(None)] * len(x.shape)
    indices[axis] = slice(start, min(end, x.shape[axis]) if end is not None else None, step)
    return x[tuple(indices)]


def split_axis(x, size, axis=0):
    length = int(x.shape[axis])
    sizes = [size] * (length // size) + ([length % size] if length % size else [])
    return tf.split(x, sizes, axis=axis)


OPS = {
    '_safe_softmax': lambda x, axis, *args: tf.nn.softmax(x, axis=axis),
    'split': split_axis, 'slice': slice_axis,
    'convolution': convolution, 'native_batch_norm': batch_norm, 'native_layer_norm': layer_norm,
    'mul': tf.multiply, 'add': tf.add, 'gelu': tf.nn.gelu, 'sigmoid': tf.sigmoid,
    'relu': tf.nn.relu, 'relu_': tf.nn.relu, 'view': tf.reshape, '_unsafe_view': tf.reshape,
    'mean': tf.reduce_mean, 'permute': tf.transpose, 'transpose': transpose_axes,
    't': tf.transpose, 'mm': tf.matmul, 'bmm': tf.matmul,
    'addmm': lambda bias, a, b: bias + tf.matmul(a, b),
    'unbind': lambda x, axis=0: tf.unstack(x, axis=axis), 'expand': tf.broadcast_to,
    '_softmax': lambda x, axis, promote: tf.nn.softmax(x, axis=axis),
    'clone': lambda x, **kw: x, 'empty': lambda size, **kw: tf.zeros(size, tf.uint8),
    'avg_pool2d': lambda x, kernel: tf.transpose(tf.nn.avg_pool2d(
        tf.transpose(x, [0, 2, 3, 1]), kernel, kernel, 'VALID'), [0, 3, 1, 2]),
    'embedding': tf.gather, 'unsqueeze': tf.expand_dims, 'squeeze': tf.squeeze,
    'select': lambda x, axis, i: tf.gather(x, i, axis=axis),
    'arange': lambda end, **kw: tf.range(end, dtype=tf.int32),
    'argmax': lambda x, axis: tf.argmax(x, axis, output_type=tf.int32),
    'index': lambda x, indices: tf.gather_nd(x, tf.stack(indices, axis=-1)),
    'getitem': lambda x, i: x[i],
}


def convert(kind):
    nodes = json.loads((OUT / f'{kind}.json').read_text())
    with np.load(OUT / f'{kind}.npz') as data:
        weights = dict(data)
    with np.load(OUT / 'reference.npz') as data:
        sample = data[f'{kind}_input_0']

    @tf.function(autograph=False, input_signature=[tf.TensorSpec(sample.shape, sample.dtype)])
    def forward(x):
        values = {}

        def resolve(arg):
            if isinstance(arg, dict):
                return values[arg['ref']]
            if isinstance(arg, list):
                return [resolve(v) for v in arg]
            return arg

        for node in nodes:
            name = node['name']
            if node['op'] == 'placeholder':
                values[name] = x
            elif node['op'] == 'get_attr':
                values[name] = tf.constant(weights[name])
            elif node['op'] == 'output':
                return resolve(node['args'][0])
            else:
                op = node['target']
                key = 'getitem' if op == '<built-in function getitem>' else op.split('.')[1]
                values[name] = OPS[key](*resolve(node['args']), **node['kwargs'])

    converter = tf.lite.TFLiteConverter.from_concrete_functions([forward.get_concrete_function()])
    (OUT / f'{kind}.tflite').write_bytes(converter.convert())


if __name__ == '__main__':
    import sys
    for kind in sys.argv[1:] or ['image', 'text']:
        convert(kind)
