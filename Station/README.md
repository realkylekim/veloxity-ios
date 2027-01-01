# StarMesh Station

Firmware that turns an ESP32 board into a station of StarMesh, and the tool that puts it there.

A station keeps closed letters until someone comes who can take them on, holds files that everyone near can read without
the internet, and passes both to other stations of the same owner. It answers over Wi-Fi (its own network, no internet) and
Bluetooth LE. Stations talk to each other with ESP-NOW. It needs no account and no server.

## Put it on a board

You need Python 3.10 or later on macOS, Windows or Linux, and a USB cable that carries data.

```
python3 -m pip install esptool
python3 tool/station.py
```

The tool finds the board, says which chip it is, copies what is on it to this computer, writes the firmware from `build/`
and shows the code with which the app makes the station yours. `python3 tool/station.py --help` lists the single steps:
`identify`, `install`, `backup`, `restore`, `read`, `verify`, `keygen`, `build`, `chipcell`.

Holding the BOOT button for 3 seconds lets the app take a station over without the code for two minutes. Holding it for 15
seconds erases the station.

## Signatures

The firmware in `build/` is not signed, and a board made with it cannot tell whose updates it gets: it takes one from an
owner only while "Accept unsigned firmware" is on. To have signatures checked, make a key of your own once and build again:

```
python3 tool/station.py keygen
python3 tool/station.py build
```

The key stays in `~/.starmesh-station` on your computer. Keep a copy of it: boards made with it take nothing else.
Building needs ESP-IDF 6.1.1.

## What has been checked, and what has not

| | |
|---|---|
| The core (letters, library, people, updates, relay between stations) | tested on a computer, `tests/run.sh` |
| Swift Station code against that core | tested on macOS over loopback, `tests/bench.sh` |
| ESP32, ESP32-C3, ESP32-C6, ESP32-S3, ESP32-S31 | the firmware compiles |
| Any of these boards in real use: writing over USB, Wi-Fi, Bluetooth, ESP-NOW, updates and returning to the version before | **not tried yet** |
| Private LTE with ChipCell | **not tried**, see below |

## Run the Station tests on macOS

Use the full iOS repository. The offline firmware kit includes the C tests only.
The bench was checked on macOS 27 with Xcode 27, CMake and an ESP-IDF 6.1.1 checkout including its submodules.
From the repository root, run

```sh
IDF="$HOME/esp/esp-idf-v6.1.1" zsh Station/tests/bench.sh
```

The script builds a native copy of ESP-IDF's TF-PSA-Crypto in a temporary folder. To reuse a native build, set
`PSA` to the directory containing `core/libtfpsacrypto.a`. With that variable set, `zsh Station/tests/run.sh`
runs just the C tests. Both scripts use the IDF path above by default.

The bench runs the C tests with AddressSanitizer and UndefinedBehaviorSanitizer, then builds a temporary Swift
package from the app sources and `Tests/ChatTests/StationTests.swift`. The package omits the UI and uses English
strings. XCTest starts the station core built by `host.sh` on loopback. A local ES2+ mock uses a fresh pair of
one-day client and server certificates for mutual TLS. The fixtures and keys are removed when the script exits.

Look for `ALL PASSED` from the C tests, then passing `StationTests` and `StationBenchTests` suites. The bench
checks ownership, membership, offline delivery, the file library, firmware transfer, station relay and simulated
eSIM orders. No physical radio, USB device or operator service is involved. These tests do not install profiles
or eSIMs, boot firmware, exercise the iOS UI or verify the contents of the bundled kit.

## What it does not protect

The line between phone and station is encrypted and the station proves who it is, with classical cryptography. Letters are
closed before they get here, also against a quantum computer. Files in the library are stored as they are, and the memory of
the board is not encrypted: whoever takes the board away can read the files and the password of its Wi-Fi.

## LTE

`chipcell` writes a build of the separate project [ChipCell](https://github.com/whstudio123/ChipCell) (GPL-3.0-or-later, not
included here) to an ESP32-S31. It asks twice before it does so and never starts the board. Sending on a mobile band without a
licence is forbidden nearly everywhere, and a shielded room does not replace the licence. It takes one phone with a SIM made
for it. eSIMs have not been shown to work with it.
