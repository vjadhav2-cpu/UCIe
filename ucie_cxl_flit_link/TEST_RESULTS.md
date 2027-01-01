# Test results

Validation date: 2027-01-01. Simulator: Verilator 5.054, `--assert`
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
| Shared sideband unit suite | 7 cases passed. |
| PHY suite (PHY-01..17), seeds 1, 7, 42, 2026 | 691 cases passed per seed. |
| Capability suite (CAP-01..16) | 92 cases passed: 21 peer profiles accepted, 33 rejected, plus FinCap/message/timeout/reset cases. |
| State suite (LSM-01..15) | 133 cases passed. |
| Arbitration suite (ARB-01..11) | 43 cases passed. |
| ALMP suite (ALMP-01..12) | 39 cases passed. |
| Link suite, seeds 1, 7, 42, 2026 | 49 cases passed per seed (41 original + E2E-01..08). |
| 68B suite (F68-01..12), seeds 1, 7, 42, 2026 | 95 cases passed per seed. |
| RDI suite (RDI-01..27), seeds 1, 7, 42, 2026 | 134 cases passed per seed. |
| RTL lint | Passed without warnings. |
| Waveform run (`make trace`, link seed 1) | 49 cases passed; `build/cxl_flit_link.vcd` generated. |
| Reused FIFO and CRC generator | Byte-for-byte identical to the original repository files. |

