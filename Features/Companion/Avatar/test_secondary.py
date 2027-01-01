"""Regression checks for the four installed PMX character rigs."""
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import numpy as np

from package_pmx import bind_performance, SOURCES, convert, data, refine_hair, vertex
from secondary_pmx import PROFILES, paths, project


PACKS = Path(os.environ.get('COMPANION_PMX_PACKS', data/'Characters'))


class SecondaryTest(unittest.TestCase):
    def test_performance_metadata_must_match_source_and_region(self):
        raw = dict(sourceSHA256='abc', guides=[dict(kind=0, role='bust'),dict(kind=1, role='lock')])
        bind_performance(raw, None)
        self.assertNotIn('adultCharacter',raw)
        valid = dict(sourceSHA256='abc',adultCharacter=True,tissue={'bust':dict(support=0.58)})
        for invalid in [dict(valid, sourceSHA256='wrong'), dict(valid, adultCharacter='yes'),
                        dict(valid, tissue={'bust': dict(support=float('nan'))}),
                        dict(valid, adultCharacter=False), dict(valid, tissue={'lock':{}})]:
            with self.assertRaises(ValueError):
                bind_performance(raw, invalid)
            self.assertNotIn('adultCharacter', raw)
        bind_performance(raw, valid)
        self.assertIs(raw['adultCharacter'], True)
        self.assertEqual(raw['guides'][0]['tissue'],dict(support=0.58))
        self.assertNotIn('tissue',raw['guides'][1])

    def test_hair_split_preserves_uv_seams_skinning_and_sibling_shapes(self):
        # Two adjacent hair triangles share positions, but their atlas charts
        # are separated. The third triangle is an unrelated morphable part.
        src = np.zeros(9, dtype=vertex)
        src['p'][:6,:2] = np.array([[0,0],[2,0],[0,2],[2,0],[2,2],[0,2]])*.01
        src['uv'][:6] = src['p'][:6,:2]*15
        src['uv'][3:6,0] += .5
        src['n'][:,2] = 1.
        src['n'][:6,0] = (src['p'][:6,0]-.01)*23
        src['n'] /= np.linalg.norm(src['n'], axis=1, keepdims=True)
        src['bones'][:,0] = np.where(src['p'][:,0] > 0, 6, 7)
        src['weight'][:,0] = 1.
        src['guide'][:,0] = 1
        src['at'][:,0] = np.where(src['p'][:,0] > 0, .75, .25)
        src['amount'][:,0] = np.where(src['p'][:,0] > 0, .75, .25)
        src['total'][6:] = src['live'][6:] = 1
        src['offset'][6:] = [1,2,3]
        parts = [dict(offset=0,count=6,toon=dict(layer=6)),
                 dict(offset=6,count=3,toon=dict(layer=2))]
        out, ix = refine_hair(src.copy(),np.arange(9,dtype='<u4'),parts)
        self.assertEqual(len(out),15)
        self.assertEqual(parts[1]['offset'],24)
        np.testing.assert_array_equal(ix[-3:],[6,7,8])
        np.testing.assert_array_equal(out[6:9],src[6:])
        np.testing.assert_array_equal(out['p'][:6],src['p'][:6])
        np.testing.assert_array_equal(out['uv'][:6],src['uv'][:6])
        np.testing.assert_allclose(np.linalg.norm(out['n'],axis=1),1.,atol=1.e-6)
        tri = out['p'][ix[:-3].reshape(-1,3)]
        cross = np.cross(tri[:,1]-tri[:,0],tri[:,2]-tri[:,0])
        self.assertTrue((cross[:,2]>0.).all())
        mid = out[np.isclose(out['p'][:,:2],.01).all(1)]
        self.assertEqual(len(mid),2)
        np.testing.assert_array_equal(mid['p'][0],mid['p'][1])
        self.assertTrue(0 < mid['p'][0,2] <= .0018)
        np.testing.assert_allclose(mid['uv'][:,0],[.15,.65],atol=1.e-6)
        np.testing.assert_allclose(mid['weight'][:,:2],.5)
        np.testing.assert_allclose(mid['amount'][:,0],.5)
        np.testing.assert_allclose(mid['at'][:,0],.625)

    def test_short_hair_edges_stay_intact(self):
        src = np.zeros(3, dtype=vertex)
        src['p'][1,0] = src['p'][2,1] = .006
        part = dict(offset=0,count=3,toon=dict(layer=6))
        tri = np.arange(3,dtype='<u4')
        out, ix = refine_hair(src.copy(),tri,[part])
        np.testing.assert_array_equal(out,src)
        np.testing.assert_array_equal(ix,tri)

    def test_forks_keep_the_shared_stem(self):
        joints = [(name, None, parent, -1) for name, parent in (
            ('頭', -1), ('TailA_0', 0), ('TailA_1', 1),
            ('TailA_2', 2), ('TailB_0', 2), ('TailB_1', 4))]
        self.assertCountEqual(list(paths(joints)), [
            ('tail', [1, 2, 3]), ('tail', [1, 2, 4, 5])])

    def test_continuous_distance_on_bent_guide(self):
        line = np.array([[0., 0., 0.], [0., 1., 0.], [3., 1., 0.]])
        samples = np.array([[0, -.1, 0], [0, .5, .1], [0, 1, 0], [1, 1, .2], [4, 1, 0]])
        np.testing.assert_allclose(project(samples, line), [0, .125, .25, .5, 1])

    def test_installed_guides(self):
        self.assertEqual(vertex.itemsize, 84)
        for key in SOURCES:
            with self.subTest(key=key):
                folder = PACKS/key
                rig = json.loads((folder/'Rig.json').read_text())
                v = np.fromfile(folder/'Vertex.bin', dtype=vertex)
                self.assertEqual(len(v), rig['vertices'])
                self.assertTrue(np.all((0 <= v['at']) & (v['at'] <= 1)))
                self.assertTrue(np.all(v['amount'] >= 0))
                self.assertTrue(np.all(v['amount'].sum(1, dtype='f4') <= 1.001))
                guides = rig['guides']
                self.assertLess(v['guide'].max(), len(guides))
                counts = Counter(g['role'] for g in guides)
                self.assertEqual(counts['bust'], 2)
                self.assertEqual(counts['tail'], 0)
                self.assertEqual(counts['ear'], 2 if key == 'ribbon' else 0)
                for role in ('fringe', 'hair', 'lock', 'earring', 'ribbon', 'skirt'):
                    self.assertGreater(counts[role], 0)
                travel = np.zeros(len(guides))
                np.maximum.at(travel, v['guide'], v['amount'].astype(float)*v['at'])
                self.assertGreater(travel.min(), .05)
                for g in guides:
                    self.assertEqual(g['kind'], PROFILES[g['role']][0])
                    p = np.asarray(g['points'])
                    self.assertEqual(p.shape, (6, 3))
                    self.assertGreater(np.min(np.linalg.norm(np.diff(p, axis=0), axis=1)), .001)
                    self.assertEqual(len(g['mobility']), 6)
                    self.assertEqual(g['mobility'][0], 0)
                    self.assertTrue(np.all(np.diff(g['mobility']) > 0))
                    self.assertLessEqual(g['mobility'][-1], 1)
                    if g['role'] == 'bust':
                        self.assertEqual(rig['names'][g['bone']], 'CC_Base_Spine02')
                    if g['kind'] == 1 or g['role'] in ('ear', 'earring'):
                        self.assertEqual(rig['names'][g['bone']], 'CC_Base_Head')

    def test_fixed_face_and_welded_seams(self):
        for key in SOURCES:
            with self.subTest(key=key):
                folder = PACKS/key
                rig = json.loads((folder/'Rig.json').read_text())
                v = np.fromfile(folder/'Vertex.bin', dtype=vertex)
                ix = np.fromfile(folder/'Index.bin', dtype='<u4')
                for part in rig['parts']:
                    if part['kind'] == 11 or part['name'] == '11-ヘッドホン':
                        first = part['offset']
                        ids = ix[first:first+part['count']]
                        self.assertFalse(np.any(v['amount'][ids]), part['name'])
                # Splits at UVs or material boundaries must sample the same
                # dynamic offset, even where an outfit spans several parts.
                _, group = np.unique(v['p'].astype(float).round(5), axis=0, return_inverse=True)
                order = np.argsort(group)
                pairs = np.flatnonzero(np.diff(group[order]) == 0)
                a, b = order[pairs], order[pairs+1]
                np.testing.assert_array_equal(v['guide'][a], v['guide'][b])
                for field in ('at', 'amount'):
                    np.testing.assert_allclose(v[field][a], v[field][b], atol=.001)

    def test_rig_refresh_preserves_packed_data(self):
        models = Path.home()/'Downloads/Models'
        if not models.exists():
            self.skipTest('Local PMX source files are optional')
        for key, filename in SOURCES.items():
            path = next(models.rglob(filename), None)
            if path is None:
                continue
            with self.subTest(key=key), TemporaryDirectory() as temp:
                out = Path(temp)
                expected = np.fromfile(PACKS/key/'Vertex.bin', dtype=vertex)
                stale = expected.copy()
                for field in ('guide', 'amount', 'at'):
                    stale[field] = 0
                stale.tofile(out/'Vertex.bin')
                rig = json.loads((PACKS/key/'Rig.json').read_text())
                (out/'Rig.json').write_text(json.dumps(dict(rig, guides=[])))
                with patch('package_pmx.texture', side_effect=AssertionError):
                    convert(path, out, rig_only=True)
                self.assertEqual({p.name for p in out.iterdir()}, {'Vertex.bin', 'Rig.json'})
                refreshed = json.loads((out/'Rig.json').read_text())
                self.assertEqual(refreshed, rig)
                np.testing.assert_array_equal(np.fromfile(out/'Vertex.bin', dtype=vertex), expected)
                (out/'Rig.json').write_text(json.dumps(dict(rig, sourceSHA256='mismatch')))
                with self.assertRaises(ValueError):
                    convert(path, out, rig_only=True)
                np.testing.assert_array_equal(np.fromfile(out/'Vertex.bin', dtype=vertex), expected)


if __name__ == '__main__':
    unittest.main()
