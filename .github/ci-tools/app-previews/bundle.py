"""Offline contract for a reviewed, two-slot App Store preview bundle."""
import hashlib
import json
from pathlib import Path
import re
import struct
import tempfile
import os

LOCALES = Path(__file__).resolve().parents[1] / "app-store-release-locales.json"
# Placement profile, legacy preview set, encoded width and height.
DEVICES = {
    "phone": ("IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE", "IPHONE_67", 886, 1920),
    "pad": ("IPAD_13_PROFILE", "IPAD_PRO_3GEN_129", 1600, 1200),
    "duo": ("IPHONE_DUO_PROFILE", "IPHONE_DUO", 1920, 886),
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def save(path, value):
    """Make mutation intents durable before sending a request."""
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write((json.dumps(value, indent=2, ensure_ascii=False) + "\n").encode())
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, path)
    fd = os.open(path.parent, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def boxes(data, kind):
    # ISO BMFF box sizes include the header. Skip mdat without copying media.
    pos = 0
    while pos < len(data):
        size, name = struct.unpack_from(">I4s", data, pos)
        header = 8
        if size == 1:
            size = struct.unpack_from(">Q", data, pos + 8)[0]
            header = 16
        if size == 0:
            size = len(data) - pos
        require(header <= size <= len(data) - pos, "Invalid MP4 box")
        if name == kind:
            yield data[pos + header:pos + size]
        pos += size


def one(items):
    items = list(items)
    require(len(items) == 1, f"Expected one entry, found {len(items)}")
    return items[0]


def check_movie(raw, device, poster):
    """Inspect the exported tracks. Decoded-frame and mix QA happens at composition."""
    movie = one(boxes(memoryview(raw), b"moov"))
    tracks = {}
    for track in boxes(movie, b"trak"):
        media = one(boxes(track, b"mdia"))
        handler = bytes(one(boxes(media, b"hdlr"))[8:12])
        table = one(boxes(one(boxes(media, b"minf")), b"stbl"))
        desc = one(boxes(table, b"stsd"))
        require(handler not in tracks, "Duplicate media track")
        tracks[handler] = bytes(desc[12:16])
        if handler == b"vide":
            size = struct.unpack_from(">HH", desc, 40)
            require(size == DEVICES[device][2:], f"Unexpected {device} size {size}")
            mdhd = one(boxes(media, b"mdhd"))
            scale, duration = (struct.unpack_from(">IQ", mdhd, 20) if mdhd[0]
                               else struct.unpack_from(">II", mdhd, 12))
            frames = struct.unpack_from(">I", one(boxes(table, b"stsz")), 8)[0]
            require(scale and frames * scale == duration * 30 and 450 <= frames <= 900,
                    "Expected a 15–30 second 30 fps preview")
            require(re.fullmatch(r"00:00:[0-5][0-9]:[0-2][0-9]", poster) and
                    int(poster[6:8]) * 30 + int(poster[9:]) < frames, "Invalid poster timecode")
    require(tracks == {b"vide": b"avc1", b"soun": b"mp4a"}, "Expected H.264 and AAC")


def media(folder, row):
    path = Path(row["path"])
    require(not path.is_absolute() and ".." not in path.parts and path.suffix == ".mp4",
            "Expected a relative MP4 path")
    path = (folder / path).resolve(strict=True)
    require(path.is_relative_to(folder.resolve()) and path.is_file(), "File outside bundle")
    require(0 < path.stat().st_size == row["bytes"] <= 524288000, f"Bad length for {path.name}")
    data = path.read_bytes()
    require(digest(data) == row["sha256"], f"Hash mismatch for {path.name}")
    return data


def validate(path):
    config = read(LOCALES)
    codes = {x["appStoreLocale"] for x in config["localizations"]}
    doc = read(path)
    require(doc["schemaVersion"] == 1 and doc["bundleId"] == config["bundleId"]
            and config["platform"] == "IOS", "Unsupported manifest or app")
    require(re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", doc["version"]), "Invalid version")
    require(doc["mix"] in ("Music", "Stones"), "Choose one soundtrack")
    groups = {}
    files = set()
    for item in doc["previews"]:
        code, device, slot = (item[k] for k in ("locale", "device", "slot"))
        require(code in codes and device in DEVICES and type(slot) is int and slot in (1, 2),
                f"Unexpected preview slot {code} {device} {slot}")
        group = groups.setdefault(f"{code}/{device}", [])
        require(slot == len(group) + 1 and (path.parent / item["path"]).resolve() not in files,
                "Duplicate or unordered preview")
        require(Path(item["path"]).name == doc["mix"] + ".mp4", "Unexpected soundtrack")
        check_movie(media(path.parent, item), device, item["poster"])
        group.append(item)
        files.add((path.parent / item["path"]).resolve())
    require(groups and all(len(g) == 2 for g in groups.values()), "Expected two videos per group")
    return doc, groups