`make test` completed with exit status 0 with **4,197
passing case executions** (7 + 7 + 92 + 133 + 43 + 39 + 4 × 691 + 4 × 49 + 4 × 95 + 4 × 134). No assertion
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
| LSM-08 | 53 cases | Concurrent LinkReset/Disabled/LinkError/Retrain/PM requests. 48 of them are sweeps, see [below](#linkreset-and-disabled-at-every-clock). |
| LSM-09 | 7 cases | `rx_active_sts` held low per protocol and endpoint; LinkReset request dropped or delayed; contradicting response. |
| LSM-10 | 2 cases | No stale capability or Active-entry message across PHY reset. |
| LSM-11, LSM-12 | 33 cases | L1 wake from A, B, both; L2 and Reset exit; CXL.io in L2 and back while cachemem keeps running; 24 wake sweeps, see [below](#wake-from-l1-and-l2-at-every-clock); vLSM PMNAK with DP traffic; PM aborted by new work; Adapter PMNAK. |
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
| ALMP-07 | 15 cases | Duplicate, misdirected, reserved, L0p, invalid state/target ALMPs; a PM request before the DP's Status{Active}. |
| ALMP-08 | 7 cases | L1 and L2 accept sequences; PMNAK gates then resumes; PMNAK from a DP vLSM that is not Active yet, per vLSM and format. |
| ALMP-09 | 2 cases | Corrupted first ALMP (CRC, no retry) and recovery; stopped PM status times out. |
| ALMP-10 | 3 cases | Retrain during exchange; LinkReset discards pending exchange; reset with ALMP in flight. |
| ALMP-11 | `ALMP-11_wake_under_saturation` | cachemem wake completed in 28 cycles under saturated CXL.io. |
| ALMP-12 | 2 cases | ALMP-shaped bytes in CXL.io payload and sideband are not interpreted as ALMPs. |
| F68-01..12 | 95 cases in each 68B seed | See [68B flit mode](#68b-flit-mode-format-2). |
| PHY-01..17 | 691 cases in each PHY seed | See [PHY messages](#phy-messages). |
| RDI-01..27 | 134 cases in each RDI seed | See [RDI handshakes](#rdi-handshakes). |
| E2E-01..08 | 8 cases in each link seed | See below. |

Arbitration fairness (ARB-04, both protocols eligible, grants over 96-flit
windows): weights 1:1 → 96/95, max wait 1/1; 2:1 → 96/47, max wait 1/2;
1:3 → 32/96; 4:4 → 96/92, max wait 4/4; 0:0 (treated as 1:1) → 96/95;
15:1 → 96/6, cachemem max wait 15 flits; 0:5 → 20/96; 7:2 → 96/26. Every wait
was within `weight[other]`.

### LinkReset and Disabled at every clock

Each `LSM-08_*_sweep_*` case runs 140 timings, each from a fresh start, for one format
and one requester. Every timing must reach the requested state (Disabled when the two
cross) on both sides without an error, then bring the link up again and pass traffic.

| Cases | Requests | Timing |
| --- | --- | --- |
| 24 | LinkReset, Disabled, or LinkReset crossing the peer's Disabled | 0 to 69 clocks after a Retrain request, or after a wake from L1, at either endpoint. |
| 16 | LinkReset or Disabled | 40 to 109 clocks after a wake from L1, with A's adapter messages held for 12 clocks from then on, or B's for 30. |
| 8 | LinkReset or Disabled | 0 to 139 clocks after reset. |

### Wake from L1 and L2 at every clock

Each `LSM-11_wake_sweep_*` case runs 140 timings, each from a fresh start, for one
format: both ends ask for PM, and 0 to 139 clocks later one of them asks for Active
again. The wake so falls before, during, and after PM entry of each vLSM, the Adapter,
and RDI. Every timing must return to Active without an error and pass traffic.

| Cases | PM request | Wake |
| --- | --- | --- |
| 20 | Both vLSMs L2, CXL.io L2, cachemem L2, CXL.io L2 with cachemem L1, or both L1 | From either endpoint. |
| 4 | Both vLSMs L2 or both L1 | From the DP, with `lp_rx_active_sts` 30 clocks late and the UP asking for Active only 250 clocks later. |

The link harness also checks in every suite that a vLSM enters Active only with its
receiver handshake complete. Its check that the Adapter enters PM only above vLSMs in PM
now allows a vLSM that has just woken, as the agreed entry cannot be taken back.

## End-to-end scenarios

| Case | Seed 1 per-stream accepted (A→B / B→A) | Result |
| --- | --- | --- |
| E2E-01 full bring-up, both protocols | 64/64 io, 64/64 cm | All delivered in order. |
| E2E-02 asymmetric capabilities | 32/32 io, cachemem disabled | Both sides operate CXL.io only. |
| E2E-03 retrain and resume | 80/80 io, 80/80 cm | No loss or duplication; no renegotiation. |
| E2E-04 LinkReset, new profile | 40/40 io, 8/8 cm | No old flit, message, or state leak. |
| E2E-05 integrity error recovery | io 42/41, cm 42/41 | Error observed, work accounted, fresh traffic after recovery. |
| E2E-06 power states with mixed traffic | 48/48 io, 48/48 cm | Correct drain and wake ordering. |
| E2E-07 incompatible with early sources | 0 | No traffic accepted or delivered; bounded failure. |
| E2E-08 seeded mixed traffic and transitions | see next table | Counters and queues close at every drained boundary. |

| Seed | Accepted per stream (io A→B, io B→A, cm A→B, cm B→A) | Flushed | Transitions (retrain / PM / LinkReset / Disabled) |
| --- | --- | --- | --- |
| 1 | 284, 284, 280, 285 | 79 | 1 / 7 / 6 / 2 |
| 7 | 291, 296, 303, 302 | 50 | 6 / 6 / 4 / 2 |
| 42 | 273, 275, 270, 281 | 63 | 3 / 4 / 2 / 6 |
| 2026 | 321, 322, 324, 320 | 48 | 7 / 6 / 3 / 2 |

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
| 1 | 305, 328, 304, 321 | 93 | 3 / 1 / 7 / 5 |
| 7 | 345, 346, 349, 339 | 71 | 5 / 3 / 9 / 3 |
| 42 | 357, 350, 358, 353 | 43 | 7 / 3 / 5 / 3 |
| 2026 | 387, 373, 376, 357 | 30 | 5 / 5 / 2 / 4 |

The wire monitor decodes the packed stream itself and compares every flit with
the reference model. It also fails if padding is nonzero, a stream is left open
while RDI can accept data, or a graceful transition cuts a stream.

**Seeded bugs.** Seven deliberate RTL bugs were tried one at a time in a scratch
copy, and the 68B suite failed on all seven: header left out of the CRC, one zero
beat instead of two, stalled PDS not held, zero-beat check removed, stall
acknowledged with an open stream, aborted flit tail not counted, and PDS
requiring all three bits.

## RDI handshakes

| ID | Cases | What is checked |
| --- | --- | --- |
| RDI-01 | 1 | Bring-up order: clock acknowledge, presence, wake acknowledge, Active request, Active. |
| RDI-02 | 2 | No Active request while `pl_wake_ack` is withheld at A or B. |
| RDI-03 | 3 | No presence, wake, or request until both chiplets are up; presence lost just before Active returns the request to NOP and recovers. |
| RDI-04 | 4 | L1 and L2 exit from each side: no exit while wake is withheld; the sleeping peer is clocked by its own PHY. |
| RDI-05 | 4 | LinkError in L1 and in Reset, with and without a peer: PHY and sideband unused until wake completes; presence drops; recovery. |
| RDI-06 | 6 | LinkReset and Disabled requested from L1, including an immediate exit while the peer is slow to wake. |
| RDI-07 | 3 | Peer power lost in L1: unnoticed while asleep, found at the next wake-up or when the peer's PHY returns; error cleared while one PHY is still off causes no request until it returns. |
| RDI-08 | 2 | Seeded traffic and transitions with random wake and clock acknowledge delays, in 256B and 68B modes. |
| RDI-09 | 12 | Every legal speed up to 8 GT/s with every width: reported values, and 48 consecutive beats at exactly the expected rate. |
| RDI-10 | 2 | Unequal PHYs: both sides report and use the lower speed and width. |
| RDI-11 | 2 | Width lowered by Retrain under traffic, not raised by a second Retrain, restored through LinkReset; 256B and 68B. |
| RDI-12 | 5 | 12–32 GT/s refused before negotiation, with recovery at 8 GT/s; a 32 GT/s PHY with an 8 GT/s peer is accepted. |
| RDI-13 | 4 | Reserved speed and width codes raise `ERR_PHY`, then recovery. |
| RDI-14 | 2 | Seeded traffic and transitions at x32 and 4 GT/s, in 256B and 68B. |
| RDI-15 | 4 | LinkError from each side in both formats: exactly one request and one response, sent by the PHYs and not the adapters. |
| RDI-16 | 5 | Both sides fail 0 to 4 clocks apart: every request is answered. |
| RDI-17 | 7 | Remote LinkError request in each RDI state; in gated states nothing happens until `lp_clk_ack`. |
| RDI-18 | 4 | An adapter message for a sleeping adapter waits in the PHY until `lp_clk_ack`, and requests the clock by itself. |
| RDI-19 | 7 | Unknown, misaddressed, and corrupted messages are refused with the right cause; a late response is ignored. |
| RDI-20 | 2 | A LinkError request passes a full adapter queue. |
| RDI-21 | 2 | Sideband stopped during LinkError: no stale message after recovery. |
| RDI-22 | 2 | Exact PHY messages for bring-up, Retrain, L1, L2, and Disabled with the real adapters, in both formats. |
| RDI-23 | 6 | Refused L1 and L2 requests at either side: Active.PMNAK, Active, retry after the minimum time, then PM; or wake without reaching PM. |
| RDI-24 | 14 | LinkReset, Disabled, or new work, local or from the peer, while a PM request is open: the request does not change until PM is reached. LinkReset and Disabled from the peer while still in Reset. |
| RDI-25 | 12 | A PHY-initiated Retrain at each of 12 offsets from PM entry. |
| RDI-26 | 3 | A lost request ends in LinkError and recovers; seeded traffic and transitions with random PHY message delays, in both formats. |
| RDI-27 | 14 | A PHY restart of 1 to 16 clocks in Active under traffic; each of the ten bring-up training messages lost, which the adapters do not notice. |

Rule checkers in `tb/link_harness.svh` run in every link-level suite: request and
acknowledge ordering and the one-clock bubble, exits from Reset/L1/L2 only with the
clock handshake, Active requested in Reset only after presence, wake, and NOP,
presence held while the link is up, and no sideband transmission without wake
or delivery without the clock handshake. A routing scoreboard follows every
received sideband packet to the PHY or adapter, in order.
They also check reported speed and width and minimum beat spacing on every link.

## PHY messages

`tb/tb_phy.sv` connects two PHY models through their sidebands, routers, and
mainband channels, and replaces the adapters with scripted ones that can ask for
conflicting states. Except in the error cases, every test checks that each request is answered once, that a
side never has two open requests, that Active is left only after a stall, and that
no beat is lost or arrives at a side that is not in Active.

| ID | Cases | What is checked |
| --- | --- | --- |
| PHY-01..02 | 3 | Exact training and bring-up messages; no answer to Req.Active before the local adapter asks. |
| PHY-03 | 6 | Retrain, LinkReset, and Disabled from each side: exact messages. |
| PHY-04 | 4 | L1 and L2 entry with both sides, wake from each side. |
| PHY-05 | 5 | PMNAK after the 1 µs window; a second request just inside it is accepted. |
| PHY-06 | 234 | Every pair of requests, 0 to 9 clocks apart, ends in the higher state on both sides; both sides going down with Active requests open; a slow adapter clock after the answer is queued. |
| PHY-07 | 6 | No answer ends in LinkError at the time limit; Stall responses extend it. |
| PHY-08 | 12 | Impossible, repeated, mismatched, and unsolicited messages. |
| PHY-09 | 40 | Seeded random targets, adapter delays, sideband pauses, and PHY retrains. |
| PHY-10 | 55 | One side powers up 1 to 79 clocks late, or after several training timeouts. |
| PHY-11 | 178 | A short power loss at either side at each of the first 89 clocks. Recovery took at most 135 clocks, so it never needed the 400-clock timeout. |
| PHY-12 | 14 | The partner dies in Active, Retrain, trained Reset, and L1, or restarts in L1, L2, and trained Reset. |
| PHY-13 | 40 | Random unequal speeds and widths: both sides use the lower ones. |
| PHY-14 | 13 | Degrade on Retrain and L1 exit: exact messages, one speed step per pass, crossing results, no rise before Reset. |
| PHY-15 | 28 | Each training message lost once: training starts over in bring-up, LinkError in Retrain. |
| PHY-16 | 13 | Wrong, repeated, late, and Stall training messages; TRAINERROR handshake. |
| PHY-17 | 40 | Seeded power losses, lost training messages, changing lane quality, and sideband pauses: the link always comes up again. |

37 bugs were planted in the training logic, one at a time. 32 were caught, three of
them only after checks were added for the minimum Reset time, the clock being off
while asleep, and the recovery time. The other five change nothing the tests could
show: two masks for a partner that has already left on agreement, the latch for an
early retrain request, the fixed priority between training and RDI messages, and the
rule that width never rises within a Retrain. No legal message order was found that needs them; they are
kept as safeguards.

## Accounting and assertions

At every drained boundary each endpoint/direction/protocol stream satisfies
`accepted = delivered + sender tx_flush + receiver rx_flush` exactly. After an
abrupt fault (PHY loss, CRC error without retry) the testbench additionally
allows `uncertain ≤ wire-complete − received` flits, reported as `unc` in the
logs. A case total never exceeded 5 with 256B flits, where a side keeps sending until it
notices the stopped clock, and 9 with the smaller 68B flits. Each stream sends fixture flits that are distinct
within a 256-flit window (unique CXL.mem tag/address or CXL.io requester ID and
payload), and every delivered flit is compared in order against that stream's
expected queue, so loss, duplication, reordering, and misrouting fail the
scoreboard. Streams longer than 256 flits reuse fixtures, so only a loss or
duplication of exactly 256 consecutive flits could go undetected. ALMPs and NOPs are
counted separately. Continuous checks: FDI/RDI acceptance and stability,
owner held across stalls, `trdy` only in vLSM Active at a flit boundary, exact
wire format per PID, state hierarchy (RDI ≥ Adapter ≥ vLSM), clock handshake
before leaving Reset/L1, PM entry only after both vLSMs.

The slow-link cases exposed three over-strict checks, corrected without relaxing
the rule behind each: the RDI owner is now checked only while a flit is presented
(with a new check that no flit merges into a stalled 68B filler beat); the vLSM
state is checked when a flit is granted, not when it finally leaves; and flush
accounting waits for RDI, not only the adapter, to enter LinkReset or Disabled.

## Transition coverage

Explicit transition counters (Verilator does not support functional
covergroups here). Union across suites:

- vLSM: Reset→Active, Reset→LinkReset, Reset→LinkError, Active→Active.PMNAK,
  Active.PMNAK→Active, Active→L1, Active→L2, Active→LinkReset, Active→Disabled,
  Active→LinkError, L1→Retrain, L1→LinkError, L2→Reset, Retrain→Active,
  LinkReset→Reset, LinkReset→LinkError, Disabled→Reset, LinkError→Reset,
  Disabled→LinkError.
- Adapter and RDI: the same flows plus Active→Retrain, Retrain→LinkReset,
  Retrain→LinkError, and RDI Active→Reset (PHY loss).

Exclusions: L1→L2 and L2→Active directly (L2 exits through Reset by design);
Retrain from the protocol side (vLSM Retrain is reported, not requested);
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
falls back to 68B. RDI handshakes lengthen bring-up, so two
link cases now wait for RDI Active instead of 16 clocks. LinkError messages now come
from the PHY, so in `PHY_loss_is_sticky` a PHY without power no longer announces
the error: the other side must detect the loss itself and reports `ERR_PHY` (10)
instead of `ERR_REMOTE` (8). Training over the sideband has these effects: a peer that
dies in L1 is found at the next wake-up, not at once (RDI-07); Req.Active out of L2 is
only a wake-up and is sent again after training (RDI-22); presence falls
`LOSS_CYCLES` after a partner's power loss in Reset (RDI-03); and the forged LinkError
request in L1 is followed by a real one, as the other side could not notice (RDI-17). The table lists the earlier changes.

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

Found by requesting LinkReset and Disabled at every clock:

- The adapter controller forgot a LinkReset or Disabled request it had already sent
  if RDI entered Retrain before the response, so the response raised
  `ERR_SB_PROTOCOL` and a clean link ended in LinkError. It now enters the state.
- A LinkReset or Disabled request sent in the clock in which RDI returned to Active was
  overwritten by that state change, with the same result. RDI leaving a PM state for
  Retrain had the same pattern; it was reordered as a precaution, as no test failed on it.
- A controller in LinkReset did not follow RDI into a Disabled requested by the peer,
  so the link could stay down.
- After its Status{Active} the DP treated the UP's PM request as `ERR_ALMP` if its own
  vLSM was not Active yet, which happens when its protocol layer asks for LinkReset or
  Disabled in between. It now answers PMNAK.
- A LinkReset or Disabled request during the first Active entry stopped the adapter from
  requesting Active, so its peer ended in `ERR_TIMEOUT`. It now completes the entry and
  goes down from Active.
- The DP rejected a PM request that arrived right behind the UP's Active response, before
  its own last step to Active, with `ERR_SB_PROTOCOL`. It now answers it once Active.

Found by waking the link at every clock of a PM entry:

- A vLSM in L2 below which the Adapter stayed Active, because the other vLSM was still
  Active or the wake came just before the Adapter followed, could not return to Active.
  A peer's wake request there was an `ERR_ALMP`. The vLSM now leaves L2 through Reset on
  its own and repeats the ALMP handshake, while the other vLSM keeps running.
- The UP answered a wake request that arrived while it was still closing its receiver for
  PM, and could later enter Active without opening the receiver again. It now finishes the
  PM entry first and then wakes.

Found by the PHY and RDI suites while RDI state changes moved to real messages:

- The responder released the stall between queuing its answer and sending it.
- An answer sent and an answer received in one clock lost one of the two results.
- A PHY still in Reset treated a peer that was already Active as gone, so it turned
  Active late and missed the first beats.
- A PHY could drop `pl_clk_req` while its answer waited to be sent; with a slow
  adapter clock it then left L1 too late and reported its peer as lost.
- An Active answer could still leave after both sides had agreed to go down.
- A stopped sideband kept a PHY in LinkError; leaving it no longer needs the sideband.
- Two adapters with equal retry times could refuse each other's PM requests forever.

Earlier:

- After an error was cleared with the PHY already in Reset, the adapter could
  request Active for one clock without checking presence; it now sends NOP.
- The PHY model could leave LinkReset before a peer still waking from L1 had
  followed, which the peer could mistake for a lost link; it now waits.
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
