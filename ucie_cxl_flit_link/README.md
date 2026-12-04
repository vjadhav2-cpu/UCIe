# CXL flit adapter simulation

This self-contained milestone transports CXL.mem request/response fixtures between two modeled chiplets through UCIe 1.0 Standard 256-byte Format 4 adapters. It adds flit assembly, formatting, CRC, packet-level sideband negotiation, and modeled PHYs to the earlier raw-link work.

The simulation implements a selected FDI/RDI mainband and startup subset. It does not implement a complete CXL device, memory execution, electrical PHY, or all UCIe states. The [implemented boundaries](#implemented-boundaries) below identify the modeled behavior explicitly.

## Build and run

Requirements: Verilator with SystemVerilog timing/assertion support, a C++ compiler, GNU Make, and Python 3. Python uses only the standard library. The initial regression used Verilator 5.055 devel.

From the repository root:

```bash
make -C ucie_cxl_flit_link test
make -C ucie_cxl_flit_link lint
make -C ucie_cxl_flit_link trace
```

Or enter this folder and run `make test`, `make lint`, or `make trace`. The test target verifies the saved fixtures, runs codec/CRC and sideband unit suites, then runs the complete link suite with seeds `1 7 42 2026`. Errors and timeouts produce a nonzero exit status.

```bash
make test-link SEEDS=42   # one integration seed
make clean               # delete generated build artifacts
```

Logs are `build/codec.log`, `build/sideband.log`, and `build/link_seed_<seed>.log`. `make trace` creates `build/cxl_flit_link.vcd` for seed 1, viewable in GTKWave or another VCD viewer. Build artifacts are ignored by Git. The [test report](TEST_RESULTS.md) records the completed validation.

## Architecture

For the full module-level view, see the [implementation block diagrams](BLOCK_DIAGRAM.md).
They show both chiplets, all six FIFOs, the codec's CRC instances, sideband
directions, control connections, and a step-by-step flit transfer.

Both endpoints have a TX and RX path; the diagram shows one data direction and the shared control exchange.

```mermaid
flowchart LR
    A["A CXL fixture source"] --> F["FDI TX subset"]
    F --> T["Collect 4 beats<br/>format + CRC<br/>TX flit FIFO"]
    T --> P["A PHY model<br/>RDI TX subset"]
    P --> C["Two-cycle channel"]
    C --> Q["B PHY model<br/>RDI RX valid"]
    Q --> R["Collect 4 beats<br/>check CRC<br/>RX flit FIFO"]
    R --> B["FDI RX valid<br/>B fixture checker"]
    SA["A sideband + startup"] <--> SB["Modeled sideband packet transport"]
    SB <--> SC["B sideband + startup"]
```

The reverse mainband direction has independent data storage and operates simultaneously. Sideband is a separate path. There is no receive-ready signal on either FDI or RDI mainband; the protocol BFM drains every valid receive beat.

Defaults are a common 100 MHz simulation clock, common active-low reset, 512-bit data buses, four-entry complete-flit FIFOs, two clocks of mainband channel latency, and one enabled stack. Each flit takes four accepted 64-byte TX transfers. Partial-flit assembly storage is separate from the FIFOs.

## Formatting and integrity

Byte zero occupies bits `[7:0]`. Beat zero carries bytes 0 through 63. This implementation targets the CXL.cachemem mapping of Format 4 in UCIe 1.0 Section 3.2.3, Figure 30.

| Bytes | TX treatment | RX treatment |
| --- | --- | --- |
| 0–1 | Cachemem identifier, Stack 0, no-retry header; required reserved bits zero. | Validate supported protocol/stack; ignore reserved fields. |
| 2–239 | Preserve CXL HBR slots: one 14-byte H-slot and fourteen 16-byte G-slots. | Preserve protocol information. |
| 240–241 | Preserve CXL credit-return bytes. | Preserve protocol information. |
| 242–251 | Zero the ten reserved bytes. | Ignore and clear before protocol delivery. |
| 252–253 | Insert CRC0, least-significant byte first. | Compare against independently recomputed CRC0. |
| 254–255 | Insert CRC1, least-significant byte first. | Compare against independently recomputed CRC1. |

CRC0 covers bytes 0–127. CRC1 covers bytes 128–241 and is padded with fourteen zero bytes to form the generator's 128-byte input. Reserved bytes 242–251 are not in either CRC input. Both CRCs use polynomial `0x8005`, zero initial state, and the specification's byte/bit order.

The copied CRC generator is unchanged. New mapping logic supplies the correct bytes and inserts the results. The RX path checks a complete candidate flit before pushing it into the RX FIFO; corrupt data is not delivered speculatively. Adapter NOPs are checked and filtered. Unsupported protocol identifiers and Stack 1 are errors. Synthetic all-zero/all-one/random protocol bytes are used only for codec robustness testing and are not labeled legal CXL messages.

On the protocol interface, adapter-owned bytes are cleared and byte zero's cachemem identifier is restored. Tests compare this canonical protocol view and separately verify the exact formatted wire bytes.

## FDI and RDI subset

The top-level arrays use index 0 for endpoint A (DP/host) and index 1 for endpoint B (UP/device).

| Port group | Meaning |
| --- | --- |
| `fdi_lp_data_i`, `fdi_lp_valid_i`, `fdi_lp_irdy_i` | Protocol-to-adapter data and source indications. |
| `fdi_pl_trdy_o` | Adapter can accept the TX beat. Acceptance requires valid, irdy, and trdy at the rising edge. |
| `fdi_pl_data_o`, `fdi_pl_valid_o` | Adapter-to-protocol receive beats; always consumed when valid. |
| `fdi_lp_state_req_i`, `fdi_lp_rx_active_sts_i` | Protocol BFM's requested state and receiver-active acknowledgment. |
| `fdi_pl_state_sts_o`, `fdi_pl_inband_pres_o`, `fdi_pl_protocol_vld_o`, `fdi_pl_rx_active_req_o` | Adapter startup/status indications. |
| `active_o`, `error_o` | Per-endpoint readiness and sticky first error cause. |

RDI between adapter and PHY uses the corresponding data, valid, irdy, trdy, state-request, and state-status signals. RX has data and valid only. The adapter reserves FIFO capacity before accepting a new TX flit. Once a TX flit begins, its source must keep valid and irdy asserted until all four beats are accepted, including across trdy stalls. The data word remains stable while stalled. A source bubble in the middle of an FDI flit is reported as a framing error.

Mainband traffic is gated until activation. Clock-gating/wake handshakes are outside the selected subset because both endpoints use one always-running clock. Only Reset, Active, and LinkError are operational states; this is not the full interface state machine.

## Sideband and startup

Sideband packets use an internal `{data[63:0], header[63:0]}` representation. The header uses UCIe 1.0 Figure 103's opcode, message code/subcode, information, routing, and CP/DP positions. A no-data packet has a zero data half. This representation is a packet-level PHY model, not a serialization of the standard sideband pins or cfg bus phases.

The DP initiates these standard-encoded exchanges in order:

```text
A → B  AdvCap.Adapter
B → A  AdvCap.Adapter
A → B  FinCap.Adapter
A → B  AdvCap.CXL
B → A  AdvCap.CXL
A → B  FinCap.CXL
```

After capability agreement, each protocol BFM requests Active. Both adapters exchange `LinkMgmt.Adapter0.Req.Active` and `Rsp.Active`. Responses require the local receiver-active acknowledgment. An endpoint becomes active only after its request and response have actually entered transport and the peer's response has been received.

Each modeled local sideband transport has two message slots. The controller tracks two credits, consumes a credit on acceptance, and receives it back when its local PHY transport consumes the queued packet. The two-clock transport preserves packet order. These are local modeled RDI credits, not mainband or CXL protocol credits. Serial sideband framing and physical sideband training are not implemented.

Control parity protects the header excluding the data-parity bit; data parity protects the data half. Both use even parity. Matching capability Stall messages reset the negotiation timeout without advancing negotiation. Other message progress does not restart the total capability-exchange deadline. Active entry gets a separate deadline. Unsupported or out-of-order messages cause a sticky error. The default timeout is 800,000 clocks, corresponding to 8 ms at 100 MHz; the integration test overrides it to 64 clocks. It counts only while RDI is Active.

## Error and reset behavior

| `error_o` | Cause |
| --- | --- |
| 0 | No error |
| 1 | CRC mismatch |
| 2 | Unsupported mainband header/protocol/stack |
| 3 | Sideband parity failure |
| 4 | Unsupported or out-of-order sideband message |
| 5 | Startup/negotiation timeout |
| 6 | Incompatible capability/mode selection |
| 7 | Buffer overflow |
| 8 | Remote LinkError request |
| 9 | Mid-flit source bubble |
| 10 | PHY status lost |

The first error remains latched until common reset. Normal traffic stops; a standard-encoded `LinkMgmt.RDI.Req.LinkError` is sent through sideband, and the peer responds and enters its error state. In this restricted model, the combined endpoint controller generates these PHY-sourced notifications. No replay or automatic retraining occurs. Sideband remains operational for error coordination.

Reset clears queues, partial-flit assembly, beat counters, credits, startup flags, and errors. A reset during a partial transfer discards it. Stopped in-flight traffic after LinkError is not resumed; reset is required. No malformed flit is delivered normally. FIFO memory need not be cleared because reset invalidates its entries.

## Models and test controls

The following top-level inputs are simulation controls rather than UCIe wires:

- `adapter_caps_i`, `cxl_caps_i`: the protocol BFM's advertised capability profile.
- `phy_enable_i`: allow a PHY to reach modeled readiness after eight clocks.
- `rdi_tx_allow_i`: impose legal local RDI TX stalls.
- `mainband_xor_i`: flip selected outgoing mainband bits after formatting/CRC.
- `sb_allow_i`, `sb_drop_i`, `sideband_xor_i`: pause modeled local packet consumption, drop packets, or inject sideband corruption.
- `sb_inject_valid_i`, `sb_inject_packet_i`: inject a packet at the sideband receiver for negative tests.

`wire_data_o`/`wire_valid_o` and `sb_wire_packet_o`/`sb_wire_valid_o` expose channel observations. Data-path counters, FIFO full flags, partial-beat indices, and sideband credit/counter outputs support test and waveform inspection.

## Source map

| File | Responsibility |
| --- | --- |
| [rtl/ucie_flit_pkg.sv](rtl/ucie_flit_pkg.sv) | Sizes, canonicalization, capabilities, sideband encoding, error/state types. |
| [rtl/ucie_flit_codec.sv](rtl/ucie_flit_codec.sv) | Format 4 field placement and two-CRC encode/check. |
| [rtl/ucie_adapter_datapath.sv](rtl/ucie_adapter_datapath.sv) | Four-beat collection, complete-flit FIFOs, serialization, and NOP filtering. |
| [rtl/ucie_adapter_ctrl.sv](rtl/ucie_adapter_ctrl.sv) | Capability exchange, local message credits, activation, timeout, and error coordination. |
| [rtl/ucie_phy_model.sv](rtl/ucie_phy_model.sv) | Modeled RDI readiness/state and transmit acceptance. |
| [rtl/ucie_mainband_channel.sv](rtl/ucie_mainband_channel.sv) | Fixed-delay valid/data transport and bit injection. |
| [rtl/ucie_sideband_transport.sv](rtl/ucie_sideband_transport.sv) | Two local packet slots, credit return, and delayed packet delivery. |
| [rtl/ucie_cxl_flit_link_top.sv](rtl/ucie_cxl_flit_link_top.sv) | Two endpoint assemblies and channel connections. |
| [rtl/ucie_sync_fifo.v](rtl/ucie_sync_fifo.v), [rtl/ucie_crc_gen.sv](rtl/ucie_crc_gen.sv) | Unmodified copies of the original repository building blocks. |
| [tb/reference_pkg.sv](tb/reference_pkg.sv) | Independent serial CRC and byte-level reference formatting. |
| [tb/tb_codec.sv](tb/tb_codec.sv), [tb/tb_sideband.sv](tb/tb_sideband.sv), [tb/tb_cxl_link.sv](tb/tb_cxl_link.sv) | Unit and two-endpoint regressions. |
| [tools/generate_fixtures.py](tools/generate_fixtures.py) | Generate and independently decode/check 512 CXL.mem fixture vectors and golden wire frames. |

## CXL fixtures and implemented boundaries

The fixtures exercise CXL 3.0 HBR H4 MemRd, H14 full-line MemWr, H15 MemData, and H7 Cmp encodings. Data headers are followed by four implicit 16-byte data slots. Unused generic slots carry invalid headers. Addresses are 64-byte aligned; LD-ID, poison, and load are zero. HDM-H reads use No-Op metadata; writes use Meta0-State with value zero. The fixture generator checks these choices against a separately written field decoder and records tags, addresses, and data in `tb/fixtures/manifest.json`.

To regenerate fixtures intentionally, run `python3 tools/generate_fixtures.py`. Normal `make test` uses `--check` and fails if saved fixtures do not match the generator.

The broader capability profile is supplied by the protocol BFM. `ADAPTER_CAPS=0x8e` includes legacy 68B/PCIe capability bits, and `CXL_CAPS=0x16` includes CXL.io, CXL.mem, and CXL 2.0 capability information, as required for the modeled negotiation. Only Format 4 is selected and only CXL.mem traffic is exercised. CXL.io, PCIe/68B fallback operation, ALMP/ARB-MUX, protocol credit engines, enumeration, a memory backend, coherence, replay, CDC, power management, serial PHY training, and electrical behavior are not implemented. The capability profile is not a claim that those operational features exist in this prototype.

A complete implementation must supply the protocol-side capabilities and operational behavior consistently and extend the state machines. The current tests establish the documented adapter transport subset, not CXL/UCIe conformance.

References: the repository's UCIe 1.0 specification, Sections 3.1, 3.2.3, 3.6, 6.1.2–6.1.3, 8.1.4, 8.2.4, and 8.2.7; and the [public CXL 3.0 specification](https://computeexpresslink.org/wp-content/uploads/2024/02/CXL-3.0-Specification.pdf), Figures 4-41, 4-52, 4-58, 4-64, 4-66, and Tables C-5/C-7. The PDFs are not build dependencies and are not redistributed in this folder.
