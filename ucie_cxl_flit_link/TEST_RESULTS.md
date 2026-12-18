# Test results

Validation date: 2026-12-18. Simulator: Verilator 5.055 devel, `--assert`
enabled, fatal-on-warning retained. Plan: [ADAPTER_TEST_PLAN.md](ADAPTER_TEST_PLAN.md).

**Tested digital profile:** UCIe 1.0 Standard 256-byte Format 4 (CXL 256B) and
68-byte Format 2 (CXL 68B), CRC
enabled, retry disabled, Stack 0 only, CXL.io and CXL.cachemem interfaces (CXL.mem
traffic on cachemem), endpoint A = DP and B = UP, 512-bit beats, four-entry flit
FIFOs per protocol and direction, two-clock mainband latency, common clock and
reset, behavioral PHY. Testbenches shorten the RTL timers (negotiation timeout
64 clocks in the link suite and 256 in the plan suites; PM, PMNAK, retrain, and
LinkError residency similarly reduced).

## Summary

| Validation | Result |
| --- | --- |
| Fixtures (`--check`) | 512 CXL.mem, 512 CXL.io, and 20 ALMP frames, 1,024 68B flits, and 113 packed 68B beats independently decoded; golden wire data match. |
| Codec/CRC unit suite | 7 cases passed. |
| Sideband transport unit suite | 3 cases passed. |
| Capability suite (CAP-01..16) | 92 cases passed: 21 peer profiles accepted, 33 rejected, plus FinCap/message/timeout/reset cases. |
| State suite (LSM-01..15) | 59 cases passed. |
| Arbitration suite (ARB-01..11) | 43 cases passed. |
| ALMP suite (ALMP-01..12) | 34 cases passed. |
| Link suite, seeds 1, 7, 42, 2026 | 49 cases passed per seed (41 original + E2E-01..08). |
| 68B suite (F68-01..12), seeds 1, 7, 42, 2026 | 95 cases passed per seed. |
| RTL lint | Passed without warnings. |
| Waveform run (`make trace`, link seed 1) | 49 cases passed; `build/cxl_flit_link.vcd` generated. |
| Reused FIFO and CRC generator | Byte-for-byte identical to the original repository files. |

`make test` completed with exit status 0 with **814
passing case executions** (7 + 3 + 92 + 59 + 43 + 34 + 4 × 49 + 4 × 95). No assertion
failed and no watchdog expired.

## Plan traceability

