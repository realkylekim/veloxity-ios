"""Package the CC5 texture export for YunaAsset.swift after running package_yuna.py.

Run with python3 yuna_maps.py on a Mac with Xcode's textureconverter installed.
KTX1 stores the Metal format and complete mip chain; no runtime transcoding.
"""
import hashlib
import json
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory

from PIL import Image

from yuna_fbx import root, source


ASSETS = root / 'SourceAssets/Yuna/ArchivedRuntime'
OUT = ASSETS / 'YunaMaps'
EXPORT = source.with_suffix('.json')
CHANNELS = {
    'color': 'Base Color', 'normal': 'Normal', 'rough': 'Roughness',
    'opacity': 'Opacity', 'ao': 'AO', 'micro': 'MicroNormal',
    'flow': 'Hair Flow Map', 'specular': 'Specular', 'sss': 'SSS Map', 'blend': 'Blend',
}


def sources(part, materials):
    material = materials[part['name']]
    textures = material['Textures']
    custom = material.get('Custom Shader', {}).get('Image', {})
    available = textures | custom
    channels = {key: available[label] for key, label in CHANNELS.items() if label in available}
    if 'Specular Mask' in custom:
        channels['specular'] = custom['Specular Mask']
    if 'Hair Specular Mask Map' in custom:
        channels['specular'] = custom['Hair Specular Mask Map']
    if part['kind'] == 2:
        # CC5 exports the same grayscale samples as both PNG and multiply JPEG.
        channels['blend'] = channels['rough']
    elif part['kind'] in (3, 7):
        # The export bakes the iris into the eye diffuse. Both shells share UVs.
        channels['color'] = materials['Std_Eye_R']['Textures']['Base Color']
        channels.pop('opacity')  # Solid white is the Metal default.
        if part['kind'] == 3:
            channels['normal'] = custom['Iris Normal']
            channels['micro'] = custom['Sclera Normal']
    return {key: EXPORT.parent / value['Texture Path'] for key, value in channels.items()}


def settings(part, key):
    """Return GL internal format, resolution cap and encoder arguments."""
    cap = 1024
    if part['name'] == 'Std_Skin_Head':
        cap = 4096 if key in ('color', 'normal', 'rough') else 2048
    elif part['kind'] == 2:
        if key == 'opacity':
            # Fine flyaways lose coverage under block compression.
            return 0x8229, 4096, ('--mode=convert', '--format=R8')
        cap = 2048
    elif part['kind'] in (3, 7) and key == 'color':
        cap = 2048
    elif part['kind'] == 4 and key == 'opacity':
        cap = 2048
    if key == 'color':
        return 0x93D0, cap, ('--compression_format=ASTC4x4', '--srgb_format',
                             '--gamma_in=sRGB', '--gamma_out=sRGB')
    if key in ('normal', 'micro', 'flow'):
        # Keep linear xyz. --normal_map would swizzle y into alpha.
        return 0x93B0, cap, ('--compression_format=ASTC4x4', '--channel_weighting=Linear')
    # Average coverage when reducing fine lash and scalp masks. Mitchell's
    # negative lobes overshoot the [0, 1] range and get clipped by the encoder.
    options = ('--compression_format=EAC_R11',)
    if key in ('opacity', 'specular'):
        options += ('--resize_filter=Box',)
    return 0x9270, cap, options


def check_ktx(path, expected_format, cap):
    with path.open('rb') as f:
        magic, endian, _, _, _, fmt, _, w, h, d, layers, faces, levels, _ = struct.unpack(
            '<12s13I', f.read(64))
    if (magic != b'\xabKTX 11\xbb\r\n\x1a\n' or endian != 0x04030201 or fmt != expected_format
            or not 4 <= w == h <= cap or d or layers or faces != 1 or levels != w.bit_length()):
        raise ValueError(f'Invalid texture format, dimensions or mip count: {path}')


def package():
    data = json.loads(EXPORT.read_bytes())[EXPORT.stem]['Object'][EXPORT.stem]
    materials = {name: mat for mesh in data['Meshes'].values()
                 for name, mat in mesh['Materials'].items()}
    parts = json.loads((ASSETS / 'Yuna.json').read_bytes())['parts']
    converter = subprocess.check_output(['xcrun', '--find', 'textureconverter'], text=True).strip()
    maps, cached, encoded = {}, {}, {}
    OUT.mkdir(exist_ok=True)
    with TemporaryDirectory() as tmp:
        for part in parts:
            name = part['name']
            maps[name] = {}
            for key, path in sources(part, materials).items():
                fmt, cap, options = settings(part, key)
                identity = hashlib.sha256(path.read_bytes()).digest(), fmt, cap
                if identity not in cached:
                    result = Path(tmp) / f'{name}-{key}.ktx'
                    # MetalKit interprets height 1 as a 1D texture, which is
                    # invalid for block compression. Fill one complete block.
                    with Image.open(path) as image:
                        if image.size == (1, 1):
                            path = Path(tmp) / 'constant.png'
                            image.resize((4, 4), Image.Resampling.NEAREST).save(path)
                    print(result.name, flush=True)
                    subprocess.run([converter, '--disable_annotation', '--compression_quality=Production',
                                    f'--max_extent={cap}', *options, f'--output={result}', path],
                                   check=True, stdout=subprocess.DEVNULL)
                    check_ktx(result, fmt, cap)
                    digest = hashlib.sha256(result.read_bytes()).digest()
                    cached[identity] = encoded.setdefault(digest, result.name)
                maps[name][key] = cached[identity]
        for filename in encoded.values():
            (Path(tmp) / filename).replace(OUT / filename)
        manifest = Path(tmp) / 'maps.json'
        manifest.write_text(json.dumps(maps, indent=2, sort_keys=True) + '\n')
        manifest.replace(OUT / manifest.name)
    print(f'{len(maps)} materials, {len(encoded)} unique textures')


if __name__ == '__main__':
    package()
