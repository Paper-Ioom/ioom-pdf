"""Prepare two local CPU graphs from the pinned decoder. Never overwrite the source model."""

from hashlib import sha256
import json
from pathlib import Path
import platform
from tempfile import TemporaryDirectory


def _model_type():
    # See https://github.com/onnx/onnx/blob/main/onnx/onnx.proto
    # Only describe the fields we edit. Protobuf preserves
    # unrecognized fields (including the original weights and attributes).
    # This runs at install time for exactly one SHA-256, not for arbitrary ONNX.
    from google.protobuf import descriptor_pb2, descriptor_pool, message_factory

    schema = descriptor_pb2.FileDescriptorProto(name="ioom_decoder.proto", syntax="proto2")
    field = descriptor_pb2.FieldDescriptorProto

    def message(name, *fields):
        item = schema.message_type.add(name=name)
        for number, key, kind in fields:
            entry = item.field.add(name=key, number=number,
                                   label=field.LABEL_REPEATED if kind.startswith("*") else field.LABEL_OPTIONAL)
            kind = kind.removeprefix("*")
            if kind in ("int32", "int64", "string"):
                entry.type = getattr(field, "TYPE_" + kind.upper())
            else:
                entry.type = field.TYPE_MESSAGE
                entry.type_name = kind

    message("Model", (7, "graph", "Graph"))
    message("Graph", (1, "node", "*Node"), (2, "name", "string"), (5, "initializer", "*Tensor"),
            (11, "input", "*Info"), (12, "output", "*Info"))
    message("Node", (1, "input", "*string"), (2, "output", "*string"), (4, "op_type", "string"))
    message("Tensor", (1, "dims", "*int64"), (2, "data_type", "int32"),
            (7, "int64_data", "*int64"), (8, "name", "string"))
    message("Info", (1, "name", "string"), (2, "type", "Type"))
    message("Type", (1, "tensor_type", "TensorType"))
    message("TensorType", (1, "elem_type", "int32"), (2, "shape", "Shape"))
    message("Shape", (1, "dim", "*Dimension"))
    message("Dimension", (1, "dim_value", "int64"), (2, "dim_param", "string"))
    pool = descriptor_pool.DescriptorPool()
    pool.Add(schema)
    return message_factory.GetMessageClass(pool.FindMessageTypeByName("Model"))


def _split(data):
    from install_formula_ocr import HASHES

    if sha256(data).hexdigest() != HASHES["decoder.onnx"]:
        raise ValueError("Only the bundled formula decoder can be prepared")
    model = _model_type().FromString(data)
    graph = model.graph
    # Propagate dependencies in topological order, including constant-only
    # shape calculations. Cut at the image operands of cross-attention.
    fixed = {"context", *(t.name for t in graph.initializer)}
    outputs = []
    for node in graph.node:
        if fixed.issuperset(node.input):
            fixed.update(node.output)
        elif node.op_type == "Einsum" and node.input[1] in fixed:
            outputs.append(node.input[1])
    if len(set(outputs)) != 8 or len(outputs) != 8:
        raise ValueError("Unexpected cross-attention structure")

    # Build each side by walking backwards from its requested outputs.
    # A constant used on both sides must be retained on both sides.
    def subgraph(destination, roots, stops):
        needed = set(roots)
        selected = []
        for node in reversed(graph.node):
            if needed.intersection(node.output) - stops:
                selected.append(node)
                needed.update(node.input)
        destination.node.extend(reversed(selected))
        destination.initializer.extend(t for t in graph.initializer if t.name in needed)
        destination.input.extend(v for v in graph.input if v.name in needed)

    token_graph = type(graph)(name="decode_token")
    image_graph = type(graph)(name="project_image")
    subgraph(image_graph, outputs, set())
    subgraph(token_graph, ["output"], set(outputs))
    token_graph.output.extend(graph.output)
    if [v.name for v in image_graph.input] != ["context"] or [v.name for v in token_graph.input] != ["x", "mask"]:
        raise ValueError("Unexpected decoder inputs")
    for name in outputs:
        info = image_graph.output.add(name=name)
        tensor = info.type.tensor_type
        tensor.elem_type = 1  # FLOAT
        tensor.shape.dim.add(dim_param="batch_size")
        tensor.shape.dim.add(dim_value=8)
        tensor.shape.dim.add(dim_param="image_length")
        tensor.shape.dim.add(dim_value=64)
        token_graph.input.extend([info])

    # Only the final position goes through the 8,000-way vocabulary head.
    # Keep the entire prefix in every self-attention layer.
    head = token_graph.node[-2]
    if head.op_type != "MatMul" or token_graph.node[-1].op_type != "Add":
        raise ValueError("Unexpected vocabulary head")
    indices = []
    for key, value in (("start", -1), ("end", 2**31 - 1), ("axis", 1)):
        indices.append("ioom_" + key)
        token_graph.initializer.add(name=indices[-1], dims=[1], data_type=7, int64_data=[value])
    crop = type(head)(op_type="Slice", input=[head.input[0], *indices], output=["ioom_last"])
    head.input[0] = "ioom_last"
    token_graph.node.insert(len(token_graph.node) - 2, crop)
    # Preserve the original IR version and operator set in both graphs.
    model.graph.CopyFrom(image_graph)
    image = model.SerializeToString()
    model.graph.CopyFrom(token_graph)
    return image, model.SerializeToString()


def _verify(source, image, step):
    """Reject the fast path on this machine if even one next-token logit changes."""
    import numpy as np
    import onnxruntime as rt

    rt.disable_telemetry_events()
    options = rt.SessionOptions()
    options.intra_op_num_threads = 2
    options.enable_cpu_mem_arena = False
    original, project, decode = (rt.InferenceSession(str(p), options, providers=["CPUExecutionProvider"])
                                 for p in (source, image, step))
    rng = np.random.default_rng(39)
    for patches in (25, 217):
        feed = {"context": rng.standard_normal((1, patches, 256), dtype=np.float32)}
        keys = dict(zip((v.name for v in project.get_outputs()), project.run(None, feed), strict=True))
        for length in (1, 4, 9, 17, 37, 64, 115, 208):
            tokens = {"x": rng.integers(0, 8000, (1, length), dtype=np.int64), "mask": np.ones((1, length), bool)}
            expected = original.run(None, tokens | feed)[0][:, -1:]
            actual = decode.run(None, tokens | keys)[0]
            if not np.array_equal(expected, actual):
                raise ValueError(f"Decoder mismatch at {patches} image positions and {length} tokens")
    return rt.__version__


def prepare(models):
    from install_formula_ocr import digest, HASHES

    source = models / "decoder.onnx"
    with TemporaryDirectory(dir=models) as scratch:
        work = Path(scratch)
        image, step = work / "decoder_image.onnx", work / "decoder_step.onnx"
        for path, blob in zip((image, step), _split(source.read_bytes()), strict=True):
            path.write_bytes(blob)
        del blob
        version = _verify(source, image, step)
        if digest(source) != HASHES[source.name]:
            raise ValueError("Decoder changed during preparation")
        manifest = work / "decoder-v1.json"
        manifest.write_text(json.dumps({"runtime": version, "machine": platform.machine(),
                                        source.name: HASHES[source.name], image.name: digest(image),
                                        step.name: digest(step)}))
        # Publish the manifest last. The worker checks each checksum once
        # before opening the cache, so interrupted updates use the original.
        for path in (image, step, manifest):
            path.replace(models / path.name)


if __name__ == "__main__":
    from install_formula_ocr import ROOT
    prepare(ROOT / "models")
    print("Verified local formula decoder ready.")
