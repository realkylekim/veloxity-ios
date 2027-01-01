#!/usr/bin/env python3
"""StarMesh Station for macOS, Windows and Linux: puts the firmware on a board over USB, which an iPhone cannot do.

Needs Python 3.10 or later and `pip install esptool`. Run it without words behind it to be led through everything.
Nothing here talks to a server. Files come from this computer.
"""
import argparse, datetime, hashlib, json, os, pathlib, struct, subprocess, sys, time

HOME = pathlib.Path.home() / ".starmesh-station"
HERE = pathlib.Path(__file__).resolve().parent
# Checked by building this firmware for them. Which of them has run on a real board is written in README.md.
CHIPS = {"esp32": 0x1000, "esp32c3": 0x0, "esp32c6": 0x0, "esp32s3": 0x0, "esp32s31": 0x2000}
NOT = {"esp32s2": "has no Bluetooth", "esp32h2": "has no Wi-Fi", "esp32p4": "has no radio of its own", "esp32c2": "has too little memory", "esp32c5": "has not been checked with this firmware", "esp32c61": "has not been checked with this firmware"}


class Stop(Exception):
    """Something the person should read, and nothing went wrong in the program."""


# MARK: The package: one file with everything for one chip, and signatures over it
def _head(kind, n):
    for size, code, top in ((0, 0, 24), (1, 24, 1 << 8), (2, 25, 1 << 16), (4, 26, 1 << 32), (8, 27, 1 << 64)):
        if n < top:
            return bytes([kind << 5 | (code or n)]) + (n.to_bytes(size, "big") if size else b"")


def pack(v):
    if v is None: return b"\xf6"
    if isinstance(v, bool): return b"\xf5" if v else b"\xf4"
    if isinstance(v, int): return _head(0, v)
    if isinstance(v, bytes): return _head(2, len(v)) + v
    if isinstance(v, str): return _head(3, len(v.encode())) + v.encode()
    return _head(4, len(v)) + b"".join(map(pack, v))


def unpack(data):
    def one(at, deep=0):
        if deep > 6 or at >= len(data): raise Stop("This file is damaged.")
        kind, low = data[at] >> 5, data[at] & 31; at += 1
        if kind == 7:
            if low not in (20, 21, 22): raise Stop("This file is damaged.")
            return {20: False, 21: True, 22: None}[low], at
        if low >= 24:
            size = {24: 1, 25: 2, 26: 4, 27: 8}.get(low)
            if not size or at + size > len(data): raise Stop("This file is damaged.")
            low, at = int.from_bytes(data[at:at + size], "big"), at + size
        if kind == 0: return low, at
        if kind in (2, 3):
            if at + low > len(data): raise Stop("This file is damaged.")
            part = data[at:at + low]
            try: return (bytes(part) if kind == 2 else part.decode()), at + low
            except UnicodeDecodeError: raise Stop("This file is damaged.")
        if kind == 4 and low <= 64:
            out = []
            for _ in range(low): item, at = one(at, deep + 1); out.append(item)
            return out, at
        raise Stop("This file is damaged.")
    value, end = one(0)
    if end != len(data): raise Stop("This file is damaged.")
    return value


sha = lambda *parts: hashlib.sha256(b"".join(parts)).digest()
MARK = "SMFW1"


