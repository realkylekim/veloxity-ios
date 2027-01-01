"""Render the prepared outfit in Blender Cycles. See prepare_intro.py.

The camera dolly can also be inspected with --save-scene. Only a still
from the selected frame is bundled. Bad or cancelled renders never replace
the existing poster. Run in a fresh background Blender process.

For a paintable UV scene, first run
    python3 Features/Companion/Avatar/bake_npr.py --look lumine --export-keys /tmp/Intro
after prepare_intro.py. Add --paint-scene to the Blender command. In Blender,
choose the face material's key texture, paint using black/white, and save
modified textures. Run bake_npr.py --look lumine --faces-only --art /tmp/Intro
to validate and package the painted masks.
"""
import argparse
import json
from pathlib import Path
import sys
import tempfile

import bpy
from mathutils import Vector
import numpy as np


def attach(label, data):
    obj = bpy.data.objects.new(label, data)
    bpy.context.scene.collection.objects.link(obj)
    return obj


def aim(obj, origin, target):
    obj.location = origin
    obj.rotation_euler = (Vector(target)-Vector(origin)).to_track_quat('-Z','Y').to_euler()


def surface(name):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    tree = mat.node_tree
    tree.nodes.clear()
    shader = tree.nodes.new('ShaderNodeBsdfPrincipled')
    output = tree.nodes.new('ShaderNodeOutputMaterial')
    tree.links.new(shader.outputs['BSDF'], output.inputs['Surface'])
    return mat, shader


