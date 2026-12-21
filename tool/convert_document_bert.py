"""Export the pinned Chinese BERT encoder in independently convertible TFLite blocks."""
import gc
import hashlib
import json
from pathlib import Path
import struct
import tempfile

import numpy as np
import tensorflow as tf

MODELS = Path(__file__).resolve().parents[1] / "models"
SOURCE = MODELS / "bert-base-chinese" / "model.safetensors"
SHA = "3404a1ffd8da507042e8161013ba2a4fc49858b4e3f8fbf5ce5724f94883aec3"
DEST = MODELS / "bert-base-chinese-lite"
LENGTH = 64


def export():
    with SOURCE.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != SHA:
            raise ValueError("BERT checkpoint checksum mismatch")
        stream.seek(0)
        header = json.loads(stream.read(struct.unpack("<Q", stream.read(8))[0]))
        offset = stream.tell()
    weights = np.memmap(SOURCE, mode="r", dtype=np.uint8)

    def weight(name):
        entry = header["bert." + name]
        start, end = entry["data_offsets"]
        assert entry["dtype"] == "F32"
        return tf.constant(weights[offset + start:offset + end].view("<f4").reshape(entry["shape"]))

    def norm(x, prefix):
        mean, variance = tf.nn.moments(x, axes=[-1], keepdims=True)
        return (x - mean) * tf.math.rsqrt(variance + 1e-12) * weight(prefix + ".gamma") + weight(prefix + ".beta")

    def embeddings(ids):
        tokens = tf.gather(weight("embeddings.word_embeddings.weight"), ids)
        positions = weight("embeddings.position_embeddings.weight")[:LENGTH]
        types = weight("embeddings.token_type_embeddings.weight")[0]
        return norm(tokens + types + positions, "embeddings.LayerNorm")

    def layer(x, mask):
        def dense(v, name):
            key = f"encoder.layer.{i}.{name}"
            return tf.linalg.matmul(v, weight(key + ".weight"), transpose_b=True) + weight(key + ".bias")

        def heads(name):
            return tf.transpose(tf.reshape(dense(x, "attention.self." + name), [LENGTH, 12, 64]), [1, 0, 2])

        logits = tf.matmul(heads("query"), heads("key"), transpose_b=True) / 8.0
        attention = tf.nn.softmax(logits + mask)
        context = tf.reshape(tf.transpose(tf.matmul(attention, heads("value")), [1, 0, 2]), [LENGTH, 768])
        hidden = norm(x + dense(context, "attention.output.dense"), f"encoder.layer.{i}.attention.output.LayerNorm")
        intermediate = tf.nn.gelu(dense(hidden, "intermediate.dense"), approximate=False)
        return norm(hidden + dense(intermediate, "output.dense"), f"encoder.layer.{i}.output.LayerNorm")

    def write(fn, inputs, target):
        fn = tf.function(fn, autograph=False).get_concrete_function(*inputs)
        converter = tf.lite.TFLiteConverter.from_concrete_functions([fn])
        target.write_bytes(converter.convert())

    DEST.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=DEST) as stage:
        stage = Path(stage)
        write(embeddings, [tf.TensorSpec([LENGTH], tf.int32, "ids")], stage / "embeddings.tflite")
        for i in range(12):
            write(layer, [tf.TensorSpec([LENGTH, 768], tf.float32, "hidden"),
                          tf.TensorSpec([LENGTH], tf.float32, "mask")], stage / f"layer-{i}.tflite")
            gc.collect()
        for file in stage.iterdir():
            file.replace(DEST / file.name)
    print(f"Converted 12 encoder layers from {SHA}", flush=True)


if __name__ == "__main__":
    export()
