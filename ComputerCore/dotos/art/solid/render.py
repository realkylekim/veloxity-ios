"""Blender --background --python render.py -- <folder> [names]: one picture for every thing."""
import sys, os; sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import kit, things
to, *names = sys.argv[sys.argv.index('--') + 1:]
for f in things.ALL:
    if names and f.__name__ not in names: continue
    try: kit.fresh(); f(); kit.save(f'{to}/{f.__name__}.png'); print('made', f.__name__)
    except Exception as e: import traceback; traceback.print_exc(); print('FAILED', f.__name__, e)
