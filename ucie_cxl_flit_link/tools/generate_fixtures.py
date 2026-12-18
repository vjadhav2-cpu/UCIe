"""Original CXL 3.0 fixtures, not copied specification text or figures.

CXL.mem (HBR slots): figures 4-52 (H4), 4-58 (H7), 4-64 (H14), 4-66 (H15).
One valid message per flit. H14/H15 are followed by four implicit data slots.
UCIe Format 4 replaces native integrity fields; bytes 240..241 are CXL CRD.

CXL.io: CXL PM VDMs (CXL 3.0 section 3.1.2, Figure 3-3 Flit Mode header,
Table 3-1 payload) in the UCIe Format 4 CXL.io layout (UCIe Figure 31):
bytes 2..237 carry Flit Mode TLP bytes, unused DWORDs are NOP-TLPs (zero),
bytes 238..241 are DLP bytes 2..5. No DLLP is conveyed (zero), because the
FDI DLLP interface is not modeled; byte 0 bit 4 = 0 (DLLP payload type).

ALMPs: CXL 3.0 Table 5-5/5-6 vLSM ALMPs at 256B flit bytes 2..5, the rest of
the flit zero, Format 4 protocol identifier 11b (UCIe Table 13).

Format 2 (68B, UCIe section 3.2.2): payloads are bytes 2..65 of the 256B
fixtures above. The Adapter treats them as opaque; they are unique per stream
but are NOT valid CXL 2.0 68B slot layouts. f68_wire.hex holds 68B wire flits
and f68_stream.hex the packed 64B beats for bursts of 1, 2, 15, 16, 17 and 40
flits, each closed with a PDS.

Each frame is checked by a receive-side decoder written separately from the
encoder before any output is written.
"""
from pathlib import Path
import argparse
import json
import random

ROOT = Path(__file__).resolve().parents[1]
PID = {'nop': 0, 'io': 1, 'cachemem': 2, 'almp': 3}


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


def wire_format(frame, protocol='cachemem'):
    result = bytearray(frame)
    flit_marker = frame[0] & 0x10 if protocol == 'io' else 0
    result[0] = (PID[protocol] << 6) | flit_marker
    result[1] = 0
    result[242:] = bytes(14)
    result[252:254] = crc(result[:128]).to_bytes(2, 'little')
    result[254:256] = crc(result[128:242]).to_bytes(2, 'little')
    return bytes(result)


# ---------------------------------------------------------------- 68B flits
BURSTS = (1, 2, 15, 16, 17, 40)


def wire68(payload, protocol):
    assert len(payload) == 64
    body = bytes((PID[protocol] << 6, 0)) + payload
    return body + crc(body).to_bytes(2, 'little')


def pack68(flits):
    """Byte stream of one burst: flits, PDS header, zero pad, two zero beats."""
    stream = b''.join(flits) + b'\x10\xc0'
    stream += bytes(-len(stream) % 64) + bytes(128)
    return [stream[i:i+64] for i in range(0, len(stream), 64)]


def unpack68(beats):
    """Independent receiver: walks one burst by absolute stream offset."""
    stream, flits, at = b''.join(beats), [], 0
    while not stream[at] & 0x10:
        body, check = stream[at:at+66], stream[at+66:at+68]
        assert crc(body) == int.from_bytes(check, 'little')
        flits.append(body[2:])
        at += 68
    assert stream[at:at+2] == b'\x10\xc0' and not any(stream[at+2:])
    assert len(beats) == at // 64 + 3
    return flits


# ---------------------------------------------------------------- CXL.mem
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


# ---------------------------------------------------------------- CXL.io
PM_OPCODE = {'agent_info': 0x00, 'pmreq': 0x04, 'credit_rtn': 0xfe}


