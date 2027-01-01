"""Bake the pinned NVIDIA Audio2Face-3D Claire release for Companion.

Requires numpy, onnx, onnxruntime including quantization. Pass the local
snapshot directory with the matching NVIDIA agreement saved as License.pdf.
Inputs are not fetched at runtime. No speech data is required to bake.
"""
from pathlib import Path
from tempfile import TemporaryDirectory
import argparse
import hashlib
import json
import shutil

import numpy as np
import onnx
from onnx import TensorProto, helper, numpy_helper
from onnxruntime.quantization import QuantType, quantize_dynamic

REV = 'a46eafb067adfdd7cc8f5c7941586b309004561c'
SOURCE = 'https://huggingface.co/nvidia/Audio2Face-3D-v2.3.1-Claire'
LICENSE = 'https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/'
DIGESTS = {
    'network.onnx': '6bb7a3a3c22491960e71a14742891e0d7205d7c80414aebe326cad82fd6867c3',
    'implicit_emo_db.npz': '562ee9fac5eded20753eb40230519a7304156c177f52d9aa44580d5cf57c0447',
    'model_data.npz': '4c2205365533790add8219170b9505960e31d2fca82708f2e3db31c5ccf092a4',
    'bs_skin.npz': 'cc94a937af9438f007b811b3f686015d7e96fc0ce964974905e130724ff1c4db',
    'bs_skin_config.json': '8580023e66336320e3802efe5c9be8a72fd5aa6162561d27225a056565345e4c',
    'License.pdf': '4d2fb590aa9b30c47f2058bff17291df7fa2aa0c1bd775a20703da9bb267cfab',
}
# The order is shared with CompanionClaire. Keep jaw and opposing muscles
# separate so the playback-time viseme clock can enforce lip closures.
FEATURES = (
    'jawOpen', 'mouthClose', 'mouthFunnel', 'mouthPucker',
    'mouthSmileLeft', 'mouthSmileRight', 'mouthFrownLeft', 'mouthFrownRight',
    'mouthStretch', 'mouthLowerDown', 'mouthPress', 'mouthUpperUp',
    'eyeSquintLeft', 'eyeSquintRight', 'eyeWideLeft', 'eyeWideRight',
    'browDownLeft', 'browDownRight', 'browInnerUp', 'browOuterUpLeft',
    'browOuterUpRight', 'cheekSquintLeft', 'cheekSquintRight', 'cheekPuff'
)


def projection(source):
    """Fuse dense PCA reconstruction and a regularized, masked face solve."""
    active = json.loads((source/'bs_skin_config.json').read_bytes())['blendshape_params']['bsSolveActivePoses']
    with np.load(source/'bs_skin.npz',allow_pickle=False) as bs:
        names = [n.decode() for n, keep in zip(bs['poseNames'][1:],active,strict=True) if keep]
        mask = bs['frontalMask']
        basis = np.stack([bs[name][mask].ravel() for name in names]).astype('f8')
        neutral = bs['neutral'][mask]
    with np.load(source/'model_data.npz',allow_pickle=False) as model:
        skin = model['shapes_matrix_skin'][:,mask].reshape(140,-1)
        bias = (model['shapes_mean_skin'][mask]-neutral).reshape(1,-1)
    gram = basis @ basis.T
    solve = np.linalg.solve(gram + .02*np.diag(np.diag(gram)), basis @ np.vstack([skin,bias]).T)
    def channel(name):
        if name in names:
            return solve[names.index(name)]
        return (solve[names.index(name+'Left')] + solve[names.index(name+'Right')]) * .5
    return np.stack([channel(name) for name in FEATURES],axis=1).astype('f4')


