# CXL flit adapter simulation

This self-contained milestone connects two modeled chiplets through UCIe 1.0
adapters that carry CXL traffic in Standard 256-byte Format 4, or in 68-byte
Format 2 when the peer does not support 256B flits. Each endpoint has
separate CXL.io and CXL.cachemem protocol interfaces, a CXL ARB/MUX with one
virtual link state machine (vLSM) per interface, ARB/MUX Link Management Packets
(ALMPs), sideband capability negotiation, and an Adapter link state machine with
Retrain, LinkReset, Disabled, LinkError, L1, and L2 flows.

The simulation implements a declared digital subset. It does not implement a
CXL device, memory execution, cache coherence, retry for 256B flits, an electrical PHY,
or every UCIe/CXL option. The [boundaries](#implemented-boundaries) section
lists what is and is not claimed.

## Build and run

Requirements: Verilator with SystemVerilog timing/assertion support, a C++
compiler, GNU Make, and Python 3 (standard library only). The regression was
run with Verilator 5.055 devel.

```bash
make -C ucie_cxl_flit_link test    # fixtures + all suites
make -C ucie_cxl_flit_link lint
make -C ucie_cxl_flit_link trace   # build/cxl_flit_link.vcd, link suite seed 1
```

`make test` checks the saved fixtures and then runs every suite. Any failure,
assertion, or watchdog timeout gives a nonzero exit status.

| Target | Suite | Log |
| --- | --- | --- |
| `fixtures` | Regenerate fixtures in memory and compare with `tb/fixtures/` | console |
| `test-codec` | Format 4 codec and CRC unit suite | `build/codec.log` |
| `test-sideband` | Shared sideband link and receive router unit suite | `build/sideband.log` |
| `test-phy` | PHY-01..17 training and RDI message rules between two PHYs with scripted adapters, per seed | `build/phy_seed_<seed>.log` |
| `test-capability` | CAP-01..16 capability negotiation | `build/capability.log` |
| `test-state` | LSM-01..15 Adapter/RDI/vLSM states and recovery | `build/state.log` |
| `test-arbmux` | ARB-01..11 arbitration and demultiplexing | `build/arbmux.log` |
| `test-almp` | ALMP-01..12 ALMP generation, reception, and vLSM handling | `build/almp.log` |
| `test-link` | Original 41 link cases plus E2E-01..08, per seed | `build/link_seed_<seed>.log` |
| `test-flit68` | F68-01..12 68B flit mode (Format 2), per seed | `build/flit68_seed_<seed>.log` |
| `test-retry68` | RT-01..14 68B flit retry with damaged beats, per seed | `build/retry68_seed_<seed>.log` |
| `test-rdi` | RDI-01..26 clock/wake handshakes, link presence, speed and width, shared sideband, PHY messages, per seed | `build/rdi_seed_<seed>.log` |

`make test-link SEEDS=42` runs one seed (default `1 7 42 2026`). `make clean`
deletes generated build artifacts. The [test report](TEST_RESULTS.md) records
the completed validation and traceability to the
[test plan](ADAPTER_TEST_PLAN.md).

## Architecture

The [block diagrams](BLOCK_DIAGRAM.md) show every instance. Endpoint A (index 0)
is the Downstream Port (DP); endpoint B (index 1) is the Upstream Port (UP).
Each endpoint has two FDI protocol interfaces on one CXL stack (Stack 0):
protocol index 0 is CXL.io and index 1 is CXL.cachemem.

```mermaid
flowchart LR
    IO["CXL.io BFM<br/>FDI [0]"] --> D
    CM["CXL.cachemem BFM<br/>FDI [1]"] --> D
    AM["ARB/MUX<br/>vLSMs + ALMPs"] -- "ALMP bytes,<br/>eligibility" --> D
    D["Datapath<br/>per-protocol TX queues<br/>ALMP > WRR arbiter<br/>format + CRC"] --> P["PHY model<br/>RDI"]
    P --> C["Two-cycle mainband"] --> Q["Peer PHY"] --> R["Peer datapath<br/>CRC/header check<br/>PID demultiplexer"]
    R --> RI["Peer CXL.io FDI [0]"]
    R --> RC["Peer cachemem FDI [1]"]
    R -- "ALMP bytes" --> RA["Peer ARB/MUX"]
    CT["Adapter control<br/>capabilities + Adapter LSM"] -- "adapter messages" --> SB["One sideband link<br/>alternating arbiter"]
    P -- "PHY messages" --> SB --> RT["Peer router<br/>by destination"]
    RT --> PC["Peer adapter control"]
    RT --> Q
```

Both directions run simultaneously. There is no receive-ready signal on FDI or
RDI mainband; protocol BFMs drain every valid receive beat.

Defaults: common clock and active-low reset, 512-bit beats, four beats per 256B
flit (one FDI beat per 68B flit),
four-entry flit FIFOs per protocol per direction, two-clock mainband latency,
two adapter sideband slots and an eight-entry sideband receive queue. Simulation-time parameters on the top module
(`TIMEOUT_CYCLES`, `VLSM_PMNAK_CYCLES`, `VLSM_PM_TIMEOUT_CYCLES`,
`ADAPTER_PMNAK_CYCLES`, `PM_HOLDOFF_CYCLES`, `PM_RETRY_CYCLES`, `READY_CYCLES`,
`RETRAIN_CYCLES`, `LOSS_CYCLES`, `LINKERROR_CYCLES`) default to specification-like
values at 100 MHz; the testbenches override them with small values.

## Formatting and integrity

Byte zero occupies bits `[7:0]`; beat zero carries bytes 0–63. When both sides
support CXL 256B Flit Mode, every mainband flit uses Format 4 (UCIe 1.0 Section
3.2.3), described here; [Format 2](#68b-flit-mode-format-2) is described below. Byte 0 bits `[7:6]` are the
protocol identifier (PID):

| PID | Source/sink | TX treatment | RX treatment |
| --- | --- | --- | --- |
| `00` NOP | Adapter | Not generated in normal operation | Checked, counted, filtered |
| `01` CXL.io | FDI [0] | PID checked at FDI assembly; bit 4 (DLLP type) preserved | Routed to CXL.io RX queue |
| `10` cachemem | FDI [1] | PID checked at FDI assembly | Routed to cachemem RX queue |
| `11` ALMP | ARB/MUX | Built from four ALMP bytes at flit bytes 2–5 | Bytes 2–5 to the ARB/MUX, never to FDI |

| Bytes | TX | RX |
| --- | --- | --- |
| 0–1 | PID, Stack 0, no-retry header; required reserved bits zero | Validate PID/Stack; ignore reserved bits |
| 2–241 | Protocol information preserved | Protocol information preserved |
| 242–251 | Zeroed | Ignored and cleared before delivery |
| 252–253 | CRC0 over bytes 0–127, LSB first | Compared with recomputed CRC0 |
| 254–255 | CRC1 over bytes 128–241 (zero-padded to 128 bytes), LSB first | Compared with recomputed CRC1 |

TX queues store unformatted protocol flits. Formatting and CRC insertion happen
once, at the serializer, for whichever source owns the RDI (one codec instance
per endpoint). RX checks the complete candidate before delivery or ALMP effect;
a corrupt flit is never delivered. Stack 1, an unknown PID, or a flit for a
protocol whose vLSM receiver is not open raises an error.

## 68B flit mode (Format 2)

Used when both sides support 68B flits but CXL 256B Flit Mode is not common
(UCIe 1.0 Section 3.2.2). Queues, the arbiter, ALMP handling, link states, and
routing are shared with Format 4; only framing differs.

| Wire bytes | Content |
| --- | --- |
| 0–1 | Flit Header: PID in byte 0 bits `[7:6]`, Stack 0, no-retry layout (Table 11), or with sequence number (Table 12) when [Retry](#68b-flit-retry) is on |
| 2–65 | 64 bytes from the Protocol Layer, one FDI beat, passed through unchanged |
| 66–67 | CRC over bytes 0–65, zero-extended to 128 bytes, LSB first |

- **Packing.** Flits are sent back to back as one byte stream, so each flit
  starts four bytes later in the RDI beat than the previous one. Sixteen flits
  take 17 beats.
- **Pause of Data Stream (PDS).** When no flit is ready, the transmitter
  immediately sends a PDS header (`0x10 0xC0`), zero padding to the end of the
  beat, and two all-zero beats. The next flit starts at byte 0. Retrain, PM,
  LinkReset, and Disabled wait for the stream to be closed.
- **PDS detection.** A header with any two of byte 0 bit 4, byte 1 bit 7, and
  byte 1 bit 6 set is a PDS. The specification's fourth condition needs a
  sequence number and is used only with Retry.
- **False PDS.** Without retry, a flit header corrupted into a PDS would lose data
  silently. The receiver therefore requires the padding and both zero beats to
  be zero and raises `ERR_FRAME` otherwise. This check is an addition to the
  specification.
- **ALMPs** use the 256B-mode encoding truncated to 64 bytes (Section 3.5). The
  four ALMP bytes directly follow the header, at wire bytes 2–5 as in Format 4.
  The specification does not draw this layout; confirm it with any third-party peer.

The protocol layer reads the flit size from `fdi_pl_protocol_flitfmt_o`. In this
mode it supplies no header byte, so the PID comes from the FDI interface used.

## 68B flit retry

With Retry, a damaged flit is sent again instead of ending in LinkError (UCIe 1.0
Sections 3.2.2 and 3.7). It exists for 68B flits only, at up to 8 GT/s.

**Turning it on.** Set bit 5 (Retry) and bit 1 (68B) of `adapter_caps_i` and leave
bit 2 (256B) clear, e.g. `0xA2`, on both endpoints. `retry_on_o` shows the result.
An endpoint that also offers 256B does not advertise Retry. If only one side offers
it, the link runs without Retry, as before.

**Sender** ([ucie_flit68_retry.sv](rtl/ucie_flit68_retry.sv))

- Every payload flit (CXL.io, cachemem, ALMP) gets a sequence number, 1 to 255 and
  then 1 again, and is kept in a replay buffer (`RETRY_DEPTH`, 32) until it is Acked.
  New flits wait while the buffer is full.
- A Nak, or `REPLAY_TIMEOUT_BEATS` (255) beat times without Ack progress, sends every
  unacknowledged flit again, oldest first.
- Headers alternate: a flit after an Ack/Nak header carries its own ("explicit")
  number. If no payload flit can carry a waiting Ack or Nak, a NOP flit (PID 00) does.

**Receiver**

- Only the next flit in order is passed on. Damage or a gap schedules one Nak;
  duplicates are dropped and Acked again.
- The Nak is repeated, at most three times, if no flit arrives in order within a
  quarter of the replay timeout, because the Nak itself can be lost.

**Finding the alignment again.** 68B flits start four bytes later in each beat, so
after damage the receiver no longer knows where a flit starts. Every byte stream
therefore starts at byte 0 with an explicit number. The receiver holds each beat that
begins like such a flit and accepts it if the CRC over it and the next beat is good.

For a replay the specification lets the sender cut its stream at any beat ("implicit
PDS"). The receiver supports that, but this sender finishes the current flit and
closes the stream with a PDS first. A receiver that is still aligned would otherwise
check the cut flit joined to the new beat, and a 16-bit CRC accepts such a mix once
in 65,536 times. That was seen in simulation; closing the stream costs a few beats.

**When retry does not help.** `MAX_REPLAYS` (4) replays without progress request a
Retrain; afterwards everything unacknowledged is sent again. `RETRY_TIMEOUT_CYCLES`
(8 ms) without any Ack or Nak ends in LinkError with `ERR_TIMEOUT`. PM entry waits
until every flit is Acked. LinkReset, Disabled, and LinkError empty the replay buffer.

`replay_count_o`, `nak_count_o`, `rx_bad_count_o`, `rx_duplicate_count_o`, and
`retry_unacked_o` report the activity.

**Choices where UCIe 1.0 refers to PCIe 6.0 or is silent.** These need checking
against a third-party peer:

- NOP flits use no sequence number and are not replayed.
- One explicit flit starts a replay; PCIe's count of consecutive explicit flits and
  its Sequence Number Handshake Phase are not implemented.
- Timeouts count beat times or clocks, not transmitted flits. The Nak repeat is ours.
- The receiver realigns on any explicit flit or an all-zero NOP flit, not only on the
  expected sequence number.

## FDI and RDI interfaces

Top-level FDI arrays are `[endpoint][protocol]`.

| Port group | Meaning |
| --- | --- |
| `fdi_lp_data_i`, `fdi_lp_valid_i`, `fdi_lp_irdy_i`, `fdi_pl_trdy_o` | TX beat; transfers when valid, irdy, and trdy are all high at the clock edge. |
| `fdi_pl_data_o`, `fdi_pl_valid_o` | RX beat; always consumed. |
| `fdi_lp_state_req_i`, `fdi_pl_state_sts_o` | Requested and current vLSM state (NOP/Reset, Active, Active.PMNAK, L1, L2, LinkReset, Retrain, Disabled, LinkError). |
| `fdi_pl_rx_active_req_o`, `fdi_lp_rx_active_sts_i` | Receiver-enable handshake before Active. |
| `fdi_pl_stallreq_o`, `fdi_lp_stallack_i` | Drain handshake before PM entry; the BFM acknowledges at a flit boundary. |
| `fdi_lp_wake_req_i`, `fdi_pl_wake_ack_o` | Wake from Reset/L1. |
| `fdi_pl_clk_req_o`, `fdi_lp_clk_ack_i` | Clock handshake; leaving Reset or L1 and asserting `rx_active_req` in Reset require it. |
| `fdi_pl_inband_pres_o`, `fdi_pl_protocol_vld_o` | Negotiation completed; this protocol was negotiated. |
| `fdi_pl_protocol_flitfmt_o` | Negotiated format while `protocol_vld` is high: 2 = 68B, 4 = 256B. |
| `fdi_pl_speedmode_o`, `fdi_pl_lnk_cfg_o` | Trained speed and width, forwarded from RDI; held during L1/L2, 0 in Reset. |
| `fdi_lp_linkerror_i` | Protocol-directed LinkError. |

`trdy` for a new flit requires the interface's vLSM Active, no stall request,
no destructive transition in progress, and queue space. Once a flit starts, the
source must hold valid/irdy and stable data until all four beats are accepted;
a source bubble mid-flit is a framing error. The common clock never stops; the
clock/wake handshakes are modeled as protocol handshakes only.

The adapter–PHY RDI carries data/valid/irdy/trdy for TX, data/valid for RX,
state request/status, stall, and these UCIe 1.0 Section 8.1.3/8.1.6 handshakes:

| RDI signals | Behavior |
| --- | --- |
| `pl_inband_pres` | Rises when training is complete; falls in Reset, LinkError, and on power removal. The adapter requests Active only while it is high. |
| `lp_wake_req` / `pl_wake_ack` | Used in Reset, L1, L2, LinkReset, and Disabled: held until the RDI status matches the request, for LinkError, and for sideband transmission. The PHY model ignores adapter requests in these states without it. The adapter always waits for the acknowledgment, which is stricter than required for state requests. |
| `pl_clk_req` / `lp_clk_ack` | The PHY completes it before raising presence and before leaving Reset, L1, L2, LinkReset, or Disabled, and before giving the adapter a sideband message in one of these states. LinkError directed by the adapter and power removal are exceptions. |

Both are four-phase handshakes with at least one clock between request and
acknowledgment. Clocks are never actually stopped. The clock handshake is not repeated for
sideband messages in Active, Retrain, or LinkError, where neither side may be
clock gated.

**PHY messages.** The two PHYs agree every RDI state change with
`LinkMgmt.RDI.Req/Rsp.*` sideband messages:

| Change | Messages |
| --- | --- |
| Reset or Retrain → Active | Each PHY sends Req.Active after its adapter asked for Active, and answers the peer's request only then, with training complete. Both answers are needed. |
| Active → Retrain, LinkReset, Disabled | Stall the adapter, drain, then one request and one response. The responder also stalls and drains before it answers. |
| Active → L1, L2 | A request and a response in both directions. If the local adapter stays Active for 1 µs the answer is PMNAK; the requester shows Active.PMNAK until its adapter requests Active. |
| L1 → Retrain, L2 → Reset | Req.Active wakes the peer, which goes through its `pl_clk_req` handshake first. After L2 the link trains again, so both sides then ask for Active anew. |
| Any → LinkError | One request; the peer follows and responds. |

A PHY has at most one request open, apart from LinkError. When requests cross,
both are answered and both sides take the higher state: Disabled, LinkReset,
Retrain, then PM. No answer within 8 ms gives LinkError; only the Active exchange
out of Reset may wait longer, for a slow adapter. An impossible or unsupported
message gives LinkError; an unsolicited response is ignored.

A PM request by the adapter stays until the RDI shows PM, Active.PMNAK, Retrain,
or LinkError; new work and the peer's LinkReset or Disabled wait until then. A
refused request is retried after at least 2 µs. The DP waits slightly longer than
the UP, because with equal times the two could refuse each other forever.

**Training.** The PHYs know each other only through sideband messages, mainband
data, and whether the partner's forwarded clock runs. `ucie_phy_ltsm` trains the
link in these steps; each message is sent by both sides and answered by both:

| Step | Messages | Result |
| --- | --- | --- |
| Find the partner | `SBINIT Out of Reset`, repeated until the partner's arrives, then once more; `SBINIT done req/resp` | Both sidebands work |
| Parameters | `MBINIT.PARAM configuration req/resp` | Lower maximum speed |
| Width | `MBTRAIN.REPAIR Apply degrade req/resp` | Lower width |
| Mainband training | none; a fixed time | — |
| Check | `MBTRAIN.LINKSPEED done`, `exit to repair`, or `exit to speed degrade` | Link up, or narrower, or one speed step lower and train again |

Retrain from Active starts with `PHYRETRAIN.retrain start req/resp` and goes on
from the mainband training step, after lowering speed or width if one side needs
it. L1 exit starts directly at that step.

| Event | Reaction |
| --- | --- |
| No answer within 8 ms, or a wrong message, during bring-up | `TRAINERROR Entry req/resp` (not during SBINIT), then training starts over. Repeated without limit; RDI stays in Reset. |
| The same during Retrain or L1 exit | LinkError |
| Partner's forwarded clock stops for `LOSS_CYCLES` in Active or Retrain | LinkError |
| The same while trained but still in Reset | Presence drops, training starts over |
| `SBINIT Out of Reset` in Active, Retrain, or L1: the partner restarted | LinkError; in L2 it is a wake-up |
| Partner dies silently in L1 or L2, where its clock is off | Nothing until the next wake-up, which then times out |

Deviations from the specification: the SBINIT clock pattern is not modeled; the
width message carries the `pl_lnk_cfg` code instead of a lane map; of the MBINIT and
MBTRAIN substates only the steps above exist; `PHYRETRAIN.retrain init` is not
sent, because `LinkMgmt.RDI.Req.Retrain` already does its job here; entering LinkError
exchanges only the RDI LinkError messages, not `TRAINERROR` as well.

**Speed and width.** The PHY reports `pl_speedmode` (0–5: 4, 8, 12, 16, 24,
32 GT/s) and `pl_lnk_cfg` (1–6: x8 to x256). They are meaningful only in Active
and Retrain; the PHY model drives a reserved code at other times. The adapter:

- Refuses a link above 8 GT/s with `ERR_MODE` before any capability message,
  because Flit Mode above 8 GT/s requires retry (Section 3.7). The limit also
  holds with 68B retry, which is tested up to 8 GT/s only. The specification
  makes the PHY responsible for not training that fast, so this is a safeguard.
- Raises `ERR_PHY` for a reserved code.
- Forwards both values on FDI.

In the PHY model `phy_speed_i` and `phy_width_i` are the best each side can do, and
training settles on the lower of the two. Retrain can only lower it; a pass through Reset is needed to raise it. `pl_trdy` is
throttled to match: one 64B beat per clock at x64 and 8 GT/s, every 2 clocks at
x32, up to every 16 clocks at x8 and 4 GT/s. This models the ratio only, not a
physical line rate.

## Capability negotiation

The DP initiates the standard-encoded sideband exchange:

```text
A → B  AdvCap.Adapter     B → A  AdvCap.Adapter     A → B  FinCap.Adapter
A → B  AdvCap.CXL         B → A  AdvCap.CXL         A → B  FinCap.CXL
```

followed by `LinkMgmt.Adapter0.Req.Active`/`Rsp.Active` in both directions.

**Advertisement contract.** `adapter_caps_i`/`cxl_caps_i` are the protocol
layer's desired capabilities. Each endpoint advertises them masked by what this
RTL implements: Adapter `0xA6` (68B Flit Mode, CXL 256B Flit Mode, Stack 0 Enable, and
Retry if 68B is the only format offered), with
the endpoint's DP/UP role bit added, and CXL `0x16` (CXL.io, CXL.mem, and
CXL 2.0 capable). Unimplemented options — PCIe flit, streaming,
Formats 5/6, Stack 1, multi-protocol, CXL.cache — are never advertised even if
requested, so they cannot be selected.

**Acceptance.** A received advertisement is rejected (`ERR_MODE`) if the role bit
is wrong, a retimer is indicated, multi-protocol is requested without both
stacks, Format 5/6 is advertised without CXL 256B, or neither Format 4
nor Format 2 operation is common. Extra one-sided capabilities are accepted and ignored. The
UP checks that FinCap is a subset of both advertisements and contains no bits
outside the implemented set; the DP derives FinCap from the advertisements as
seen on the wire.

**Resolution.** Format 4 is selected if both sides support CXL 256B Flit Mode;
otherwise Format 2 is selected if both support 68B Flit Mode. The format can
change only through a fresh negotiation, not through Retrain. CXL.io must be common; if CXL.mem is also
common, cachemem is enabled, otherwise only CXL.io runs. FinCap values appear on
`fin_adapter_o`/`fin_cxl_o`.

Sideband packets use an internal `{data[63:0], header[63:0]}` form with UCIe 1.0
Figure 103 fields; control parity covers header bits 0–61 and data parity covers
the data half (even parity). Malformed, out-of-order, or duplicate exchange
messages give `ERR_SB_PROTOCOL`. Matching capability Stall messages refresh the
per-message timer; unrelated Stalls do not, and the total exchange deadline is
never extended. Active entry has its own deadline. Timeouts count only while RDI
is Active. Each controller has two local sideband credits returned when its
local transport consumes a packet.

**Shared sideband.** Each chiplet has one sideband transmitter for two sources.
Adapter messages (`srcid` 001b, `dstid` 101b) wait in a two-entry queue and PHY
messages (010b, 110b) wait in the PHY; when both wait, they alternate. At the
receiver, `ucie_sideband_router` keeps packets with good parity and `dstid` 110b
in the PHY and queues the rest for the adapter. Packets with bad parity or a
reserved destination also go to the adapter, which refuses them, so nothing is
dropped silently. PHY messages never wait behind a sleeping adapter. The RDI
configuration bus is modeled as whole packets, not as 8/16/32-bit
`lp_cfg`/`pl_cfg` phases, and `lp_cfg_crd` is omitted because the adapter takes
each message in the clock it is offered.

## Link states and recovery

The hierarchy is RDI (PHY) → Adapter LSM (`u_ctrl`) → vLSMs (`u_arbmux`) → FDI.
Destructive states propagate down from the Adapter to both vLSMs; vLSM requests
resolve upward with priority Disabled > LinkReset > exit > PM (only when every
enabled vLSM requests PM) > Active.

| State flow | Contract |
| --- | --- |
| Startup | PHY ready, capability exchange, Adapter Active, then per-vLSM ALMP handshake (Req.Active/Status.Active each way). The UP waits for the DP's first ALMP. CXL.cachemem cannot go Active before CXL.io. |
| Retrain | Requested by `retrain_req_i` (adapter) or `phy_retrain_i` (PHY). Mainband pauses at a flit boundary; queued and in-flight work is preserved and resumes. vLSMs report Retrain and return to Active without renegotiation. |
| L1 / L2 | UP initiates per vLSM after FDI stall/drain; DP accepts or answers PMNAK after its window if it still has work. When every enabled vLSM is in PM, the adapters agree PM over sideband (Adapter PMNAK possible). Wake from L1 retrains; L2 exits through Reset and fresh negotiation. New work aborts a pending PM request. |
| LinkReset / Disabled | Requested by either side's protocol layer. Queues flush; every flushed flit is counted in `tx_flush_count_o` (sender) or `rx_flush_count_o` (receiver). Exit to Reset only after both queues are empty and the protocol requests NOP; a new negotiation follows, possibly with a different profile. Disabled holds until all protocol requests are NOP. |
| LinkError | Entered on any detected error or remote `LinkMgmt.RDI.Req.LinkError`. Traffic stops; queues flush. Exit needs `error_clear_i` and the PHY's minimum LinkError residency, then Reset and fresh negotiation. |
| PHY loss | Disabling a PHY mid-traffic is an abrupt fault: work that finished on the wire but was not received is reported as uncertain (≤ wire-complete − received), never duplicated. |

Accounting closes at every drained boundary:
`accepted = delivered + tx_flush + rx_flush (+ uncertain after an abrupt fault)`,
per endpoint, direction, and protocol. ALMPs and NOPs are counted separately
(`almp_*_count_o`, `nop_count_o`). Partial FDI assemblies discarded by a
destructive transition are counted in `tx_partial_count_o`/`rx_partial_count_o`
and are never concatenated with a later flit.

## ARB/MUX and ALMPs

**TX arbitration.** Grants happen only at flit boundaries. A pending ALMP always
wins. Otherwise eligible CXL.io and cachemem queues share the RDI by weighted
round robin: `arb_weight_i[e][p]` (4 bits, 0 treated as 1) is the number of
consecutive grants a protocol keeps while the other is also eligible. A protocol
that is eligible therefore waits at most `weight[other]` flits. When only one is
eligible it gets every grant. Once its first beat is presented, the owner stays
fixed until all four beats are accepted, including across RDI stalls.

**ALMP format.** CXL 3.0 vLSM ALMPs in flit bytes 2–5: byte 3 = `0x08`
(vLSM ALMP), byte 4 = request bit and state, byte 5 = target vLSM (1 CXL.io,
2 cachemem). Supported requests are Active, L1, and L2; statuses are Reset,
Active, PMNAK, L1, L2, and Retrain. Status ALMPs are sent before requests,
CXL.io before cachemem.

**ALMP receive rules.** `ERR_ALMP` for: unknown message type, reserved/L0p
messages, invalid target or a target that was not negotiated, request states
other than Active/L1/L2, PM requests sent to the UP, PM status without an
outstanding request, PMNAK without a request, and unsolicited status. A repeated
Req.Active is answered again; a duplicate Status.Active while Active is ignored.
A missing PM response times out.

## Errors

`error_o` is the current cause; `first_error_o` is sticky until `rst_n`.

| Code | Cause |
| --- | --- |
| 0 | None |
| 1 | CRC mismatch (without Retry) |
| 2 | Unsupported mainband header, PID, or stack; flit for a closed vLSM |
| 3 | Sideband parity |
| 4 | Unsupported or out-of-order sideband message |
| 5 | Negotiation, Active-entry, PM, or Retry timeout |
| 6 | Incompatible capability selection, or link speed above 8 GT/s |
| 7 | RX queue overflow |
| 8 | LinkError requested by the peer PHY |
| 9 | FDI mid-flit source bubble; nonzero data after a 68B PDS |
| 10 | PHY status lost, illegal RDI transition, reserved speed/width code, or unsupported PHY sideband message |
| 11 | Illegal or unexpected ALMP |
| 12 | Protocol-directed LinkError (`fdi_lp_linkerror_i`) |

The detecting adapter asserts `lp_linkerror`. Its PHY enters LinkError and sends
`LinkMgmt.RDI.Req.LinkError` once; the peer PHY enters LinkError, responds, and
its adapter sees the state on `pl_state_sts`. RDI does not carry the cause, so
code 8 comes from a separate signal standing for the PHY's "Remote LinkError
received" log bit. Messages still unsent when a PHY leaves LinkError are
discarded. Without [Retry](#68b-flit-retry), corrupted work is lost and accounted,
not replayed.

## Test controls

These top-level inputs are simulation controls, not UCIe wires:

- `adapter_caps_i`, `cxl_caps_i`: protocol layer's desired capabilities.
- `arb_weight_i`: WRR weights per endpoint and protocol.
- `retrain_req_i`, `phy_retrain_i`: adapter- or PHY-initiated Retrain.
- `error_clear_i`: leave LinkError after minimum residency.
- `phy_speed_i`, `phy_width_i`: best speed and width each PHY can train to.
- `phy_wake_hold_i`: delay `pl_wake_ack`; `adapter_clk_hold_i`: delay `lp_clk_ack`.
- `phy_enable_i`: PHY power; removing it is an abrupt link loss.
- `rdi_tx_allow_i`: legal local RDI TX stalls.
- `mainband_xor_i`, `mb_inject_valid_i`/`mb_inject_data_i`: corrupt or inject
  mainband beats after formatting.
- `sb_phy_allow_i`, `sb_phy_drop_i`: pause or drop PHY sideband messages;
  `sb_allow_i` and `sb_drop_i` act on adapter messages only.
- `sb_allow_i`, `sb_drop_i`, `sideband_xor_i`, `sb_inject_valid_i`/`sb_inject_packet_i`:
  pause, drop, corrupt, or inject sideband packets.

Observation outputs include wire taps (`wire_*`, `sb_wire_*`), per-protocol
accept/sent/received/delivered/flush/partial counters, ALMP and NOP counters,
FIFO full flags, partial-beat indices, adapter and RDI state, and sideband
credits.

## Testbench structure

`tb/link_harness.svh` is shared by the link-level suites. It provides
goal-driven per-interface protocol BFMs (bring-up, PM, wake, stall
acknowledgment, randomized response delays), RDI stall injection, monitors for
FDI acceptance and exact wire formatting, per-stream delivery scoreboards with
in-order comparison of distinct fixture flits, sideband and ALMP logs, continuous invariants (FDI ownership
and stability, `trdy` only in vLSM Active, state hierarchy, clock-handshake
ordering, PM only after vLSMs), transition coverage counters, and a watchdog that
dumps a state trace on expiry. Reference models in `tb/reference_pkg.sv`
(serial CRC, byte-level formatting, capability acceptance, sideband packet
construction) and the WRR replay in `tb_arbmux.sv` are written independently of
the RTL.

## Source map

| File | Responsibility |
| --- | --- |
| [rtl/ucie_flit_pkg.sv](rtl/ucie_flit_pkg.sv) | Sizes, states, PIDs, capability masks, sideband/ALMP encoding, error type |
| [rtl/ucie_flit_codec.sv](rtl/ucie_flit_codec.sv) | Format 4 per-PID formatting and two-CRC encode/check |
| [rtl/ucie_flit68_tx.sv](rtl/ucie_flit68_tx.sv), [rtl/ucie_flit68_rx.sv](rtl/ucie_flit68_rx.sv) | Format 2 packer and unpacker: byte shifting, CRC, PDS |
| [rtl/ucie_adapter_datapath.sv](rtl/ucie_adapter_datapath.sv) | FDI assembly, per-protocol queues, ALMP/WRR arbiter, serializer, RX demultiplexer, flush accounting |
| [rtl/ucie_flit68_retry.sv](rtl/ucie_flit68_retry.sv) | 68B retry: sequence numbers, Ack/Nak, replay buffer, timers |
| [rtl/ucie_arbmux.sv](rtl/ucie_arbmux.sv) | vLSMs, ALMP TX/RX, FDI state/handshakes, PM coordination |
| [rtl/ucie_adapter_ctrl.sv](rtl/ucie_adapter_ctrl.sv) | Capability exchange, Adapter LSM, sideband credits, timers, errors |
| [rtl/ucie_phy_model.sv](rtl/ucie_phy_model.sv) | Behavioral RDI state machine, PHY message exchange, stall, reaction to a lost link |
| [rtl/ucie_phy_ltsm.sv](rtl/ucie_phy_ltsm.sv) | Link training: partner detection, speed and width, retrain, training errors, loss detection |
| [rtl/ucie_mainband_channel.sv](rtl/ucie_mainband_channel.sv) | Fixed-delay mainband transport with forwarded-clock indication, and corruption/injection |
| [rtl/ucie_sideband_transport.sv](rtl/ucie_sideband_transport.sv) | Shared transmit link: two adapter slots, credit return, arbitration with the PHY, delayed delivery |
| [rtl/ucie_sideband_router.sv](rtl/ucie_sideband_router.sv) | Receive routing by destination, adapter receive queue |
| [rtl/ucie_cxl_flit_link_top.sv](rtl/ucie_cxl_flit_link_top.sv) | Two endpoints and channel connections |
| [rtl/ucie_sync_fifo.v](rtl/ucie_sync_fifo.v), [rtl/ucie_crc_gen.sv](rtl/ucie_crc_gen.sv) | Unmodified copies of the original repository building blocks |
| [tb/reference_pkg.sv](tb/reference_pkg.sv) | Independent reference models |
| [tb/link_harness.svh](tb/link_harness.svh) | Shared DUT, BFMs, monitors, scoreboards |
| [tb/tb_codec.sv](tb/tb_codec.sv), [tb/tb_sideband.sv](tb/tb_sideband.sv) | Unit suites |
| [tb/tb_capability.sv](tb/tb_capability.sv), [tb/tb_state.sv](tb/tb_state.sv), [tb/tb_arbmux.sv](tb/tb_arbmux.sv), [tb/tb_almp.sv](tb/tb_almp.sv) | Plan suites CAP, LSM, ARB, ALMP |
| [tb/tb_cxl_link.sv](tb/tb_cxl_link.sv) | Original link cases and E2E scenarios, seeded |
| [tb/tb_flit68.sv](tb/tb_flit68.sv) | 68B flit mode unit and link cases, seeded |
| [tb/tb_retry68.sv](tb/tb_retry68.sv) | 68B retry with damaged beats, seeded |
| [tb/tb_phy.sv](tb/tb_phy.sv) | Two PHYs with scripted and random adapters |
| [tb/tb_rdi.sv](tb/tb_rdi.sv) | RDI handshake, speed, and width cases, seeded |
| [tools/generate_fixtures.py](tools/generate_fixtures.py) | CXL.mem, CXL.io, ALMP, and 68B fixtures with independent decoders |

## Fixtures

- **CXL.mem** (`manifest.json`, 512 frames): CXL 3.0 HBR H4 MemRd, H14 full-line
  MemWr, H15 MemData, H7 Cmp; unused slots carry invalid headers.
- **CXL.io** (`io_manifest.json`, 512 frames, 256 per direction): CXL PM vendor-defined
  messages (Agent Info, PM Request, Credit Return) as 4-DW-data TLP bytes at
  flit bytes 2–33. Data Link Layer framing is not modeled or decoded.
- **ALMP** (`almp_manifest.json`, 20 frames): every supported request/status
  combination for both vLSMs.
- **68B** (`f68_wire.hex`, 1,024 flits; `f68_stream.hex`, 113 packed beats): each
  payload is bytes 2–65 of a 256B fixture. Payloads are unique within a stream but
  are opaque test data, not valid CXL 2.0 68B slot layouts.

Each fixture is checked by a separately written decoder. `python3
tools/generate_fixtures.py` regenerates them; `make test` uses `--check` and fails
on any difference.

## Implemented boundaries

Tested profile: UCIe 1.0 Format 4 (CXL 256B) and Format 2 (CXL 68B), CRC on, retry off or (68B only) on, Stack 0,
CXL.io + CXL.cachemem (CXL.mem traffic), DP at A and UP at B, common clock,
behavioral PHY.

Not implemented or claimed:

- Retry for 256B flits, and any speed above 8 GT/s. Without retry, the UCIe specification does not permit
  non-raw operation above 8 GT/s; this model has no physical line rate.
- CXL 68B-Enhanced Flit Mode (Format 7) and PCIe non-Flit Mode, which also use
  68B framing. They are never advertised.
- CXL 2.0 protocol-layer rules for 68B flits (slot packing, LCRC, `INIT.Param`);
  the adapter carries the 64 bytes unchanged.
- Formats 1, 3, 5, 6; raw and streaming modes; PCIe; Stack 1; multi-protocol;
  retimers; L0p; CXL.cache coherence.
- CXL transactions, credits, enumeration, and a memory backend. BFMs supply
  fixture flits and drive handshakes only.
- PHY error signals (`pl_error`, `pl_cerror`, `pl_nferror`, `pl_trainerror`) and
  `pl_phyinrecenter`.
- Lane training: calibration, repair, and data patterns are a fixed delay, and the
  forwarded clock is one "running" bit. Serial sideband; electrical behavior; CDC and
  clock gating.
- A lost Active request between PHYs in Reset. The PHY waits there without limit for
  a slow adapter and cannot tell the difference.
- Retimer capability is rejected rather than supported.

Passing these suites establishes the documented digital subset, not CXL or UCIe
conformance.

References: the repository's UCIe 1.0 specification (Sections 3.1–3.2, 3.6, 8.1,
4.5.3, 7.1.2, 8.2, 10.1–10.2) and the [public CXL 3.0 specification](https://computeexpresslink.org/wp-content/uploads/2024/02/CXL-3.0-Specification.pdf)
(Section 5, ARB/MUX and ALMPs; Section 4, flit formats; Appendix C). The PDFs
are not build dependencies and are not redistributed here.
