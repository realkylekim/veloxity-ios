"""Build Companion's mixed-precision NVIDIA MotionBricks SOMA graph offline.

Use --source with the original FP16 graph, or --download to fetch that graph
at export time only. --check validates the shipped graph without importing
ONNX, loading a runtime or accessing the network. Tested with onnx 1.23.2,
protobuf 7.37.0 and numpy 2.5.5. Retain the NVIDIA agreement and NOTICE.txt
in App/CompanionAssets/SOMA when distributing a pack.
"""
import argparse
import hashlib
from pathlib import Path
import re
import tempfile
from urllib.request import urlopen


REVISION = '54fc563aeaaf819a753d72cc9fdc6713989cdd43'
URL = (f'https://media.githubusercontent.com/media/NVlabs/motionbricks/{REVISION}/'
       'motionbricks/assets/onnx/soma/mmm_v6_soma_fp16.onnx')
FP16_SHA256 = '6c9f78e23decbda8e1cfd1b0cc96980ea4b24b3ca2c808d03b058f48f82fc9ef'
FP16_BYTES = 380327058
MIXED_SHA256 = 'f56119e818b143f5d2df28bdb57ca21d72d8321427f2fe90c20724b37443b086'
OUTPUT = Path(__file__).resolve().parents[1] / 'App/CompanionAssets/SOMA/mmm_v6_soma_mixed.onnx'
LAYER = re.compile(r'^/mmm_net/_transformer_model/layers\.(\d+)/')


def verify(path, expected):
    with path.open('rb') as f:
        actual = hashlib.file_digest(f, 'sha256').hexdigest()
    if actual != expected:
        raise ValueError(f'Unexpected SHA-256 for {path.name}: {actual}')
    print(path.name, path.stat().st_size, actual)


def download(path):
    remaining = FP16_BYTES
    with urlopen(URL, timeout=120) as response, path.open('xb') as out:
        while block := response.read(1024 * 1024):
            remaining -= len(block)
            if remaining < 0:
                raise ValueError('Unexpected SOMA download size')
            out.write(block)
    if remaining != 0:
        raise ValueError('Truncated SOMA weights')


def convert(source, output):
    # Validate before parsing. This exporter only targets the pinned graph.
    verify(source, FP16_SHA256)
    import numpy as np
    import onnx
    from onnx import TensorProto as T, helper, numpy_helper

    model = onnx.load(source, load_external_data=False)
    graph = model.graph
    initial = {w.name: w for w in graph.initializer}
    nodes = []
    count = 0

    # Keep the root predictor, decoder and first six pose transformer layers
    # unchanged. Quantizing the root path can change the discrete pose tokens.
    for index, node in enumerate(graph.node):
        match = LAYER.match(node.name)
        if (not match or not 6 <= int(match[1]) <= 15
                or node.op_type not in {'MatMul', 'Gemm'} or node.input[1] not in initial):
            nodes.append(node)
            continue
        prefix = f'Q{index}_'

        def constant(key, tensor):
            name = prefix + key
            graph.initializer.append(numpy_helper.from_array(tensor, name=name))
            return name

        def emit(op, inputs, key, last=False, **attributes):
            name = prefix + key
            result = node.output[0] if last else name
            nodes.append(helper.make_node(op, inputs, [result], name=name, **attributes))
            return result

        matrix = numpy_helper.to_array(initial[node.input[1]]).astype(np.float32)
        if matrix.ndim != 2:
            raise ValueError(f'Expected a linear projection in {node.name}')
        if node.op_type == 'Gemm':
            attrs = {a.name: helper.get_attribute_value(a) for a in node.attribute}
            if attrs.get('transA') or attrs.get('alpha', 1) != 1 or attrs.get('beta', 1) != 1:
                raise ValueError(f'Unsupported Gemm in {node.name}')
            if attrs.get('transB'):
                matrix = matrix.T

        # Symmetric per-output-channel int8 weights, dynamic uint8 activation
        # range per evaluation. Bias is added after restoring the float scale.
        scale = np.maximum(np.max(abs(matrix), axis=0), 1e-9) / 127.
        data = np.rint(matrix / scale).clip(-127, 127).astype(np.int8)
        weight = constant('weight', data)
        weight_scale = constant('scale', scale.astype(np.float32))
        x = emit('Cast', [node.input[0]], 'source', to=T.FLOAT)
        quantized, step, zero = (prefix + k for k in ('qi', 'qs', 'qz'))
        nodes.append(helper.make_node('DynamicQuantizeLinear', [x], [quantized, step, zero],
                                      name=prefix + 'dql'))
        product = emit('MatMulInteger', [quantized, weight, zero], 'mat')
        fp = emit('Cast', [product], 'fp', to=T.FLOAT)
        scales = emit('Mul', [step, weight_scale], 'scales')
        values = emit('Mul', [fp, scales], 'scaled')
        if node.op_type == 'Gemm' and len(node.input) == 3:
            bias = emit('Cast', [node.input[2]], 'bias', to=T.FLOAT)
            values = emit('Add', [values, bias], 'biased')
        emit('Cast', [values], 'out', last=True, to=T.FLOAT16)
        count += 1

    if count != 40:
        raise ValueError(f'Expected 40 linear projections, got {count}')
    live = {key for node in nodes for key in node.input}
    for i in reversed(range(len(graph.initializer))):
        if graph.initializer[i].name not in live:
            del graph.initializer[i]
    del graph.node[:]
    graph.node.extend(nodes)
    onnx.save(model, output)
    onnx.checker.check_model(str(output))
    verify(output, MIXED_SHA256)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--check', action='store_true')
    mode.add_argument('--source', type=Path)
    mode.add_argument('--download', action='store_true')
    parser.add_argument('--output', type=Path, default=OUTPUT)
    args = parser.parse_args()
    if args.check:
        verify(args.output, MIXED_SHA256)
        return
    if args.source and args.source.resolve() == args.output.resolve():
        parser.error('The source graph must be preserved')
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as tmp:
        source = args.source or Path(tmp) / 'source.onnx'
        if args.download:
            download(source)
        packed = Path(tmp) / args.output.name
        convert(source, packed)
        packed.replace(args.output)


if __name__ == '__main__':
    main()