def paint(work, record):
    mat, bsdf = surface(record['name'])
    nodes, links = mat.node_tree.nodes, mat.node_tree.links
    texture = nodes.new('ShaderNodeTexImage')
    texture.image = bpy.data.images.load(str(work/record['texture']), check_existing=True)
    texture.image.colorspace_settings.name = 'sRGB'
    texture.image.alpha_mode = 'STRAIGHT'
    texture.extension = 'REPEAT'
    links.new(texture.outputs['Color'],bsdf.inputs['Base Color'])
    opacity = nodes.new('ShaderNodeMath')
    opacity.operation = 'MULTIPLY'
    opacity.inputs[1].default_value = record['opacity']
    links.new(texture.outputs['Alpha'],opacity.inputs[0])
    links.new(opacity.outputs[0],bsdf.inputs['Alpha'])
    rough, metal, sheen, gloss = record['brdf']
    bsdf.inputs['Metallic'].default_value = metal
    bsdf.inputs['Roughness'].default_value = rough
    bsdf.inputs['Sheen Weight'].default_value = sheen
    bsdf.inputs['Specular IOR Level'].default_value = min(.5,gloss)
    kind = record['surface']
    # Preserve painted catchlights and linework under grazing backlight.
    if kind in ('iris','sclera','line','face','skin'):
        links.new(texture.outputs['Color'],bsdf.inputs['Emission Color'])
        bsdf.inputs['Emission Strength'].default_value = .27 if kind=='iris' else .09
        if kind in ('iris','line'):
            bsdf.inputs['Specular IOR Level'].default_value = 0.
    if kind in ('silk','hair'):
        bsdf.inputs['Anisotropic IOR Level'].default_value = .55
    if kind == 'face':
        ident = record['name'].split('-')[0]
        for index, template in enumerate(sorted(work.glob(f'{ident}-key-*.png'))):
            key = nodes.new('ShaderNodeTexImage')
            key.image = bpy.data.images.load(str(template))
            key.image.colorspace_settings.name = 'Non-Color'
            key.label = template.stem
            key.location = (-730+315*(index//9), -320*(index%9))
            key.select = False
    return mat


def character(work, record):
    mesh = bpy.data.meshes.new(record['look'])
    with np.load(work/'mesh.npz', allow_pickle=False) as archive:
        points,faces = archive['points'], archive['faces']
        mesh.from_pydata(points.tolist(), [], faces.tolist())
        for material in record['materials']:
            mesh.materials.append(paint(work,material))
        mesh.polygons.foreach_set('material_index',archive['materials'].ravel())
        mesh.polygons.foreach_set('use_smooth',np.ones(len(faces),dtype=bool))
        uv = mesh.uv_layers.new(name='Paint')
        uv.data.foreach_set('uv',archive['uv'][faces.ravel()].ravel())
        mesh.update()
        mesh.normals_split_custom_set_from_vertices(archive['normals'].tolist())
    return attach(record['look'],mesh)


def panel(name, position, size, color, glow=0.):
    bpy.ops.mesh.primitive_cube_add(size=1., location=position)
    obj = bpy.context.object
    obj.name, obj.dimensions = name, size
    mat, shader = surface(name)
    shader.inputs['Base Color'].default_value = (*color,1.)
    shader.inputs['Roughness'].default_value = .81
    if glow > 0.:
        shader.inputs['Emission Color'].default_value = (*color,1.)
        shader.inputs['Emission Strength'].default_value = glow
    obj.data.materials.append(mat)


def studio(eye):
    # A recessed window, crossbars and projected sill give the sun a
    # physical aperture to cast from. Bounce comes from the actual room.
    panel('Oak floor',(0.,0.,-.024),(8.,7.,.046),(.39,.19,.091))
    panel('Reflector',(-1.5,0.,1.48),(.04,3.1,3.),(.78,.65,.48))
    panel('Plaster',(-.74,1.32,1.54),(1.92,.08,3.1),(.4,.24,.18))
    panel('Plaster base',(1.,1.32,.39),(1.6,.08,.78),(.39,.24,.17))
    panel('Sill',(.95,1.24,.8),(1.58,.26,.055),(.42,.21,.08))
    panel('Distant sky',(.9,1.63,1.7),(2.,.02,2.5),(1.,.54,.25),3.7)
    for x in (.23,.57,.96,1.34):
        panel('Window jamb',(x,1.31,1.74),(.042,.09,2.),(.29,.13,.045))
    for z in (1.04,1.59,2.14):
        panel('Muntin',(.94,1.31,z),(1.4,.08,.033),(.26,.12,.046))
    for name, location, watts, size, color in (
            ('Sun', (1.02,1.55,2.08), 390., .23, (1.,.55,.22)),
            ('Warm softbox',(.82,-.84,2.05), 44., 1.28, (1.,.75,.54)),
            ('Cool fill',(-.83,-.94,1.53), 21., 1.65, (.67,.76,1.))):
        light = bpy.data.lights.new(name,'AREA')
        light.energy,light.size,light.color = watts,size,color
        aim(attach(name,light),location,eye)


def camera(scene, record):
    # Film gate is vertical in portrait orientation. The eye plane lies
    # slightly ahead of the two pivot points used by the app.
    x,y,z = record['eyes']
    eye = Vector((x,y-.055,z))
    side, height, lens = {'lumine':(.074,1.05,43.), 'ribbon':(.06,1.19,45.)}[record['look']]
    data = bpy.data.cameras.new('Portrait')
    data.sensor_fit = 'VERTICAL'
    data.sensor_height = 36.
    data.lens = lens
    data.dof.use_dof = True
    focus = attach('Eye plane',None)
    focus.location = eye
    data.dof.focus_object = focus
    data.dof.aperture_fstop = 3.6
    data.dof.aperture_blades = 8
    obj = attach('Portrait', data)
    scene.camera = obj
    scene.frame_start,scene.frame_end,scene.render.fps = 1,73,24
    for frame, zoom, lateral in [(1,1.06,1.22),(37,1.,1.),(73,.965,.68)]:
        distance = height*lens/data.sensor_height*zoom
        aim(obj,eye + Vector((side*lateral,-distance,.028)),
            eye + Vector((0.,0.,-.19*height*zoom)))
        obj.keyframe_insert(data_path='location',frame=frame)
        obj.keyframe_insert(data_path='rotation_euler',frame=frame)


def render(args):
    work = args.work.resolve()
    record = json.loads((work/'scene.json').read_bytes())
    root = Path(__file__).resolve().parents[3]/'Features/Companion/App/CompanionAssets/Characters'
    pack = root/record['look']
    rig = json.loads((pack/'Rig.json').read_bytes())
    if pack.parent != root or rig['sourceSHA256'] != record['source']:
        raise ValueError('Look changed since preparation. Prepare the current pack again.')
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.engine = 'CYCLES'
    scene.cycles.samples = args.samples
    scene.cycles.use_denoising = True
    scene.cycles.max_bounces = 8
    scene.cycles.transparent_max_bounces = 16
    scene.world = bpy.data.worlds.new('Dusk')
    scene.world.color = (.14,.13,.17)
    scene.view_settings.view_transform = 'AgX'
    scene.render.resolution_x, scene.render.resolution_y = 1440,3120
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = 'JPEG'
    scene.render.image_settings.quality = 97
    character(work,record)
    studio(record['eyes'])
    camera(scene,record)
    scene.frame_set(args.frame)
    if args.paint_scene:
        if not list(work.glob('*-key-*.png')):
            raise ValueError('Export angular templates before creating the paint scene')
        # Keep key PNGs external so Blender Image > Save persists edits
        # directly into the directory consumed by the offline bake.
        bpy.ops.wm.save_as_mainfile(filepath=str(work/'Paint.blend'))
        return
    if args.save_scene:
        bpy.ops.file.pack_all()
        bpy.ops.wm.save_as_mainfile(filepath=str(work/'Intro.blend'))
    with tempfile.TemporaryDirectory(dir=pack) as tmp:
        target = Path(tmp)/'Intro-Cycles.jpg'
        scene.render.filepath = str(target)
        if 'FINISHED' not in bpy.ops.render.render(write_still=True):
            raise RuntimeError('Cycles render did not finish')
        image = bpy.data.images.load(str(target))
        if tuple(image.size)!=(1440,3120):
            raise RuntimeError('Unexpected render dimensions')
        bpy.data.images.remove(image)
        target.replace(pack/target.name)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work',type=Path)
    parser.add_argument('--samples',type=int,default=256)
    parser.add_argument('--frame',type=int,default=37,choices=range(1,74))
    output = parser.add_mutually_exclusive_group()
    output.add_argument('--save-scene',action='store_true')
    output.add_argument('--paint-scene',action='store_true')
    render(parser.parse_args(sys.argv[sys.argv.index('--')+1:]))
