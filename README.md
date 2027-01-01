<p align="center"><img src="docs/images/header.jpg" alt="Five soft 3D characters called Dots: blue with a beret, yellow with glasses, white, pink with sunglasses and green" width="100%"></p>

<h1 align="center">Veloxity for iOS</h1>

<p align="center">
  <b>Your own AI, with any model, a real Linux computer and a memory that stays on your device.</b><br>
  Native Swift for iPhone, iPad and Apple Watch.
</p>

<p align="center">
  <a href="LICENSE"><img alt="Licence: GPL v3" src="https://img.shields.io/badge/licence-GPL--3.0-E2673B"></a>
  <img alt="Platform: iOS 27" src="https://img.shields.io/badge/iOS-27-1f1f1f">
  <img alt="Swift 5 language mode" src="https://img.shields.io/badge/Swift-5-F05138">
  <img alt="13 languages" src="https://img.shields.io/badge/languages-13-3F6FE0">
</p>

<p align="center"><b>English</b> · <a href="README.zh-Hant.md">繁體中文</a></p>

<table>
  <tr>
    <td width="25%"><img src="docs/images/chat.jpg" alt="A chat that suggests names for a quiet library"></td>
    <td width="25%"><img src="docs/images/dots.jpg" alt="A group of two Dots, one writing and one checking"></td>
    <td width="25%"><img src="docs/images/research.jpg" alt="A research report with numbered citations"></td>
    <td width="25%"><img src="docs/images/tasks.jpg" alt="A task that runs now, once, on repeat or on an event"></td>
  </tr>
</table>

## What it does

### Any model you like

Use models on the device, your own server, or a service you pay for, and switch in the middle of a conversation. There are native adapters for OpenAI, Anthropic, Gemini, Bedrock, Cohere, Cloudflare, Replicate, Hugging Face and Ollama, and everything that speaks an OpenAI-compatible protocol works too. Requests go straight from your device to the provider, and keys live in the Keychain. Give each kind of work its own model, set a budget, or let several models check each other.

### A computer inside the app

<table>
  <tr>
    <td width="33%"><img src="docs/images/linux.jpg" alt="Linux apps in their own windows, with a dock"></td>
    <td width="33%"><img src="docs/images/providers.jpg" alt="The Providers page, where each part of a Dot gets its own model"></td>
    <td width="33%"><img src="docs/images/shield.jpg" alt="Privacy Shield swapping private details for made-up ones"></td>
  </tr>
</table>

Dot OS is a small Linux that runs in the app, without a jailbreak or a server. Its programs open in windows of their own, next to your chat. Your Dot can work in the terminal, edit files and preview a website, and it asks before anything risky. You can also connect computers over SSH, RDP and VNC.

### Privacy Shield

Before a message goes to an outside model, names, phone numbers, addresses, keys and other private details are swapped for believable made-up ones. The answer is put right again as it streams in. Detection and the table of swaps stay on your device.

> [!IMPORTANT]
> This is pseudonymisation, not anonymity. In a blind test of 650 sentences in 13 languages, automatic mode missed part of 30 % of the private names, companies and addresses; companies were the weakest at 64 %. Use the preview to see what is sent when it matters. [How it was measured](Scripts/ShieldNames/README.md)

### And the rest

- **Dots** are assistants with a role, a personality, a journal and a memory you can read and erase. Put them in groups and let them work together.
- **StarMesh** passes encrypted messages between nearby devices, without the internet. The [Station](Station/README.md) firmware turns an ESP32 board into a relay.
- **Keyboard** with dictation and writing help, and on-device prediction for many languages, including Zhuyin, Cangjie and Pinyin.
- **Voice** that listens and speaks on the device.
- **Companion**, a 3D character drawn with Metal. Its character models and its own voice are not part of this repository.
- **Research** with sources you can open, **Study**, scheduled tasks, skills and health notes.

## Build it

You need a Mac with Apple silicon, Xcode 27 and about 15 GB of free space.

```sh
git clone --depth 1 https://github.com/realkylekim/veloxity-ios.git
cd veloxity-ios
open Veloxity.xcodeproj
```

Choose the **Veloxity** scheme and a simulator, then run. For a real device, pick your own team under Signing & Capabilities and change the bundle identifiers and app group.

**Models are not in the repository.** Speech, depth and motion models are downloaded the first time a feature needs them, and every part is checked against its SHA-256. See [Model downloads](docs/companion/ModelDownloads.md).

**Veloxity accounts are optional.** To chat without one, add a provider under Settings → Intelligence → Providers, or download a local model. Debug builds look for a Veloxity server on `localhost:3003`; set `VELOXITY_PRODUCTION=true` in the scheme to use the public one.

The Linux engine, Tor and the inference libraries come ready-built in `Vendor/`. [ComputerCore](ComputerCore) has the source, patches and build script for the Linux part.

## How it is organised

| Folder | What is in it |
| --- | --- |
| `App` | Start-up, windows and navigation |
| `Features` | One folder per feature: Chat, Dots, StarMesh, Companion, Health, Vault … |
| `Intelligence` | Providers and routing, Privacy Shield, agents, memory, local models |
| `ComputerCore` | The Linux engine, Dot OS, and SSH and remote desktop |
| `Keyboard` | The keyboard extension and its language engine |
| `Core` | Networking, storage, encryption and localisation |
| `DesignSystem`, `Rendering`, `Audio` | Interface parts, Metal and Markdown, voice |
| `Station` | ESP32 firmware and the tool that installs it |

[Architecture](docs/architecture/README.md) goes deeper, and [DESIGN.md](DESIGN.md) explains the look.

## Where it stands

Veloxity is under active development. Most of it has been tested in the simulator rather than on real devices. Provider adapters were tested against local mock servers, not with live keys. The Station firmware compiles for five ESP32 chips but has not been tried on a board. The Linux engine interprets x86 code without a JIT, so heavy programs are slow.

## Contribute

Issues and pull requests are welcome. Read [AGENTS.md](AGENTS.md) for the project's rules, keep text in the string catalogs, and check it before you open a pull request:

```sh
python3 Scripts/l10n/validate_localization.py
```

## Licence

Veloxity for iOS is free software under the [GNU General Public License v3.0](LICENSE). Parts made by others keep their own licences, listed in [THIRD_PARTY.md](THIRD_PARTY.md). The licence does not cover the trademarks and logos of other companies.

Dot OS stands on [iSH](https://github.com/ish-app/ish) and [Alpine Linux](https://alpinelinux.org). Thank you to everyone whose work is in here.