def create_io(meta):
    """Encode one CXL PM VDM (message with 4-DW data) as a Format 4 CXL.io flit."""
    tlp = bytearray(32)
    tlp[0] = 0x76                      # Type: message with data, local terminate
    tlp[1] = 0x00                      # TC=000b, OHC=0_0000b
    tlp[2] = 0x00                      # TS=000b, Attr=000b, Length[9:8]=00b
    tlp[3] = 0x04                      # Length[7:0]: four data DWORDs
    tlp[4:6] = meta['requester_id'].to_bytes(2, 'big')
    tlp[6] = 0x00                      # EP=0, reserved for CXL
    tlp[7] = 0x7e                      # Message Code: Vendor Defined Type 0
    tlp[10:12] = (0x1e98).to_bytes(2, 'big')
    tlp[15] = 0x68                     # CXL VDM Code: CXL PM message
    tlp[16] = PM_OPCODE[meta['opcode']]
    tlp[17] = meta['agent_id'] & 0x7f
    tlp[18:20] = meta['parameter'].to_bytes(2, 'little')
    tlp[20:32] = meta['payload'].to_bytes(12, 'little')
    f = bytearray(256)
    f[0] = 0x40                        # CXL.io, Stack 0, DLLP payload type 0
    f[2:34] = tlp
    return bytes(f)


def decode_io(frame):
    """Independent receive-side decoder: field extraction by DWORD/bit position."""
    assert len(frame) == 256 and frame[0] == 0x40 and frame[1] == 0
    dw = [int.from_bytes(frame[2+4*i:6+4*i], 'big') for i in range(59)]
    tlp_type = dw[0] >> 24
    assert tlp_type == 0b0111_0110, 'not a local-terminate message with data'
    assert (dw[0] >> 21) & 7 == 0 and (dw[0] >> 16) & 31 == 0      # TC, OHC
    assert (dw[0] >> 13) & 7 == 0 and (dw[0] >> 10) & 7 == 0       # TS, Attr
    length = dw[0] & 0x3ff
    assert length == 4
    requester = dw[1] >> 16
    assert (dw[1] >> 15) & 1 == 0, 'poisoned'
    assert (dw[1] >> 8) & 0x7f == 0
    assert dw[1] & 0xff == 0x7e
    assert dw[2] >> 16 == 0 and dw[2] & 0xffff == 0x1e98
    assert dw[3] >> 8 == 0 and dw[3] & 0xff == 0x68
    data = frame[18:34]
    opcode = {v: k for k, v in PM_OPCODE.items()}[data[0]]
    assert data[1] & 0x80 == 0
    agent = data[1] & 0x7f
    parameter = int.from_bytes(data[2:4], 'little')
    payload = int.from_bytes(data[4:16], 'little')
    request = parameter & 1
    if opcode == 'credit_rtn':
        assert parameter == 0 and payload >> 15 == 0
    elif opcode == 'agent_info':
        assert parameter >> 1 == 0          # INDEX 0 only
        assert payload >> 8 == 0 and (request or payload & 1)
    else:
        assert parameter & ~0x5 == 0 and payload >> 32 == 0
    assert all(x == 0 for x in dw[8:]), 'unused TLP DWORDs must be NOP-TLPs'
    return dict(requester_id=requester, opcode=opcode, agent_id=agent,
                parameter=parameter, payload=payload)


def io_meta(direction, i, rng):
    if direction == 'a':      # host PM2IP
        opcode = ('credit_rtn', 'agent_info', 'pmreq')[i % 3]
        parameter = 0 if opcode == 'credit_rtn' else 1
        if opcode == 'credit_rtn':
            payload = 1 + (i % 255) | ((0x11 << 8) if i == 0 else 0)
        elif opcode == 'agent_info':
            payload = 0
        else:
            payload = rng.getrandbits(32)
        agent = 0
        requester = 0x0100 + i
    else:                     # device IP2PM
        opcode = ('agent_info', 'pmreq', 'credit_rtn')[i % 3]
        parameter = 0
        if opcode == 'agent_info':
            payload = 1 | (rng.getrandbits(1) << 1)
        elif opcode == 'pmreq':
            payload = rng.getrandbits(32)
        else:
            payload = 1 + (i % 255)
        agent = 0x11
        requester = 0x0200 + i
    return dict(direction=direction, protocol='io', index=i, opcode=opcode,
                requester_id=requester, agent_id=agent, parameter=parameter, payload=payload)


# ---------------------------------------------------------------- ALMP
ALMP_REQ_STATES = {'active': 1, 'dapm': 3, 'l1.0': 4, 'l2': 8}
ALMP_STS_STATES = {'reset': 0, 'active': 1, 'pmnak': 2, 'l1.0': 4, 'l2': 8, 'retrain': 11}
VLSM = {'io': 1, 'cachemem': 2}


