"""Regressions for Companion's linear NPR data, independent of Metal."""
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import numpy as np
from PIL import Image
from scipy.ndimage import label

from bake_npr import (angular_cutoff, fringe_visibility, decode, encode, face_field, lock_brush, material_mask,
                      pack_lines, painted_lines, strand_field)
from package_pmx import SOURCES, data, vertex
import package_pmx


class NPRBakeTests(unittest.TestCase):
    def setUp(self):
        self.tri = np.array([[0,1,2],[1,3,2]])
        self.v = np.zeros(4,dtype=vertex)
        self.v['p'] = [[-.04,.1,.1],[.04,.1,.1],[-.04,-.1,.1],[.04,-.1,.1]]
        self.v['n'] = [0,0,1]
        self.v['uv'] = [[0,0],[1,0],[0,1],[1,1]]
        self.rig = dict(names=['CC_Base_Head','CC_Base_L_Eye','CC_Base_R_Eye'],
                        rest=[[0,0,0],[.02,0,.06],[-.02,0,.06]],
                        guides=[dict(role='hair',points=[[0,-.1*x,0] for x in range(6)])])

    def test_mirrored_hair_islands_follow_the_same_physical_direction(self):
        front = strand_field(self.v,self.tri,self.rig,64)
        self.v['uv'][:,1] = 1-self.v['uv'][:,1]
        mirror = strand_field(self.v,self.tri,self.rig,64)
        self.assertLess(front[4,32,2],.1)
        self.assertGreater(front[-5,32,2],.9)
        self.assertGreater(front[...,1].min(),.99)
        self.assertLess(mirror[...,1].max(),.01)
        np.testing.assert_allclose(front[...,2],mirror[::-1,:,2],atol=1e-5)

    def test_brush_strokes_follow_both_axes_and_ignore_sign(self):
        field = np.empty((96, 96, 3))
        for along, direction in enumerate(((.5, 1.), (1., .5))):
            field[...] = (*direction, .5)
            marks = lock_brush(field)
            field[..., :2] = 1.-field[..., :2]
            for actual, reverse in zip(marks, lock_brush(field)):
                np.testing.assert_allclose(actual, reverse, atol=2.e-6)
                self.assertGreater(np.ptp(actual), .60)
                parallel = np.abs(np.diff(actual, axis=along)).mean()
                transverse = np.abs(np.diff(actual, axis=1-along)).mean()
                self.assertGreater(transverse, 4*parallel)

    def test_hair_grooves_taper_without_overwriting_painted_strokes(self):
        flow = np.full((128, 128, 3), [.5, 1., .5])
        flow[..., 2] = np.linspace(0., 1., len(flow))[:, None]
        gain, groove = lock_brush(flow)
        self.assertGreaterEqual(gain.min(), .2999)
        self.assertLessEqual(gain.max(), 1.)
        np.testing.assert_equal(groove[[0,-1]], 0.)
        self.assertGreater(groove[30:-30].max(), .95)
        paint = np.full((128, 128, 4), [.86, .76, .45, 1.])
        paint[:, 42, :3] = .035
        paint[:, 64:68, 3] = 0.
        mask = material_mask(paint, 6, flow)
        self.assertGreater(mask[:, 42, 2].min(), .99)
        self.assertLess(mask[:, 42, 0].max(), .20)
        np.testing.assert_equal(mask[:, 64:68], 0.)
        self.assertGreater(np.mean(mask[20:-20, :36, 2] < .88), .60)

    def test_face_key_follows_head_not_texture_coordinates(self):
        self.v['uv'][:,0] = 1.-self.v['uv'][:,0]
        field = face_field(self.v,self.tri,self.rig,64)
        self.assertGreater(field[32,5,0],field[32,5,1]+.25)
        self.assertGreater(field[32,58,1],field[32,58,0]+.25)

    def test_azimuth_uses_signed_distance_and_rejects_reillumination(self):
        _,x = np.indices((64,64))
        a = angular_cutoff({45:x>=16, 90:x>=32, 135:x>=48})
        np.testing.assert_allclose(a[32,[24,40]], [68.9/180.,113.9/180.], atol=.007)
        self.assertGreaterEqual(np.diff(a,axis=1).min(),0.)
        with self.assertRaises(ValueError):
            angular_cutoff({45:x>=32, 90:x>=16})

    def test_fringe_occlusion_rejects_cards_behind_face(self):
        y,x = np.mgrid[-.06:.06:64j,-.06:.06:64j]
        receiver = np.stack([x,y,x*0],axis=-1)
        card = np.array([[[-.04,-.04,.01],[.04,-.04,.01],[0,.06,.01]]])
        lit = fringe_visibility(receiver,card)
        self.assertLess(lit[32,32],.01)
        self.assertGreater(lit[0,0],.99)
        np.testing.assert_allclose(fringe_visibility(receiver,card-[0,0,.02]),1.)

    def test_piping_has_only_a_dark_lip_and_skips_cutouts(self):
        paint = np.ones((64, 64, 4))
        np.testing.assert_equal(painted_lines(paint), 0.)
        paint[:, :32, :3] = .35
        line = painted_lines(paint)
        self.assertGreater(line[:,31].mean(), .85)
        self.assertLess(line[:,32:40].max(), .01)
        self.assertLess(line[:,8:24].max(), .01)
        paint[:, :32, 3] = 0.
        np.testing.assert_equal(painted_lines(paint), 0.)
        paint = np.ones_like(paint)
        paint[:, 31, :3] = np.linspace(.98, .18, 64)[:,None]
        self.assertGreater(painted_lines(paint)[48,31], painted_lines(paint)[15,31])


