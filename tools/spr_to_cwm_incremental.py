#!/usr/bin/env python3
"""
Przyrostowy konwerter Tibia.spr -> Tibia.cwm.

Daje taki sam plik jak spr_to_cwm.py, ale koduje tylko nowe i zmienione sprite'y.
PNG pozostalych przepisuje z poprzedniego .cwm. Obok .cwm trzyma indeks
(<cwm>.idx) z hashem surowych danych RLE kazdego sprite'a.

Indeks jest odrzucany (pelna przebudowa), gdy go brakuje, jest uszkodzony,
nie pasuje do .cwm albo powstal przy innych ustawieniach kodowania.

Wymaga:  pip install pillow

Uzycie:
    python tools/spr_to_cwm_incremental.py <Tibia.spr> <Tibia.cwm w katalogu cache>
"""

import argparse
import hashlib
import json
import os
import struct
import time
from pathlib import Path

from spr_to_cwm import HAS_ALPHA, HAS_U32_COUNT, SPRITE_SIZE, encode_cwm, encode_png

# Zwieksz po kazdej zmianie dekodowania lub kodowania PNG (takze encode_png
# w spr_to_cwm.py), inaczej stare PNG zostana uzyte ponownie.
ENCODER_VERSION = 1

DIGEST_SIZE = 16
PIXEL_COUNT = SPRITE_SIZE * SPRITE_SIZE
SETTINGS = {"encoder": ENCODER_VERSION, "size": SPRITE_SIZE, "alpha": HAS_ALPHA}


def digest(data: bytes) -> bytes:
    return hashlib.blake2b(data, digest_size=DIGEST_SIZE).digest()


def read_raw_sprites(spr_path: Path) -> dict[int, bytes]:
    """Zwraca {sprite_id: surowe dane RLE}, bez pustych slotow."""
    data = spr_path.read_bytes()
    count = struct.unpack_from("<I" if HAS_U32_COUNT else "<H", data, 4)[0]
    offsets = struct.unpack_from(f"<{count}I", data, 8 if HAS_U32_COUNT else 6)

    sprites: dict[int, bytes] = {}
    for sprite_id, off in enumerate(offsets, start=1):
        if off == 0:
            continue
        size = struct.unpack_from("<H", data, off + 3)[0]  # po 3 bajtach color key
        raw = data[off + 5:off + 5 + size]
        if len(raw) != size:
            raise SystemExit(f"Uszkodzony .spr: sprite {sprite_id} wychodzi poza plik.")
        sprites[sprite_id] = raw
    return sprites


def decode_sprite(raw: bytes) -> bytes:
    """Dekoduje RLE jednego sprite'a do RGBA."""
    channels = 4 if HAS_ALPHA else 3
    pixels = bytearray(PIXEL_COUNT * 4)
    p = 0
    write_idx = 0
    while p < len(raw) and write_idx < PIXEL_COUNT:
        transparent, colored = struct.unpack_from("<HH", raw, p)
        p += 4
        write_idx = min(write_idx + transparent, PIXEL_COUNT)
        colored = min(colored, PIXEL_COUNT - write_idx)

        run = raw[p:p + colored * channels]
        p += colored * channels
        start, end = write_idx * 4, (write_idx + colored) * 4
        for channel in range(channels):
            pixels[start + channel:end:4] = run[channel::channels]
        if not HAS_ALPHA:
            pixels[start + 3:end:4] = b"\xff" * colored
        write_idx += colored
    return bytes(pixels)


def read_cwm(data: bytes) -> dict[int, bytes]:
    """Zwraca {sprite_id: PNG} w kolejnosci wpisow w pliku."""
    version, _, entries = struct.unpack_from("<BII", data, 0)
    if version != 1:
        raise ValueError("nieznana wersja .cwm")
    pos = 9
    meta = []
    for _ in range(entries):
        offset, size, name_len = struct.unpack_from("<IIH", data, pos)
        pos += 10
        meta.append((int(data[pos:pos + name_len]), offset, size))
        pos += name_len
    return {sid: data[pos + offset:pos + offset + size] for sid, offset, size in meta}