class Package:
    """[mark, manifest, signature of the firmware, firmware, [[place, flash size in MB or 0, bytes] ...], signature of all]"""
    def __init__(self, data):
        try: mark, self.manifest, self.sign, self.app, self.parts, self.whole = unpack(data)
        except (ValueError, TypeError): raise Stop("This is not a StarMesh Station firmware file.")
        if mark != MARK: raise Stop("This is not a StarMesh Station firmware file.")
        if not isinstance(self.manifest, bytes) or not isinstance(self.app, bytes):
            raise Stop("Expected a firmware manifest and an application image.")
        try: schema, self.chip, self.version, self.build, size, digest = unpack(self.manifest)
        except (ValueError, TypeError): raise Stop("This file is damaged.")
        if (type(schema) is not int or schema != 1 or not isinstance(self.chip, str)
                or type(self.build) is not int or not 0 < self.build <= 0xFFFFFFFF
                or not isinstance(self.version, str) or not self.version.isprintable()
                or not 0 < len(self.version.encode()) <= 32):
            raise Stop("Unknown or damaged firmware manifest.")
        if type(size) is not int or not 0 < size <= 0x1A0000 or size != len(self.app) or digest != sha(self.app): raise Stop("The firmware does not match its own checksum. Get the file again.")
        if self.chip not in CHIPS: raise Stop(f"This firmware is for {self.chip}, which is not supported.")

        if (self.sign is not None or self.whole is not None) and not all(
                isinstance(s, bytes) and len(s) == 64 for s in (self.sign, self.whole)):
            raise Stop("Both firmware and package signatures are required for a signed file.")
        # Every package must describe the complete layout for each supported
        # flash size. Never pass arbitrary offsets through to write_flash.
        expected = {(CHIPS[self.chip], 0): 0x8000 - CHIPS[self.chip], (0xF000, 0): 0x2000,
                    **{(0x8000, mb): 0x1000 for mb in (4, 8, 16)}}
        if not isinstance(self.parts, list): raise Stop("Missing flash layout.")
        for part in self.parts:
            if not isinstance(part, list) or len(part) != 3: raise Stop("Invalid flash layout.")
            place, only, image = part
            if (type(place) is not int or type(only) is not int or not isinstance(image, bytes)
                    or not 0 < len(image) <= expected.pop((place, only), 0)):
                raise Stop("Invalid or duplicate flash region.")
        if expected: raise Stop("Incomplete flash layout.")

    @staticmethod
    def whole_hash(manifest, parts): return sha(b"starmesh package 1", manifest, *(struct.pack(">II", p[0], p[1]) + sha(p[2]) for p in parts))

    def signed(self, public):
        """True when both signatures hold, None when there are none. One that does not hold stops everything."""
        if self.sign is None and self.whole is None: return None
        if public is None: raise Stop("There is no release key on this computer to check the signature with (keys/release.pub).")
        if not (check(public, sha(b"starmesh firmware 1", self.manifest), self.sign) and check(public, self.whole_hash(self.manifest, self.parts), self.whole)):
            raise Stop("The signature does not hold. This file was changed after it was signed, or signed by someone else. It will not be installed.")
        return True

    def pieces(self, megabytes):
        """What goes where on a board with this much flash."""
        size = max((s for s in (4, 8, 16) if s <= megabytes), default=0)
        if not size: raise Stop(f"This board has {megabytes} MB of flash. The station needs at least 4 MB.")
        out = [(place, data) for place, only, data in self.parts if only in (0, size)] + [(0x20000, self.app)]
        out.sort(); end = 0
        for place, data in out:
            if place < end or place + len(data) > size << 20: raise Stop("This file is damaged.")
            end = place + len(data)
        return out


# MARK: Keys
def curve():
    from cryptography.hazmat.primitives.asymmetric import ec
    return ec


def check(public, digest, sig):
    from cryptography.exceptions import InvalidSignature
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import utils
    if not isinstance(sig, bytes) or len(sig) != 64: return False
    key = curve().EllipticCurvePublicKey.from_encoded_point(curve().SECP256R1(), public)
    try: key.verify(utils.encode_dss_signature(int.from_bytes(sig[:32], "big"), int.from_bytes(sig[32:], "big")), digest, curve().ECDSA(utils.Prehashed(hashes.SHA256()))); return True
    except InvalidSignature: return False


def release_public():
    file = HERE.parent / "keys" / "release.pub"
    return bytes.fromhex(file.read_text().strip()) if file.exists() else None


def private():
    from cryptography.hazmat.primitives import serialization
    file = HOME / "release.key"
    return serialization.load_pem_private_key(file.read_bytes(), None) if file.exists() else None


def sign(key, digest):
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import utils
    r, s = utils.decode_dss_signature(key.sign(digest, curve().ECDSA(utils.Prehashed(hashes.SHA256()))))
    return r.to_bytes(32, "big") + s.to_bytes(32, "big")


