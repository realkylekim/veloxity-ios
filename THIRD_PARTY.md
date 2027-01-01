# Third-party parts

Veloxity for iOS is licensed under [GPL-3.0](LICENSE). The parts below were made by others and keep their own licences. The full texts are next to each part or in `Resources/Licenses`.

## In this repository

| Part | Licence | Where |
| --- | --- | --- |
| iSH, with our changes in `ComputerCore/patches/ish.patch` | GPL-3.0 with App Store terms | `Vendor/Computer`, `Resources/Licenses/Computer-LICENSES.txt` |
| Packages of Alpine Linux in `dotos-core.img` and `dot-desktop.apk` | Various, mostly GPL and MIT | `Resources/Licenses/Computer-LICENSES.txt`, `ComputerCore/dotos` |
| FreeRDP, OpenSSL and Rust crates | Apache-2.0, MIT and others | `Resources/Licenses/Computer-LICENSES.txt` |
| Tor and its libraries | BSD-3-Clause and others | `Vendor/Tor/LICENSES.txt` |
| llama.cpp, ggml and whisper.cpp | MIT | `Vendor/llama-LICENSE`, `Vendor/Zonos/ggml/LICENSE` |
| ONNX Runtime | MIT | `Vendor/Kokoro/ORT-LICENSE.txt` |
| Zonos runtime | MIT | `Vendor/Zonos/runtime/LICENSES.txt` |
| Zonos voices | MIT | `Vendor/Zonos/Models/Zonos-LICENSE.txt` |
| Botan | BSD-2-Clause | `Vendor/Botan/license.txt` |
| Kokoro voices and word lists | Apache-2.0 | `Vendor/Kokoro/NOTICE.txt` |
| McBopomofo, g2pW | MIT, Apache-2.0 | `Vendor/Mandarin/NOTICE.txt` |
| Keyboard dictionaries | MIT, Apache-2.0, BSD-3-Clause, Unicode | `Resources/Keyboard/NOTICE.txt` |
| EasyList, EasyPrivacy, Fanboy's Annoyance List | CC BY-SA 3.0 | `Resources/Licenses/EasyList-LICENSE.txt` |
| Instrument Sans, JetBrains Mono, Newsreader, Noto, Source Serif 4 | OFL-1.1 | `Resources/Fonts` |
| Lobe Icons | MIT | `Resources/Licenses/LobeIcons-LICENSE.txt` |
| SwiftMath, Swift Sodium (fetched by Xcode) | MIT, ISC | `Resources/Licenses` |

Logos and product names belong to their owners and are shown only to name their services.

## Not in this repository

**Model weights** are downloaded by the app and have licences of their own. They include Zonos, Kokoro, PrimeTTS, Whisper, Depth Anything V2 Small, OpenANI-1 and EMAGE. NVIDIA Audio2Face-3D and MotionBricks are under the NVIDIA Open Model License. Their notices are kept beside the folders the weights go into.

**The voice of Companion** is not published here. `Resources/Voice/CompanionVoice.embedding.npy` holds a stock voice of Zonos instead, so Companion sounds different in your build.

**Character models** of Companion are not published here, because we may not pass them on under the GPL.