class PackagingTests(unittest.TestCase):
    def test_both_pack_commands_bake_the_converted_look_and_preserve_credits(self):
        with TemporaryDirectory() as temp:
            source = Path(temp)
            for filename in SOURCES.values():
                (source/filename).touch()
            out, art = source/'packs', source/'painted'
            for rig_only in (True,False):
                events = []
                def export(path, folder, refresh, profile):
                    self.assertIsNone(profile)
                    self.assertEqual(path.name, SOURCES[folder.name])
                    self.assertEqual(refresh, rig_only)
                    events.append(('pack', folder))
                def bake(folder, overrides, converter, validate):
                    self.assertEqual(overrides, art)
                    self.assertFalse(validate)
                    self.assertTrue(converter)
                    events.append(('bake', folder))
                with (patch('package_pmx.convert',side_effect=export),
                      patch('bake_npr.bake',side_effect=bake),
                      patch('package_pmx.copy_credits') as credits):
                    args = ['--source',str(source),'--out',str(out),'--art',str(art)]
                    package_pmx.main(args+(['--rig-only'] if rig_only else []))
                    self.assertEqual(events,[(step,out/key) for key in SOURCES for step in ('pack','bake')])
                    if rig_only:
                        credits.assert_not_called()
                    else:
                        credits.assert_called_once_with(source,out)


class PackedNPRTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.converter = subprocess.check_output(['xcrun','--find','textureconverter'],text=True).strip()

    def test_linear_override_preserves_unpainted_area(self):
        with TemporaryDirectory() as name:
            folder = Path(name)
            override = folder/'override.png'
            painted = np.zeros((64,64,4),dtype='u1')
            painted[:32] = [255,128,0,255]
            Image.fromarray(painted).save(override)
            file = encode(self.converter,folder,folder,np.ones((64,64,3)),override)
            result = decode(self.converter,folder/file,folder,64)
            np.testing.assert_allclose(result[10,10,:3],[1,.5,0],atol=.015)
            np.testing.assert_allclose(result[-10,10,:3],[1,1,1],atol=.015)

    def test_line_override_has_its_own_alpha_and_digest(self):
        with TemporaryDirectory() as name:
            folder = Path(name)
            stroke = folder/'3-nprLine.png'
            art = np.zeros((64,64,4),dtype='u1')
            art[:16] = [255,255,255,255]
            art[16:32] = [0,0,0,255]
            art[32:48] = [255,255,255,128]
            Image.fromarray(art).save(stroke)
            rgb = np.full((32,32,3), .5)
            self.assertIs(pack_lines(rgb, None), rgb)
            # Hand-painted strokes may also target masks without a generated field.
            self.assertAlmostEqual(pack_lines(rgb,None,stroke)[-1,4,3], 1.)
            line = np.full((64,64),.4)
            override = folder/'3-nprMask.png'
            Image.new('RGBA',(64,64),(255,128,0,255)).save(override)
            plain = encode(self.converter,folder,folder,pack_lines(rgb,line),override)
            file = encode(self.converter,folder,folder,pack_lines(rgb,line,stroke),override)
            self.assertNotEqual(plain,file)
            result = decode(self.converter,folder/file,folder,64)
            np.testing.assert_allclose(result[8::16, 8, 3],[0.,1.,.30,.60],atol=.016)
            np.testing.assert_allclose(result[8,8,:3],[1,.5,0],atol=.016)
            mip = decode(self.converter,folder/file,folder,16)
            np.testing.assert_allclose(mip[2::4, 2, 3],[0.,1.,.30,.60],atol=.03)

    def check_nose_shadow(self, field, tip):
        # Follow both cheeks across a light sweep at the actual nose UV.
        # A detached island here turns into a round, dark spot on the face.
        x,y = (tip*len(field)).astype(int)
        for channel in (0,1):
            face = field[y-24:y+27,x-58:x+58,channel]
            for side in np.linspace(.46,.84,20):
                regions,_ = label(face < side)
                sizes = np.bincount(regions.ravel())[1:]
                self.assertEqual(np.sum(sizes > 3),1,(channel,side,sizes))

    def test_installed_atlases_and_channels_after_decode(self):
        packs = Path(os.environ.get('COMPANION_PMX_PACKS',data/'Characters'))
        with TemporaryDirectory() as tmp:
            for name in SOURCES:
                folder = packs/name
                rig = json.loads((folder/'Rig.json').read_bytes())
                maps = json.loads((folder/'Maps/maps.json').read_bytes())
                verts = np.fromfile(folder/'Vertex.bin',dtype=vertex)
                indices = np.fromfile(folder/'Index.bin',dtype='<u4')
                for part in rig['parts']:
                    layer = part['toon']['layer']
                    if layer not in (2,6):
                        continue
                    with self.subTest(look=name,part=part['name']):
                        fields = maps[part['name']]
                        key = 'nprFace' if layer == 2 else 'nprFlow'
                        size = 256 if layer == 2 else 512
                        atlas = decode(self.converter,folder/'Maps'/fields[key],Path(tmp),size)
                        mask = decode(self.converter,folder/'Maps'/fields['nprMask'],Path(tmp),size)
                        first = part['offset']
                        v = verts[np.unique(indices[first:first+part['count']])]
                        x,y = (v['uv']*size).astype(int).T % size
                        self.assertGreater(np.ptp(mask[y,x,0]),.15)
                        self.assertGreater(np.ptp(mask[y,x,1]),.15)
                        if layer == 2:
                            self.assertEqual(fields['nprFaceAngular'],fields['nprFace'])
                            self.assertGreater(np.ptp(atlas[y,x,3]),.8)
                            self.check_nose_shadow(atlas,v['uv'][v['p'][:,2].argmax()])
                            side = np.sign(v['p'][:,0])
                            diff = atlas[y,x,0]-atlas[y,x,1]
                            self.assertGreater((side*diff).mean(),.20)
                            self.assertGreater(atlas[y,x,2].min(),.6)
                        else:
                            flow = atlas[y,x,:2]*2-1
                            self.assertGreater(np.percentile(np.linalg.norm(flow,axis=1),5),.95)
                            self.assertGreater(np.ptp(atlas[y,x,2]),.70)


if __name__ == '__main__':
    unittest.main()

