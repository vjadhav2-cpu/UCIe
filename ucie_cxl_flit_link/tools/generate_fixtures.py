"""Original CXL 3.0 HBR fixtures, not copied specification text or figures.

Slot layouts: figures 4-52 (H4), 4-58 (H7), 4-64 (H14), 4-66 (H15).
One valid message per flit. H14/H15 are followed by four implicit data slots.
UCIe Format 4 replaces native integrity fields; bytes 240..241 are CXL CRD.
The receive-side decoder below independently extracts and validates the fields.
"""
from pathlib import Path
import argparse
import json
import random

ROOT = Path(__file__).resolve().parents[1]


def crc(message):
    assert len(message) <= 128
    state = 0
    for byte in message.ljust(128, b'\0'):
        for bit in range(8):
            feedback = (state >> 15) ^ ((byte >> bit) & 1)
            state = (state << 1) & 0xffff
            if feedback & 1:
                state ^= 0x8005
    return state


def wire_format(frame):
    result = bytearray(frame)
    result[:2] = b'\x80\0'
    result[242:] = bytes(14)
    result[252:254] = crc(result[:128]).to_bytes(2, 'little')
    result[254:256] = crc(result[128:242]).to_bytes(2, 'little')
    return bytes(result)


def create(kind, tag, address, data):
    f = bytearray(256)
    f[0] = 0x80
    downstream = kind in ('read_request', 'write_request')
    for slot in range(1, 15):
        f[slot*16] = 4 if downstream else 7  # invalid header padding
    h = bytearray(16)
    if downstream:
        h[0] = 0x30 | (4 if kind == 'read_request' else 14)
        # HDM-H: MemRd can use No-Op metadata (CXL table C-5); MemWr
        # must supply Meta0-State, value zero here (table C-7).
        h[1] = 0x30 if kind == 'read_request' else 0
        h[2:4] = tag.to_bytes(2, 'little')
        h[4:10] = (address >> 6).to_bytes(6, 'little')
    else:
        h[0] = 0x10 | (15 if kind == 'read_response' else 7)
        h[1] = ((tag & 15) << 4) | 3  # MetaField No-Op
        h[2] = (tag >> 4) & 255
        h[3] = tag >> 12
    f[2:16] = h[:14]
    if kind in ('write_request', 'read_response'):
        f[16:80] = data
    return bytes(f)


def decode_and_check(frame, expected):
    assert len(frame) == 256 and frame[:2] == b'\x80\0'
    assert frame[240:] == bytes(16)
    header = int.from_bytes(frame[2:16], 'little')
    fmt = header & 15
    assert (header >> 4) & 1
    kinds = {4: 'read_request', 14: 'write_request', 15: 'read_response', 7: 'completion'}
    kind = kinds[fmt]
    assert kind == expected['kind']
    if fmt in (4, 14):
        assert ((header >> 5) & 7) == 1  # MemRd/MemWr opcode=0001
        assert ((header >> 8) & 1) == 0
        assert ((header >> 9) & 7) == 0
        assert ((header >> 12) & 3) == (3 if kind == 'read_request' else 0)
        tag = (header >> 16) & 0xffff
        addr = ((header >> 32) & ((1 << 46)-1)) << 6
        assert addr == expected['address']
        assert header >> 78 == 0  # LD-ID, poison, BEP, TC and reserved are zero
    else:
        assert ((header >> 5) & 7) == 0  # MemData/Cmp=000
        assert ((header >> 8) & 3) == 3
        tag = ((header >> 12) & 15) | (((header >> 16) & 255) << 4) | (((header >> 24) & 15) << 12)
        assert header >> 28 == 0  # poison, load, LD-ID and extra valid messages
    assert tag == expected['tag']
    data_end = 80 if fmt in (14, 15) else 16
    if data_end == 80:
        assert frame[16:80].hex() == expected['data']
    for slot in range(1 if data_end == 16 else 5, 15):
        b = frame[slot*16:(slot+1)*16]
        assert b[0] == (4 if fmt in (4, 14) else 7) and b[1:] == bytes(15)
    return kind


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    rng = random.Random(2026)
    manifest = []
    outputs = {}
    for direction in ('a', 'b'):
        fdi, wire = [], []
        for i in range(256):
            kind = (('read_request', 'write_request') if direction == 'a' else ('read_response', 'completion'))[i % 2]
            data = bytes(rng.getrandbits(8) for _ in range(64))
            meta = dict(direction=direction, index=i, kind=kind, tag=0x100+i,
                        address=0x1000+i*64, data=data.hex())
            frame = create(kind, meta['tag'], meta['address'], data)
            decode_and_check(frame, meta)
            fdi.append(frame[::-1].hex())
            wire.append(wire_format(frame)[::-1].hex())
            manifest.append(meta)
        outputs[f'{direction}_fdi.hex'] = '\n'.join(fdi)+'\n'
        outputs[f'{direction}_wire.hex'] = '\n'.join(wire)+'\n'
    outputs['manifest.json'] = json.dumps(manifest, indent=2)+'\n'
    directory = ROOT/'tb'/'fixtures'
    if not args.check:
        directory.mkdir(parents=True, exist_ok=True)
    for name, value in outputs.items():
        path = directory/name
        if args.check:
            assert path.read_text() == value, f'Fixture differs: {path}'
        else:
            path.write_text(value)
    print('PASS: 512 CXL.mem fixtures independently decoded; four hex files and manifest verified')


if __name__ == '__main__':
    main()