def adapt(source):
    net = onnx.load(source/'network.onnx')
    graph = net.graph
    # The pinned release slices 16 implicit values before ten explicit ones.
    # Its first 140 outputs are the skin basis. Skip unused tongue, jaw
    # geometry and eyeball matrices on PMX rigs.
    with np.load(source/'implicit_emo_db.npz',allow_pickle=False) as db:
        i = list(db['emo_spec_names']).index(b'cp1_neutral')
        style = db['emo_db'][db['emo_spec_start'][i]+212].reshape(1,1,16)
    needed = {'2224'}
    retained = []
    for node in reversed(graph.node):
        if needed.intersection(node.output) and node.name not in ('Slice_4','Slice_9'):
            retained.append(node)
            needed.update(node.input)
    assert {'132','137'} <= needed
    del graph.node[:]
    graph.node.extend(reversed(retained))
    for init in list(graph.initializer):
        if init.name not in needed:
            graph.initializer.remove(init)
    for node in graph.node:
        for i,x in enumerate(node.input):
            if x == '137':
                node.input[i] = 'emotion'
    for port in graph.input:
        port.type.tensor_type.shape.dim[0].dim_value = 1
        if port.name == 'emotion':
            port.type.tensor_type.shape.dim[2].dim_value = 10
    p = projection(source)
    for name, val in [('132',style),('skin_to_pose',p[:-1]),('rest',p[-1])]:
        graph.initializer.append(numpy_helper.from_array(val,name))
    graph.node.append(helper.make_node('MatMul',['2224','skin_to_pose'],['amplitudes'],name='Retarget'))
    graph.node.append(helper.make_node('Add',['amplitudes','rest'],['pose'],name='Neutral'))
    del graph.output[:]
    graph.output.append(helper.make_tensor_value_info('pose',TensorProto.FLOAT,[1,1,len(FEATURES)]))
    del graph.value_info[:]
    onnx.checker.check_model(net)
    return net


def bake(source, destination):
    for name, expected in DIGESTS.items():
        if hashlib.sha256((source/name).read_bytes()).hexdigest() != expected:
            raise ValueError(f'Unexpected {name}, expected {SOURCE}/tree/{REV} and agreement of 2025-10-24')
    destination.mkdir(parents=True,exist_ok=True)
    with TemporaryDirectory(dir=destination) as temp:
        path = Path(temp)/'Claire.onnx'
        # Preserve waveform and final solve accuracy. Only quantize the large
        # linear layers. Storing convolution filters in half precision keeps
        # full float inference via a load-time constant fold.
        quantize_dynamic(adapt(source),path,op_types_to_quantize=['MatMul','Gemm'],
                         nodes_to_exclude=['Retarget'],weight_type=QuantType.QInt8,per_channel=True)
        net = onnx.load(path)
        graph = net.graph
        filters = {n.input[1] for n in graph.node if n.op_type == 'Conv'}
        for init in graph.initializer:
            if init.name in filters and len(init.raw_data) >= 8192:
                name = init.name
                init.CopyFrom(numpy_helper.from_array(numpy_helper.to_array(init).astype('f2'),name+'.half'))
                graph.node.insert(0,helper.make_node('Cast',[init.name],[name],to=TensorProto.FLOAT,name='expand_'+name))
        helper.set_model_props(net,{'Source': SOURCE+'/tree/'+REV, 'Features': ','.join(FEATURES)})
        onnx.checker.check_model(net)
        onnx.save(net,path)
        shutil.copyfile(source/'License.pdf',destination/'License.pdf')
        (destination/'Notice.txt').write_text(
            'Licensed by NVIDIA Corporation under the NVIDIA Open Model License\n\n'
            f'NVIDIA Audio2Face-3D-v2.3.1-Claire\n{SOURCE}/tree/{REV}\n{LICENSE}\n\n'
            'Xythera adaptation: fixed batch, neutral implicit conditioning, mixed-precision '
            'weights and frontal skin projection to 24 facial controls.\n')
        path.replace(destination/path.name)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('source',type=Path)
    parser.add_argument('--out',type=Path,default=Path(__file__).resolve().parents[1]/'App/CompanionAssets/Claire')
    args = parser.parse_args()
    bake(args.source,args.out)
