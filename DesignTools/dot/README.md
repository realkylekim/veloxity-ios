# Dot character renders

Run from the repository root in zsh on macOS with Xcode Command Line Tools, pkg-config and libpng. Homebrew provides the last two via `brew install pkgconf libpng`. This tool runs offline and is excluded from the app target.

```zsh
set -e
stage=$(mktemp -d)
xcrun clang++ -std=c++17 -O3 -ffast-math DesignTools/dot/sculpt.cpp \
  $(pkg-config --cflags --libs libpng) -o "$stage/sculpt"
(cd "$stage" && ./sculpt 768 2)
for i in {0..13}; do
  cmp "$stage/Dot$i.png" "Chat/Assets.xcassets/Dot$i.imageset/Dot$i.png"
done
```

The arguments set the image width and height to 768 pixels and use 2 × 2 samples per pixel. The final loop checks the current assets. When updating the models, substitute the following loop to install new renders, then inspect the character picker in light and dark mode.

```zsh
for i in {0..13}; do
  cp "$stage/Dot$i.png" "Chat/Assets.xcassets/Dot$i.imageset/Dot$i.png"
done
```

Each transparent PNG holds lighting passes. Red carries the dyeable surface with occlusion and soft shadows. Green carries reflections and neutral details such as glasses. Blue carries cool fill light. The offline renderer scatters short fibres in model coordinates and projects them into each pose, so patterns stay on the character as it turns. `BotProfile.avatar(size:)` combines the passes at display size using the selected pigment. Keep model indices aligned with `BotProfile.Character.allCases`.

Run `zsh DesignTools/dot/motion.zsh` to render the head turns and blinks from the same 3D scene. The three pose arguments specify yaw, pitch in radians and eyelid opening.

The picker has one colour editor followed by fourteen character tiles. Keep the original eight indices stable. The six new models use the following geometry.

| Asset | Character | Silhouette |
|---|---|---|
| Dot8 | Inky | Soft bell, four tentacles and a ring beak |
| Dot9 | Mochi | Round ears, raised muzzle and dark enamel nose |
| Dot10 | Orbit | Planet with two moons and a tilted torus |
| Dot11 | Miso | Pointed ears, closed eyes and tapered whiskers |
| Dot12 | Zip | Bee with a stripe confined to its body and pearl wings |
| Dot13 | Sprout | Rounded cheeks and asymmetric leaves |

For a runtime check, open Customize Dot, narrow the window until the last row passes under the lower edge, and slowly drag upwards starting on a button. The portrait and name should stay in place as the character rows move. Select Zip, then widen the window. Its outline should remain fully visible above the softened edge. Tap the selected tile again to try different colours. Test both Save and Cancel and verify the persisted selection after reopening.
