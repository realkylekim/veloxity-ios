import unittest
from pathlib import Path
import json
import numpy as np
from yuna_fbx import FBX, source
class ExportTest(unittest.TestCase):
    def test_export(self):
        f = FBX(source)
        self.assertTrue(len(f.bytype('Geometry','Mesh'))==11)
        self.assertTrue(len(f.bytype('Deformer','Cluster'))>=100)
    def test_bundle(self):
        root=Path(__file__).resolve().parents[1]/'SourceAssets/Yuna/ArchivedRuntime'
        manifest=json.loads((root/'Yuna.json').read_text())
        self.assertIn('CC_Base_Head',manifest['names'])
        self.assertGreater(len(manifest['morphs']),40)
        self.assertEqual(manifest['version'], 4)
        self.assertEqual(manifest['framing'], 'shoulders')
        self.assertEqual(len(manifest['guides']), 215)
        self.assertEqual({g['kind'] for g in manifest['guides']}, {1})
        self.assertEqual({p['name'] for p in manifest['parts'] if p['kind'] == 1}, {'Std_Skin_Head','Std_Skin_Arm','Std_Skin_Body'})
        self.assertNotIn(0, {p['kind'] for p in manifest['parts']})
        for p in manifest['parts']:
            self.assertGreater(p['count'],0)
            self.assertEqual(p['count']%3,0)
    def test_buffer_ranges_and_bindings(self):
        from package_yuna import vertex, delta, data
        rig = json.loads((data / 'Yuna.json').read_text())
        v = np.memmap(data / 'YunaVertex.bin', dtype=vertex, mode='r')
        ix = np.memmap(data / 'YunaIndex.bin', dtype='<u4', mode='r')
        d = np.memmap(data / 'YunaDelta.bin', dtype=delta, mode='r')
        self.assertEqual((len(v), len(ix), len(d)), tuple(rig[k] for k in ('vertices','indices','deltas')))
        self.assertLess(int(ix.max()), len(v))
        self.assertEqual(len(np.unique(ix)), len(v))
        for part in rig['parts']:
            if part['kind'] == 1:
                first = part['offset']
                self.assertGreater(v['p'][ix[first:first + part['count']], 1].min(), 1.267)
        self.assertLess(int(v['bones'].max()), len(rig['names']))
        self.assertLess(int(d['shape'].max()), len(rig['morphs']))
        self.assertTrue(np.all(v['offset'].astype('i8') + v['total'] <= len(d)))
        self.assertTrue(np.all(v['live'] <= v['total']))
        self.assertTrue(np.allclose(v['weight'].sum(axis=1, dtype='f4'), 1, atol=0.001))
        self.assertTrue(np.all(np.isfinite(d['change'])))
        self.assertTrue(np.all(np.isfinite(v['p'])))
        self.assertTrue(np.all(np.isfinite(v['n'])))
        self.assertTrue(np.all(np.isfinite(v['uv'])))
        self.assertTrue(np.all(v['guide'][v['amount'] > 0] < len(rig['guides'])))
        self.assertTrue(np.all((v['at'] >= 0) & (v['at'] <= 1)))
        start = 0
        for part in rig['parts']:
            self.assertEqual(start, part['offset'])
            start += part['count']
        self.assertEqual(start, len(ix))
        self.assertTrue(all(-1 <= parent < i for i, parent in enumerate(rig['parents'])))
        frames = np.array(rig['bind']).reshape(-1, 4, 4)
        self.assertTrue(np.allclose(frames[:, 3, :3], rig['rest'], atol=1e-5))
        self.assertTrue(np.all(np.abs(np.linalg.det(frames)) > 1e-6))
        for g in rig['guides']:
            self.assertEqual(len(g['points']), 6)
            self.assertEqual(len(g['mobility']), 6)
            self.assertTrue(0 <= g['bone'] < len(rig['names']))
            self.assertEqual(g['mobility'][0], 0)
            self.assertTrue(np.isfinite(g['points']).all())

    def test_materials_and_texture_headers(self):
        import struct
        root = Path(__file__).resolve().parents[1]/'SourceAssets/Yuna/ArchivedRuntime'
        manifest = json.loads((root/'Yuna.json').read_text())
        maps = json.loads((root/'YunaMaps'/'maps.json').read_text())
        for part in manifest['parts']:
            self.assertIn(part['name'], maps)
        files = set(val for slots in maps.values() for val in slots.values())
        self.assertEqual(set(maps), {p['name'] for p in manifest['parts']})
        self.assertEqual(files, {p.name for p in (root/'YunaMaps').glob('*.ktx')})
        for filename in files:
            with (root/'YunaMaps'/filename).open('rb') as stream:
                header = stream.read(64)
                self.assertEqual(header[:12], bytes.fromhex('ab4b5458203131bb0d0a1a0a'))
                w, h, depth, layers, faces, levels = struct.unpack_from('<6I', header, 36)
                self.assertGreaterEqual(min(w,h), 2, filename)
                self.assertEqual((depth,layers,faces), (0,0,1))
                self.assertEqual(levels, max(w,h).bit_length())


    def test_pmx_looks(self):
        from package_pmx import SOURCES, data, vertex, delta
        import hashlib
        for name, filename in SOURCES.items():
            folder = data / 'Characters' / name
            with self.subTest(name=name):
                rig = json.loads((folder/'Rig.json').read_text())
                v = np.memmap(folder/'Vertex.bin', dtype=vertex, mode='r')
                ix = np.memmap(folder/'Index.bin', dtype='<u4', mode='r')
                d = np.memmap(folder/'Delta.bin', dtype=delta, mode='r')
                self.assertEqual(len(ix), sum(p['count'] for p in rig['parts']))
                self.assertLess(ix.max(), len(v))
                self.assertTrue(np.isfinite(v['n']).all())
                self.assertTrue(np.isfinite(d['change']).all())
                self.assertTrue((v['guide'][v['amount']>0] < len(rig['guides'])).all())
                self.assertLess(v['bones'].max(), len(rig['names']))
                self.assertTrue(np.allclose(v['weight'].sum(1, dtype='f4'),1,atol=.001))
                maps = json.loads((folder/'Maps/maps.json').read_text())
                for part in rig['parts']:
                    self.assertIn('toon', part)
                    self.assertEqual(len(part['toon']['brdf']), 4)
                    self.assertIn(part['toon']['layer'],range(1,12))
                    self.assertTrue(all((folder/'Maps'/f).exists() for f in maps[part['name']].values()))
                self.assertTrue(np.allclose(np.linalg.norm(v['n'][ix],axis=1),1,atol=.003))
                source = next((Path.home()/'Downloads/Models').rglob(filename), None)
                if source:
                    self.assertEqual(rig['sourceSHA256'], hashlib.sha256(source.read_bytes()).hexdigest())
                heights = v['p'][ix,1]
                if rig.get('hairRefinement') == 1:
                    # Framing is authored before refine_hair appends curved
                    # midpoints. Only hair can exceed the original crown, by
                    # at most the exporter's 1.8 mm displacement bound.
                    self.assertLessEqual(float(heights.max()), rig['crown'] + .001801)
                    for part in rig['parts']:
                        if part['toon']['layer'] != 6:
                            first = part['offset']
                            self.assertLessEqual(float(heights[first:first+part['count']].max()),rig['crown'])
                    if source:
                        from pmx import PMX
                        original = len(PMX(source).points)
                        self.assertAlmostEqual(rig['crown'], float(heights[ix < original].max()), places=5)
                    else:
                        self.assertLess(float(abs(heights-rig['crown']).min()), 1.e-5)
                else:
                    self.assertAlmostEqual(rig['crown'], float(heights.max()), places=5)


if __name__=='__main__': unittest.main()