| Plan ID | Cases | Notes |
| --- | --- | --- |
| CAP-01 | `CAP-01_target_profile` | Full profile, traffic on both protocols both ways. |
| CAP-02 | `CAP-02_DP_sideband_late`, `CAP-02_DP_PHY_late` | Late readiness at either side. |
| CAP-03, CAP-07 | 26 `CAP-07_*` peer-advertisement cases at DP and UP | Reference model `ref_adv_acceptable` predicts accept/reject; extra one-sided bits ignored; retimer, wrong/no role, Stack 1 only, multi-protocol with one stack, Format 5/6 without CXL 256B, streaming-only rejected with `ERR_MODE`. |
| CAP-04 | `CAP-04_no_CXL256_at_DP/UP_falls_back_to_68B`, `CAP-04_no_flit_format_at_DP/UP` | One side without 256B: Format 2 with traffic. Neither format common: `ERR_MODE`, no traffic. |
| CAP-05, CAP-06 | `CAP-05_*`, `CAP-06_*` | CXL.io required; CXL.mem enabled only when common; CXL.cache never advertised. |
| CAP-08 | 9 `CAP-08_*_fin_*` cases | Invalid FinCap content detected by the UP; DP FinCap is a subset. |
| CAP-09 | 12 `CAP-09_*` cases | Malformed routing/opcode/subcode/info, out-of-order and duplicate exchange messages; repeated Req.Active in Active; unsolicited PM response. |
| CAP-10 | `CAP-10_parity_after_1..5_messages`, `CAP-10_reserved_fields_ignored` | Parity error at every exchange step. |
| CAP-11 | 6 `CAP-11_*` cases | Per-message and total deadlines; matching Stall refreshes, unrelated Stall does not; separate Active-entry deadline. |
| CAP-12 | `CAP-12_credit_*` | Sideband credit pause and exhaustion. |
| CAP-13 | 14 `CAP-13_*reset_after_N_messages` | Common reset and PHY reset after every message count. |
| CAP-14 | `CAP-14_change_after_commit_then_L2_reset` | Profile change takes effect only after L2/Reset renegotiation. |
| CAP-15 | `CAP-15_on_wire_advertisement_used` | Resolution uses the advertisement as received. |
| CAP-16 | `CAP-16_Format5_6_peer_resolves_Format4`, `CAP-16_68B_only_peer_resolves_Format2` | Previously blocked; see below. |
| LSM-01 | 2 cases | Readiness hierarchy; cachemem waits for CXL.io. |
| LSM-02, LSM-03 | 8 cases | Adapter- and PHY-initiated Retrain from A and B, drained and under traffic; all work preserved. |
| LSM-04 | 8 `LSM-04_PHY_loss_{TX,RX}_beat_0..3` | Abrupt loss at each beat; uncertain work bounded. |
| LSM-05, LSM-06 | 8 cases | LinkReset idle/traffic/partial FDI flit and Disabled hold/exit from each side; exact flush accounting. |
| LSM-07 | 5 cases | LinkError from protocol, remote, in negotiation, L1, Retrain. |
| LSM-08 | 5 cases | Concurrent LinkReset/Disabled/LinkError/Retrain/PM requests. |
| LSM-09 | 7 cases | `rx_active_sts` held low per protocol and endpoint; LinkReset request dropped or delayed; contradicting response. |
| LSM-10 | 2 cases | No stale capability or Active-entry message across PHY reset. |
| LSM-11, LSM-12 | 7 cases | L1 wake from A, B, both; L2 and Reset exit; vLSM PMNAK with DP traffic; PM aborted by new work; Adapter PMNAK. |
| LSM-13 | `LSM-13_repeated_transitions` | 10 iterations each of Retrain, LinkReset, and PM per initiator (A, B) and of Disabled per initiator. |
| LSM-14 | 4 `LSM-14_crc_error_*` | CRC error per direction and protocol, then recovery. |
| LSM-15 | 2 cases | Slow clock acknowledgment at startup; wake withheld in L1. |
| ARB-01, ARB-02 | 4 cases | 256 flits single protocol each direction. |
| ARB-03, ARB-04 | 8 weight cases | Grant sequence replayed against an independent WRR model; per-protocol wait bound checked. |
| ARB-05 | 2 cases | Sparse protocol against saturated other. |
| ARB-06 | 8 cases | RDI stall at each beat of each protocol; ownership held. |
| ARB-07 | 8 cases | RX routing for io/cachemem/NOP/ALMP; unnegotiated, Stack 1, and illegal ALMPs rejected. |
| ARB-08 | 3 cases | One vLSM held below Active or in L1 while the other runs. |
| ARB-09 | `ARB-09_saturated_random_stalls` | 512 flits per stream, randomized RDI stalls. |
| ARB-10 | `ARB-10_ALMP_bypasses_full_data_queue` | ALMP progress with full data queues. |
| ARB-11 | 8 `ARB-11_linkerror_{io,cm}_beat_0..3` | Destructive transition during a granted flit; no prefix/suffix splice. |
| ALMP-01 | `ALMP-01_generated_encodings` | All generated ALMPs match the fixture decoder. |
| ALMP-02, -03 | 2 cases | Initial exchange; delayed protocol and responses. |
| ALMP-04 | 4 cases | ALMP stalled at each beat. |
| ALMP-05, -06 | 2 cases | ALMPs interleaved with data; simultaneous wakes. |
| ALMP-07 | 14 cases | Duplicate, misdirected, reserved, L0p, invalid state/target ALMPs. |
| ALMP-08 | 3 cases | L1 and L2 accept sequences; PMNAK gates then resumes. |
| ALMP-09 | 2 cases | Corrupted first ALMP (CRC, no retry) and recovery; stopped PM status times out. |
| ALMP-10 | 3 cases | Retrain during exchange; LinkReset discards pending exchange; reset with ALMP in flight. |
| ALMP-11 | `ALMP-11_wake_under_saturation` | cachemem wake completed in 28 cycles under saturated CXL.io. |
| ALMP-12 | 2 cases | ALMP-shaped bytes in CXL.io payload and sideband are not interpreted as ALMPs. |
| F68-01..12 | 95 cases in each 68B seed | See [68B flit mode](#68b-flit-mode-format-2). |
| E2E-01..08 | 8 cases in each link seed | See below. |

Arbitration fairness (ARB-04, both protocols eligible, grants over 96-flit
windows): weights 1:1 → 96/95, max wait 1/1; 2:1 → 96/47, max wait 1/2;
1:3 → 32/96; 4:4 → 96/92, max wait 4/4; 0:0 (treated as 1:1) → 96/95;
15:1 → 96/6, cachemem max wait 15 flits; 0:5 → 20/96; 7:2 → 96/26. Every wait
was within `weight[other]`.

## End-to-end scenarios

| Case | Seed 1 per-stream accepted (A→B / B→A) | Result |
| --- | --- | --- |
| E2E-01 full bring-up, both protocols | 64/64 io, 64/64 cm | All delivered in order. |
| E2E-02 asymmetric capabilities | 32/32 io, cachemem disabled | Both sides operate CXL.io only. |
| E2E-03 retrain and resume | 80/80 io, 80/80 cm | No loss or duplication; no renegotiation. |
| E2E-04 LinkReset, new profile | 40/40 io, 8/8 cm | No old flit, message, or state leak. |
| E2E-05 integrity error recovery | io 42/41, cm 41/41 | Error observed, work accounted, fresh traffic after recovery. |
| E2E-06 power states with mixed traffic | 48/48 io, 48/48 cm | Correct drain and wake ordering. |
| E2E-07 incompatible with early sources | 0 | No traffic accepted or delivered; bounded failure. |
| E2E-08 seeded mixed traffic and transitions | see next table | Counters and queues close at every drained boundary. |

| Seed | Accepted per stream (io A→B, io B→A, cm A→B, cm B→A) | Flushed | Transitions (retrain / PM / LinkReset / Disabled) |
| --- | --- | --- | --- |
| 1 | 310, 289, 317, 307 | 56 | 6 / 5 / 4 / 2 |
| 7 | 291, 295, 303, 302 | 52 | 6 / 6 / 4 / 2 |
| 42 | 266, 270, 258, 258 | 85 | 5 / 3 / 4 / 5 |
| 2026 | 293, 302, 298, 305 | 62 | 3 / 5 / 3 / 3 |

Each stream exceeds the plan's 256-flit target in every seed.

## 68B flit mode (Format 2)

| ID | Cases | What is checked |
| --- | --- | --- |
| F68-01 | 2 | Packer and unpacker alone against Python golden beats, for bursts of 1, 2, 15, 16, 17, and 40 flits, with and without stalls. Every single-bit error in a flit and all three two-bit false PDS patterns are detected. |
| F68-02 | 4 | Format 2 selected when A, B, or both lack 256B; CXL.io-only link. |
| F68-03 | 4 | One flit uses exactly the four beats of UCIe Figure 28, per direction and protocol. |
| F68-04 | 4 | 256 flits each way use exactly 275 beats (272 data + PDS and two zero beats), so there are no bubbles; both protocols; random gaps and stalls; full queues. |
| F68-05 | 1 | 3:1 weights give 30 and 10 grants in 40. |
| F68-06 | 20 | RDI stall at each beat of a 16-flit burst, including the flush beat, PDS, and zero beats, with new work arriving during the stall. |
| F68-07 | 20 | One bit flipped at each of 18 stream positions, then in the PDS padding and a zero beat; detection, peer LinkError, and recovery with traffic. |
| F68-08 | 8 | PDS with two of three bits accepted; NOP dropped; reserved bits ignored; Stack 1, malformed ALMP, and inactive protocol rejected. |
| F68-09 | 20 | LinkError at each beat of a burst; lost flits accounted; recovery. |
| F68-10 | 10 | Retrain, L1, L2, LinkReset, and Disabled; the stream is always closed first. |
| F68-11 | 1 | Format changes 68B → 256B → 68B through LinkReset, and never through Retrain. |
| F68-12 | 1 | Seeded mixed traffic and transitions, same scenario as E2E-08. |

| Seed | F68-12 accepted per stream (io A→B, io B→A, cm A→B, cm B→A) | Flushed | Transitions (retrain / PM / LinkReset / Disabled) |
| --- | --- | --- | --- |
| 1 | 312, 347, 339, 336 | 52 | 4 / 4 / 3 / 4 |
| 7 | 319, 338, 318, 339 | 85 | 1 / 4 / 5 / 7 |
| 42 | 358, 387, 362, 356 | 46 | 9 / 2 / 2 / 3 |
| 2026 | 367, 364, 359, 345 | 37 | 5 / 4 / 2 / 4 |

The wire monitor decodes the packed stream itself and compares every flit with
the reference model. It also fails if padding is nonzero, a stream is left open
while RDI can accept data, or a graceful transition cuts a stream.

**Seeded bugs.** Seven deliberate RTL bugs were tried one at a time in a scratch
copy, and the 68B suite failed on all seven: header left out of the CRC, one zero
beat instead of two, stalled PDS not held, zero-beat check removed, stall
acknowledged with an open stream, aborted flit tail not counted, and PDS
requiring all three bits.

## Accounting and assertions

At every drained boundary each endpoint/direction/protocol stream satisfies
`accepted = delivered + sender tx_flush + receiver rx_flush` exactly. After an
abrupt fault (PHY loss, CRC error without retry) the testbench additionally
allows `uncertain ≤ wire-complete − received` flits, reported as `unc` in the
logs; it never exceeded 2. Each stream sends fixture flits that are distinct
within a 256-flit window (unique CXL.mem tag/address or CXL.io requester ID and
payload), and every delivered flit is compared in order against that stream's
expected queue, so loss, duplication, reordering, and misrouting fail the
scoreboard. Streams longer than 256 flits reuse fixtures, so only a loss or
duplication of exactly 256 consecutive flits could go undetected. ALMPs and NOPs are
counted separately. Continuous checks: FDI/RDI acceptance and stability,
owner held across stalls, `trdy` only in vLSM Active at a flit boundary, exact
wire format per PID, state hierarchy (RDI ≥ Adapter ≥ vLSM), clock handshake
before leaving Reset/L1, PM entry only after both vLSMs.

## Transition coverage

Explicit transition counters (Verilator does not support functional
covergroups here). Union across suites:

- vLSM: Reset→Active, Reset→LinkReset, Reset→LinkError, Active→Active.PMNAK,
  Active.PMNAK→Active, Active→L1, Active→L2, Active→LinkReset, Active→Disabled,
  Active→LinkError, L1→Retrain, L1→LinkError, L2→Reset, Retrain→Active,
  LinkReset→Reset, LinkReset→LinkError, Disabled→Reset, LinkError→Reset.
- Adapter and RDI: the same flows plus Active→Retrain, Retrain→LinkReset,
  Retrain→LinkError, and RDI Active→Reset (PHY loss).

Exclusions: L1→L2 and L2→Active directly (L2 exits through Reset by design);
Retrain from the protocol side (vLSM Retrain is reported, not requested);
Disabled→LinkError (not exercised);
L0p and retry states (not implemented).

## CAP-16: fallback obligation

A CXL peer advertising only 68B flits now resolves to Format 2 and runs 64 flits
per stream, so this item is no longer blocked. It was tested between two copies
of this adapter, not against third-party RTL, so it is not an interoperability
result with other vendors.
`CAP-16_Format5_6_peer_resolves_Format4` passes: a peer advertising
Formats 5/6 with CXL 256B resolves to Format 4 and runs traffic.

## Changed expectations from the previous report

Adding Format 2 changed these expectations: the codec sideband check is now
`0x200086` (`ADAPTER_IMPL_MASK=0x86`), and `unsupported_adapter_mode`, E2E-07, and
`CAP-04_no_flit_format_*` remove both flit formats, because removing only 256B now
falls back to 68B. The table lists the earlier changes.

| Previous | Now | Reason |
| --- | --- | --- |
| 5 codec cases | 7 | Added CXL.io golden vectors and ALMP/NOP decode; round-trip covers all PIDs. |
| Codec sideband check, data `0x20008e` | `0x200084` | Unimplemented 68B/PCIe bits are no longer advertised (`ADAPTER_IMPL_MASK=0x84`). |
| 41 link cases | 49 | E2E-01..08 added. |
| `unsupported_header`: PID `11` raised `ERR_HEADER` | `ERR_ALMP` | PID `11` is now an ALMP; the case sends a malformed one. |
| `unsupported_CXL_mode` removed CXL.mem | Removes CXL.io | CXL.mem alone is now a legal reduced profile; missing CXL.io is the incompatible case. |
| Single-stream startup message count | Protocol-aware monitors | Startup now also includes ALMP exchanges and two interfaces. |
| `reset_after_TX_beat_3` had no abort | 1 accepted flit counted as flushed | Per-stream abort accounting is now explicit. |

## RTL issues found and fixed during verification

- `fdi_pl_protocol_flitfmt_o` followed the cleared negotiation result one clock
  before `pl_protocol_vld` dropped, so a 68B link briefly reported 256B; the
  format is now held.
- PHY forgot the protocol's NOP request across power removal, so a powered-off
  link could not restart (`PHY_not_ready`).
- ARB/MUX did not capture a NOP exit request during propagated LinkReset or
  Disabled, so the link could stay in LinkReset.
- ARB/MUX left LinkReset/Disabled before queues drained, letting stale flits
  leak into the next run; exit now waits for empty TX and RX queues.
- After LinkError recovery the ARB/MUX re-reported the cleared fault and
  re-failed the link.
- A partial FDI flit interrupted by an RDI-imposed LinkReset raised a false
  framing error; it is now discarded and counted.
- The adapter controller in Retrain asked the PHY for Active while the PHY was in
  LinkReset, so the PHY left LinkReset early; the request now holds.
- A duplicate Status.Active while Active raised `ERR_ALMP`; it is now ignored.
- The WRR turn persisted across an abort, biasing the first post-recovery grant.

## Reproduce

```bash
make test
make lint
make trace
```

Logs are written under `build/` (see the [README](README.md) for the list).

## Not claimed

These results verify the tested digital profile above. They do not claim retry
or replay support, physical 8 GT/s (or any) line rate, complete CXL
transactions or devices, valid CXL 2.0 68B payload contents, or CXL/UCIe
conformance.

## Reused source fingerprints

- `rtl/ucie_sync_fifo.v`: SHA-256 `7cfe47600543ce08522865ac0ee1118fa9db8d9d8f303fbdd9f1a9a9d650ba21`
- `rtl/ucie_crc_gen.sv`: SHA-256 `f6473fb36ec9bc89f0bfd3f8d557843abac22e5dc363144d208eca81772c96d1`
