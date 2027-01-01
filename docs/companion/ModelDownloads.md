# Model downloads

Model weights are not in the app. They live in the R2 bucket `veloxity-models`, are served from
`https://static.veloxity.si/models/<sha256>`, and are fetched on first use.

| Pack | Contents | Fetched |
| --- | --- | --- |
| `companion` | Body and face motion | First Companion tap, behind the loading ring |
| `listening` | Whisper, vocal affect | First Companion tap; quietly on first voice use elsewhere |
| `voice` | Zonos voice | First Companion tap; quietly on first expressive read-aloud |
| `lumine` `ribbon` | Meshes and textures | First time that character is shown |
| `speech` | Kokoro, g2pW, PrimeTTS | Quietly on first read-aloud, and after Companion opens |
| `depth` | Depth Anything V2 | First time the depth editor opens |

Quiet downloads never use cellular or Low Data Mode, and the feature keeps its existing fallback until they finish.
The loading ring asks before using cellular.

- `Core/Persistence/ModelFiles.swift` resolves a path to an installed file. A file counts only when its receipt matches
  this build's manifest.
- `Core/Persistence/ModelStore.swift` downloads. Files travel in parts of up to 64 MB, each checked by SHA-256. Finished
  parts survive a closed app.
- Simulator unit tests read the checkout's weights. Pass `-local-models` to do the same in a simulator app run.

## Changing a model

1. For a Core ML package, compile it: `xcrun coremlc compile <package> Vendor/CoreML --platform ios --deployment-target 27.0`.
2. Run `python3 Scripts/Models/package.py`. It rewrites the manifest and the list of files kept out of the bundle.
3. Run `python3 Scripts/Models/bundled.py` after any file in a model folder is added, renamed or removed. Xcode's script
   sandbox lets the copy step write only to files listed one by one.
4. Upload the new parts. `Scripts/Models/upload.py` expects a short-lived Worker with write access to the bucket; any R2
   client works if it stores each part under `models/<sha256>`.

Parts are immutable, so versions of the app already installed keep working. Delete a part only when no supported version
lists it. The build fails if a weight is left in the bundle without being in the manifest.