def create_almp(request, state, target):
    f = bytearray(256)
    f[0] = 0xc0
    f[2] = 0x00                                   # ALMP byte 0: reserved
    f[3] = 0x08                                   # vLSM ALMP
    f[4] = (0x80 if request else 0) | state
    f[5] = VLSM[target]
    return bytes(f)


def decode_almp(frame):
    assert frame[0] >> 6 == 3 and (frame[0] >> 5) & 1 == 0
    assert frame[3] == 0x08
    assert frame[4] & 0x70 == 0 and frame[5] >> 4 == 0
    target = {v: k for k, v in VLSM.items()}[frame[5] & 15]
    request = frame[4] >> 7
    table = ALMP_REQ_STATES if request else ALMP_STS_STATES
    state = {v: k for k, v in table.items()}[frame[4] & 15]
    assert frame[6:242] == bytes(236)
    return dict(request=request, state=state, target=target)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    rng = random.Random(2026)
    manifest = []
    outputs = {}
    sources = {}
    for direction in ('a', 'b'):
        fdi, wire = [], []
        sources['cachemem', direction] = fdi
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
    io_rng = random.Random(1990)
    io_manifest = []
    for direction in ('a', 'b'):
        fdi, wire = [], []
        sources['io', direction] = fdi
        for i in range(256):
            meta = io_meta(direction, i, io_rng)
            frame = create_io(meta)
            decoded = decode_io(frame)
            assert all(decoded[k] == meta[k] for k in decoded), (decoded, meta)
            fdi.append(frame[::-1].hex())
            wire.append(wire_format(frame, 'io')[::-1].hex())
            io_manifest.append(meta)
        outputs[f'io_{direction}_fdi.hex'] = '\n'.join(fdi)+'\n'
        outputs[f'io_{direction}_wire.hex'] = '\n'.join(wire)+'\n'
    almp_manifest, almp_wire = [], []
    for target in ('io', 'cachemem'):
        for request, table in ((1, ALMP_REQ_STATES), (0, ALMP_STS_STATES)):
            for name, value in table.items():
                frame = create_almp(request, value, target)
                assert decode_almp(frame) == dict(request=request, state=name, target=target)
                meta = dict(request=request, state=name, encoding=value, target=target,
                            bytes2_5=frame[2:6].hex())
                almp_manifest.append(meta)
                almp_wire.append(wire_format(frame, 'almp')[::-1].hex())
    outputs['almp_wire.hex'] = '\n'.join(almp_wire)+'\n'
    flits68, payloads68 = [], set()
    for direction in ('a', 'b'):
        for protocol in ('io', 'cachemem'):
            for text in sources[protocol, direction]:
                payload = bytes.fromhex(text)[::-1][2:66]
                payloads68.add((protocol, direction, payload))
                flits68.append(wire68(payload, protocol))
    assert len(flits68) == len(payloads68) == 1024
    stream, at = [], 0
    for burst in BURSTS:
        beats = pack68(flits68[at:at+burst])
        assert unpack68(beats) == [f[2:66] for f in flits68[at:at+burst]]
        stream += beats
        at += burst
    outputs['f68_wire.hex'] = '\n'.join(f[::-1].hex() for f in flits68)+'\n'
    outputs['f68_stream.hex'] = '\n'.join(b[::-1].hex() for b in stream)+'\n'
    outputs['manifest.json'] = json.dumps(manifest, indent=2)+'\n'
    outputs['io_manifest.json'] = json.dumps(io_manifest, indent=2)+'\n'
    outputs['almp_manifest.json'] = json.dumps(almp_manifest, indent=2)+'\n'
    directory = ROOT/'tb'/'fixtures'
    if not args.check:
        directory.mkdir(parents=True, exist_ok=True)
    for name, value in outputs.items():
        path = directory/name
        if args.check:
            assert path.read_text() == value, f'Fixture differs: {path}'
        else:
            path.write_text(value)
    print(f'PASS: 512 CXL.mem, 512 CXL.io and {len(almp_wire)} ALMP fixtures, '
          f'{len(flits68)} 68B flits and {len(stream)} packed beats '
          'independently decoded; hex files and manifests verified')


if __name__ == '__main__':
    main()