def load_cache(cwm_path: Path, idx_path: Path) -> tuple[dict[int, bytes], dict[bytes, bytes]]:
    """Zwraca ({sprite_id: hash}, {hash: PNG}); puste, gdy cache nie nadaje sie do uzycia."""
    if not cwm_path.exists() or not idx_path.exists():
        print("      Brak cache - pelna konwersja.")
        return {}, {}
    try:
        header_line, digests = idx_path.read_bytes().split(b"\n", 1)
        header = json.loads(header_line)
        cwm_data = cwm_path.read_bytes()
        if header["settings"] != SETTINGS:
            raise ValueError("inne ustawienia kodowania")
        if header["cwm"] != digest(cwm_data).hex():
            raise ValueError("indeks nie pasuje do .cwm")
        pngs = read_cwm(cwm_data)
        if len(digests) != len(pngs) * DIGEST_SIZE:
            raise ValueError("niepelny indeks")
    except (ValueError, KeyError, TypeError, struct.error) as err:
        print(f"      Cache odrzucony ({err}) - pelna konwersja.")
        return {}, {}

    ids = {
        sid: digests[i * DIGEST_SIZE:(i + 1) * DIGEST_SIZE]
        for i, sid in enumerate(pngs)
    }
    return ids, {ids[sid]: png for sid, png in pngs.items()}


def save_cache(sprites: dict[int, bytes], hashes: dict[int, bytes], cwm_path: Path, idx_path: Path) -> None:
    """Zapis przez pliki tymczasowe: przerwanie nie zostawia uszkodzonego cache."""
    cwm_tmp = cwm_path.with_name(cwm_path.name + ".tmp")
    idx_tmp = idx_path.with_name(idx_path.name + ".tmp")

    encode_cwm(sprites, cwm_tmp)
    header = {"settings": SETTINGS, "cwm": digest(cwm_tmp.read_bytes()).hex()}
    # Ta sama kolejnosc co wpisy w .cwm (encode_cwm sortuje po sprite_id).
    idx_tmp.write_bytes(
        json.dumps(header).encode("ascii") + b"\n" + b"".join(hashes[sid] for sid in sorted(hashes))
    )
    os.replace(cwm_tmp, cwm_path)
    os.replace(idx_tmp, idx_path)


def main() -> None:
    ap = argparse.ArgumentParser(description="Przyrostowo pakuje Tibia.spr -> Tibia.cwm.")
    ap.add_argument("spr", type=Path, help="sciezka do Tibia.spr (64x64 native)")
    ap.add_argument("cwm", type=Path, help="Tibia.cwm w katalogu cache")
    args = ap.parse_args()
    idx_path = args.cwm.with_name(args.cwm.name + ".idx")
    started = time.monotonic()

    print(f"[1/3] Odczyt {args.spr} i cache ...", flush=True)
    raw_sprites = read_raw_sprites(args.spr)
    if not raw_sprites:
        raise SystemExit("Brak spritow w pliku zrodlowym.")
    hashes = {sid: digest(raw) for sid, raw in raw_sprites.items()}
    old_hashes, png_by_hash = load_cache(args.cwm, idx_path)

    if hashes == old_hashes:
        print(f"      Bez zmian ({len(hashes)} spritow). Uzywam istniejacego .cwm.")
        return

    # Identyczne sprite'y koduje raz.
    missing = {h: sid for sid, h in hashes.items() if h not in png_by_hash}
    print(f"[2/3] Kodowanie PNG: {len(missing)} nowych/zmienionych z {len(hashes)} spritow ...", flush=True)
    for i, (h, sid) in enumerate(missing.items(), 1):
        png_by_hash[h] = encode_png(decode_sprite(raw_sprites[sid]))
        if i % 5000 == 0 or i == len(missing):
            print(f"      ... {i}/{len(missing)}", flush=True)

    print(f"[3/3] Zapis {args.cwm} ...", flush=True)
    save_cache({sid: png_by_hash[h] for sid, h in hashes.items()}, hashes, args.cwm, idx_path)
    print(f"      Gotowe w {time.monotonic() - started:.1f} s.")


if __name__ == "__main__":
    main()