def keygen(_):
    from cryptography.hazmat.primitives import serialization as z
    HOME.mkdir(mode=0o700, exist_ok=True); file = HOME / "release.key"
    if file.exists(): raise Stop(f"There is a key already: {file}. Stations that trust it would not take firmware signed with another one.")
    key = curve().generate_private_key(curve().SECP256R1())
    with os.fdopen(os.open(file, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as f: f.write(key.private_bytes(z.Encoding.PEM, z.PrivateFormat.PKCS8, z.NoEncryption()))
    public = key.public_key().public_bytes(z.Encoding.X962, z.PublicFormat.UncompressedPoint)
    folder = HERE.parent / "keys"; folder.mkdir(exist_ok=True); (folder / "release.pub").write_text(public.hex() + "\n")
    (HERE.parent / "firmware" / "main" / "release_key.h").write_text("// Written by `station.py keygen`. Firmware signed with the other half of this key is trusted.\n#include <stdint.h>\nstatic const uint8_t station_release_key[65] = {" + ", ".join(map(str, public)) + "};\n")
    print(f"The key that signs firmware is in {file}. Keep a copy of it somewhere safe, and give it to nobody.\nBuild the firmware again, so that it knows the key.")


# MARK: Making
def find_idf():
    idf = pathlib.Path(os.environ.get("IDF_PATH", pathlib.Path.home() / "esp" / "esp-idf-v6.1.1"))
    if not (idf / "tools" / "idf.py").exists(): raise Stop("ESP-IDF 6.1.1 was not found. Install it from docs.espressif.com, then set IDF_PATH, or choose firmware that is built already.")
    return idf


def build(a):
    idf = find_idf(); out = pathlib.Path(a.out).resolve(); done = []
    for chip in a.chip or list(CHIPS):
        folder = out / chip; folder.mkdir(parents=True, exist_ok=True); print(f"Building for {chip}. This takes a minute or two.", flush=True)
        # In a terminal where ESP-IDF is active its own Python is used; on this Mac build.sh finds it.
        with open(out / f"{chip}.log", "w") as log:
            if os.name != "nt" and (HERE.parent / "build.sh").exists() and "IDF_PYTHON_ENV_PATH" not in os.environ and subprocess.run(["which", "zsh"], capture_output=True).returncode == 0:
                code = subprocess.run(["zsh", str(HERE.parent / "build.sh"), chip], env={**os.environ, "OUT": str(out), "IDF": str(idf), "VERSION": a.version, "BUILD": str(a.build)}, stdout=log, stderr=log).returncode
            else:
                code = subprocess.run([sys.executable, str(idf / "tools" / "idf.py"), "-C", str(HERE.parent / "firmware"), "-B", str(folder), "-D", f"SDKCONFIG={folder / 'sdkconfig'}", "-D", f"IDF_TARGET={chip}", "-D", f"STATION_VERSION={a.version}", "-D", f"STATION_BUILD={a.build}", "build"], stdout=log, stderr=log).returncode
        if code or not (folder / "starmesh_station.bin").exists(): raise Stop(f"The build for {chip} did not work. What the compiler said is in {out / (chip + '.log')}.")
        done.append(bundle(chip, folder, out, a.version, a.build))
    return done


def tables(idf):
    out = {}
    for size in (4, 8, 16):
        made = subprocess.run([sys.executable, str(idf / "components" / "partition_table" / "gen_esp32part.py"), "-q", "--flash-size", f"{size}MB", str(HERE.parent / "firmware" / f"partitions_{size}mb.csv"), "-"], capture_output=True)
        if made.returncode: raise Stop(made.stderr.decode()[-400:])
        out[size] = made.stdout
    return out


def bundle(chip, folder, out, version, number):
    app = (folder / "starmesh_station.bin").read_bytes(); manifest = pack([1, chip, version, number, len(app), sha(app)])
    parts = [[CHIPS[chip], 0, (folder / "bootloader" / "bootloader.bin").read_bytes()], [0xF000, 0, (folder / "ota_data_initial.bin").read_bytes()]] + [[0x8000, size, data] for size, data in tables(find_idf()).items()]
    key = private(); one = sign(key, sha(b"starmesh firmware 1", manifest)) if key else None; two = sign(key, Package.whole_hash(manifest, parts)) if key else None
    file = pathlib.Path(out) / f"starmesh-station-{chip}-{version}.smfw"; data = pack([MARK, manifest, one, app, parts, two]); Package(data); file.write_bytes(data)
    print(f"{file.name}: {len(data) / 1e6:.1f} MB, {'signed' if key else 'not signed'}"); return file


# MARK: The board
def ports():
    from serial.tools import list_ports
    return [p for p in list_ports.comports() if p.vid is not None or "usb" in p.device.lower()]


def choose(title, items, show):
    if not items: return None
    if len(items) == 1: print(f"{title}: {show(items[0])}"); return items[0]
    print(title)
    for i, one in enumerate(items, 1): print(f"  {i}  {show(one)}")
    while True:
        said = input("Number: ").strip()
        if said.isdigit() and 1 <= int(said) <= len(items): return items[int(said) - 1]


class Board:
    def __init__(self, port=None, helper=True):
        try: import esptool, serial  # noqa: F401
        except ImportError: raise Stop("esptool is missing. Install it with:  python3 -m pip install esptool")
        from esptool import cmds
        if not port:
            found = choose("Board", ports(), lambda p: f"{p.device}  {p.description}")
            if not found: raise Stop("No board is connected. Use a USB cable that carries data, not only power. On Windows a board with a CP210x or CH340 chip needs the driver of its maker.")
            port = found.device
        self.port, self.cmds = port, cmds
        try: self.esp = cmds.detect_chip(port)
        except Exception as e: raise Stop(f"The board on {port} does not answer ({e}). Hold BOOT, press RESET once, let go of BOOT and try again.")
        self.chip = self.esp.CHIP_NAME.lower().replace("-", ""); self.model = self.esp.get_chip_description(); self.mac = ":".join(f"{b:02x}" for b in self.esp.read_mac())
        self.esp = cmds.run_stub(self.esp) if helper else self.esp; cmds.attach_flash(self.esp)
        found = cmds.detect_flash_size(self.esp); self.size = int(found[:-2]) if found and found.endswith("MB") else 0

    def describe(self): print(f"{self.model}, {self.size} MB of flash, {self.mac}")

    def suits(self):
        if self.chip in CHIPS and self.size >= 4: print("This board can be a station."); return
        if self.chip in CHIPS: raise Stop(f"This board has only {self.size} MB of flash. The station needs 4 MB.")
        raise Stop(f"This board cannot be a station: {self.chip} {NOT.get(self.chip, 'is not known to this tool')}.")

    def blank(self): return set(self.esp.read_flash(0x8000, 0x1000)) == {0xFF}

    def backup(self, folder):
        folder = pathlib.Path(folder); folder.mkdir(parents=True, exist_ok=True); name = f"{self.chip}-{self.mac.replace(':', '')}-{datetime.datetime.now():%Y%m%d-%H%M%S}"
        print(f"Copying all {self.size} MB of the board to this computer."); data = self.cmds.read_flash(self.esp, 0, self.size << 20)
        if data is None or len(data) != self.size << 20: raise Stop("The copy is not complete. Nothing on the board was changed.")
        file = folder / (name + ".bin")
        with os.fdopen(os.open(file, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as f: f.write(data)
        (folder / (name + ".json")).write_text(json.dumps({"chip": self.chip, "mac": self.mac, "megabytes": self.size, "sha256": hashlib.sha256(data).hexdigest(), "made": datetime.datetime.now().isoformat(timespec="seconds")}, indent=1))
        print(f"Saved as {file}. It holds the secret of the station and its Wi-Fi password, so keep it to yourself."); return file

    def write(self, pieces, reset=True, erase=False):
        # write_flash reads back a checksum of every piece from the board and stops when one differs.
        self.cmds.write_flash(self.esp, [(place, bytes(data)) for place, data in pieces], flash_size="detect" if reset else "keep", flash_mode="keep", flash_freq="keep", erase_all=erase)
        if reset: self.cmds.reset_chip(self.esp, "hard-reset")

    def listen(self, seconds=25):
        """Waits for the board to say who it is now."""
        import serial
        try: self.esp._port.close()
        except Exception: pass
        until, held = time.time() + seconds, b""; line = None
        while time.time() < until:
            try:
                # A board with USB of its own goes away for a moment when it restarts.
                line = line or serial.Serial(self.port, 115200, timeout=0.3); held = (held + line.read(512))[-8192:]
            except (serial.SerialException, OSError): line = None; time.sleep(0.4); continue
            for mark in (b"\nSTATION ", b"\nSTATION-FAILED "):
                at = held.rfind(mark); end = held.find(b"\n", at + 1)
                if at >= 0 and end > 0:
                    try: return mark == b"\nSTATION ", json.loads(held[at + len(mark):end])
                    except ValueError: pass
        return None, None


def yes(ask): return input(f"{ask} [y/N] ").strip().lower() in ("y", "yes")


def install(a):
    file = pathlib.Path(a.file); package = Package(file.read_bytes()); signed = package.signed(release_public())
    print(f"Firmware {package.version} (build {package.build}) for {package.chip}, " + ("signature is good." if signed else "NOT SIGNED."))
    board = Board(a.port); board.describe(); board.suits()
    if package.chip != board.chip: raise Stop(f"This firmware is for {package.chip}, and the board is {board.chip}. Nothing was changed.")
    if not signed and not yes("Nobody has signed this firmware. Install it only if you built it yourself. Go on?"): raise Stop("Nothing was changed.")
    pieces = package.pieces(board.size)
    if not board.blank():
        if a.no_backup: print("No copy is made, as asked.")
        else: board.backup(a.backups)
    if a.no_backup and not yes("Write firmware without a recovery copy?"): raise Stop("Nothing was changed.")
    if a.fresh and not yes("Everything on the board will be erased, also the letters and files of a station. Go on?"): raise Stop("Nothing was changed.")
    # Without --fresh only the firmware changes: settings, owner, letters and files stay where they are.
    print("Writing. Leave the board connected."); board.write(pieces, erase=a.fresh); print("Written and checked. The board starts now.")
    good, who = board.listen()
    if good is None: print("The board has not said anything yet. Press RESET, then run:  station.py read"); return
    if not good: raise Stop(f"The firmware started and then stopped at: {who.get('part')}. Put the copy back with:  station.py restore")
    introduce(who)


def introduce(who):
    print(f"\nStation {who['id']} runs version {who['version']}.")
    if who["claimed"]: print("It has an owner. Open StarMesh on the owner's iPhone to see it.")
    else: print(f"In Veloxity open StarMesh, Stations, choose \"{who['name']}\" and enter this code:\n\n      {who['code'][:5]} {who['code'][5:]}\n\nWhoever enters it first owns the station.")


def read(a):
    import types
    port = a.port or getattr(choose("Board", ports(), lambda p: f"{p.device}  {p.description}"), "device", None)
    if not port: raise Stop("No board is connected.")
    print("Press RESET on the board if nothing appears."); good, who = Board.listen(types.SimpleNamespace(port=port, esp=None), 40)
    if not good: raise Stop("The board has not said who it is.")
    introduce(who)


def restore(a):
    file = pathlib.Path(a.file); note = json.loads(file.with_suffix(".json").read_text()); data = file.read_bytes()
    if hashlib.sha256(data).hexdigest() != note["sha256"]: raise Stop("This copy is damaged. It will not be written.")
    board = Board(a.port); board.describe()
    if board.chip != note["chip"] or board.size != note["megabytes"]: raise Stop("This copy is from another kind of board.")
    if board.mac != note["mac"] and not yes("This copy is from another board of the same kind. Two stations with one identity cannot be told apart. Go on?"): raise Stop("Nothing was changed.")
    if not yes(f"The board goes back to how it was on {note['made'].replace('T', ' at ')}. What came later is lost. Go on?"): raise Stop("Nothing was changed.")
    board.write([(0, data)]); print("Everything is as it was.")


def backup(a): board = Board(a.port); board.describe(); board.backup(a.backups); board.cmds.reset_chip(board.esp, "hard-reset")
def identify(a): board = Board(a.port); board.describe(); print("Empty." if board.blank() else "There is something on it."); board.cmds.reset_chip(board.esp, "hard-reset"); board.suits()


def verify(a):
    p = Package(pathlib.Path(a.file).read_bytes()); s = p.signed(release_public()); print(f"{p.chip}, version {p.version}, build {p.build}, {len(p.app)} bytes. " + ("The signature is good." if s else "It is not signed.")); return 0 if s else 2


# MARK: ChipCell, an experiment with LTE that this tool only writes and never starts
WARNING = """
ChipCell (github.com/whstudio123/ChipCell) turns an ESP32-S31 into a tiny LTE cell. It is somebody else's work under
GPL-3.0 and is not part of StarMesh.

  - Transmitting on a cellular band without a licence is against the law nearly everywhere.
  - A shielded box is needed as well, and it does not replace the licence.
  - The board can begin to transmit as soon as it has power or is reset. It cannot tell whether it is shielded.
  - It serves one phone, needs a programmable test SIM of your own, and has not been shown to work with an eSIM.
"""


def chipcell(a):
    folder = pathlib.Path(a.folder); args = folder / "flash_args"
    if not args.exists(): raise Stop("Build ChipCell as its own instructions say, and give the build folder that holds flash_args.")
    print(WARNING)
    for ask in ("I hold a licence, or written permission, for this band at this place", "The board is inside a shielded enclosure, and I will keep it without power outside of it"):
        if input(f"{ask}.\nType AGREE to say so: ").strip() != "AGREE": raise Stop("Nothing was written.")
    pieces = []
    for line in args.read_text().splitlines():
        words = line.split()
        if len(words) == 2 and words[0].startswith("0x"):
            part = (folder / words[1]).resolve()
            if not part.is_relative_to(folder.resolve()): raise Stop("This build folder points to files outside of itself.")
            pieces.append((int(words[0], 16), part.read_bytes()))
    if not pieces: raise Stop("There is nothing to write in this folder.")
    board = Board(a.port, helper=False); board.describe()   # its authors ask to write without the helper program
    if board.chip != "esp32s31": raise Stop("ChipCell runs on an ESP32-S31 only. Nothing was written.")
    if not board.blank(): board.backup(a.backups)
    board.write(pieces, reset=False)
    print("\nWritten. The board was NOT started and stays in its loader. Unplug it now. Give it power again only inside the enclosure.")


def inspect_kit(folder):
    """Preflight the exported kit without opening a serial port or contacting a server."""
    for chip in CHIPS:
        files = list(pathlib.Path(folder).glob(f"starmesh-station-{chip}-*.smfw"))
        if len(files) != 1: raise Stop(f"Expected one firmware image for {chip}.")
        package = Package(files[0].read_bytes())
        if package.chip != chip: raise Stop(f"Wrong chip in {files[0].name}.")
        signed = package.signed(release_public())
        for mb in (4, 8, 16): package.pieces(mb)
        print(f"{chip}: {package.version} ({package.build}), 4/8/16 MB — " +
              ("signature verified" if signed else "checksum matched, unsigned"))


def guide(a):
    print("StarMesh Station\n"); board = Board(a.port); board.describe(); board.suits(); chip, port = board.chip, board.port; board.esp._port.close()
    found = sorted({f for base in (pathlib.Path.cwd(), HERE.parent / "build", pathlib.Path.home() / "Downloads") if base.exists() for f in base.glob(f"starmesh-station-{chip}-*.smfw")}, key=lambda f: f.stat().st_mtime, reverse=True)
    pick = choose("\nFirmware", [*found, "Another file", "Build it on this computer"], lambda f: f if isinstance(f, str) else f"{f.name}  in {f.parent}")
    if pick == "Another file": pick = pathlib.Path(input("File: ").strip().strip("'\"")).expanduser()
    elif pick == "Build it on this computer": pick = build(argparse.Namespace(chip=[chip], out=HERE.parent / "build", version="1.0.0", build=1))[0]
    a.port, a.file, a.fresh, a.no_backup = port, pick, False, False; install(a)


def main(words=None):
    p = argparse.ArgumentParser(prog="station.py", description="Puts StarMesh Station on an ESP32 board.")
    p.add_argument("--port"); p.add_argument("--backups", default=str(HOME / "backups"), help="where copies of boards are kept"); p.set_defaults(run=guide)
    s = p.add_subparsers()
    def add(name, run, text): q = s.add_parser(name, help=text); q.set_defaults(run=run); return q
    q = add("check-kit", lambda a: inspect_kit(a.folder), "validate every board image offline without a USB device"); q.add_argument("folder", nargs="?", default=str(HERE.parent / "build"))
    add("identify", identify, "say which board this is and whether it can be a station")
    q = add("install", install, "put firmware on the board, or update it"); q.add_argument("file"); q.add_argument("--fresh", action="store_true", help="erase everything first"); q.add_argument("--no-backup", action="store_true")
    add("backup", backup, "copy the whole board to this computer"); add("restore", restore, "put a copy back").add_argument("file"); add("read", read, "read the code of a station")
    add("verify", verify, "check a firmware file").add_argument("file"); add("keygen", keygen, "make the key that signs your firmware")
    q = add("build", build, "build and sign firmware with ESP-IDF"); q.add_argument("chip", nargs="*", choices=[*CHIPS, []]); q.add_argument("--version", default="1.0.0"); q.add_argument("--build", type=int, default=1); q.add_argument("--out", default=str(HERE.parent / "build"))
    add("chipcell", chipcell, "write an LTE experiment without starting it").add_argument("folder")
    a = p.parse_args(words)
    try: result = a.run(a); return result if isinstance(result, int) else 0
    except Stop as e: print(f"\n{e}", file=sys.stderr); return 1
    except FileNotFoundError as e: print(f"\nThere is no file {e.filename}.", file=sys.stderr); return 1
    except (KeyboardInterrupt, EOFError): print("\nStopped.", file=sys.stderr); return 1


if __name__ == "__main__": sys.exit(main())
