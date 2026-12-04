# Raw mode link prototype

This folder contains a self-contained, full-duplex streaming link between two endpoints. It uses a common clock and reset, transparent 512-bit payloads, FIFO buffering, and an ideal digital channel. There is one protocol stream in each direction and no added headers, CRC, retry, or reordering.

The interfaces deliberately use ordinary ready/valid handshakes throughout. This is a raw-data transport prototype, not a complete implementation of UCIe FDI, RDI, link negotiation, physical training, or lane signaling. In particular, the channel's receive-ready connections are modeling conveniences; they are not UCIe physical wires.

## Run the tests

Requirements: Verilator with SystemVerilog timing and assertion support, a C++ toolchain, and GNU Make. The initial regression used Verilator 5.055 devel. No Python packages or network access are needed.

From the repository root:

```bash
make -C ucie_raw_link test
make -C ucie_raw_link lint
```

Or, from this folder:

```bash
make test
make lint
```

The default test target runs four FIFO cases and fourteen link cases for each of the seeds `1`, `7`, `42`, and `2026`. A compile error, assertion failure, scoreboard mismatch, or timeout causes a nonzero exit status. [TEST_RESULTS.md](TEST_RESULTS.md) records the initial results.

To run a particular seed or produce a waveform:

```bash
make test-link SEEDS=42
make trace
```

`make trace` runs the complete link suite with seed 1 and writes `build/raw_link.vcd`. Open that file in a VCD viewer such as GTKWave. Other logs are `build/fifo.log` and `build/link_seed_<seed>.log`. `make clean` removes generated files under `build/`.

## Architecture

```mermaid
flowchart LR
    AS["A streaming source"] --> AT["A TX FIFO"]
    AT --> AB["A to B elastic channel"]
    AB --> BR["B RX FIFO"]
    BR --> BK["B streaming sink"]
    BS["B streaming source"] --> BT["B TX FIFO"]
    BT --> BA["B to A elastic channel"]
    BA --> AR["A RX FIFO"]
    AR --> AK["A streaming sink"]
```

Each endpoint contains a TX FIFO and an RX FIFO. Each channel direction has its own registered elastic pipeline. A stalled output holds its valid word; available capacity propagates upstream through ready. There is no dependency between the two data directions.

| Parameter | Default | Meaning |
| --- | --- | --- |
| `DATA_WIDTH` | 512 | Bits per accepted transfer; 512 bits carry 64 bytes. |
| `FIFO_DEPTH` | 4 | Entries in each endpoint FIFO; must be a power of two and at least two. |
| `CHANNEL_STAGES` | 2 | Storage stages in each channel direction; must be at least one. |

With these defaults, each direction has ten storage slots: four in its TX FIFO, two in the channel, and four in the peer's RX FIFO. The saturation tests verify this capacity. Without stalls, the channel itself adds two clock cycles and the complete datapath has four rising-edge intervals between source acceptance and destination acceptance. Sustained traffic can transfer one word per cycle in each direction, which the burst tests check for at least 32 consecutive transfers.

The implementation parameters are configurable; the recorded initial regression covers the defaults above. The testbench payload generator requires a width divisible by 32. A narrower interface carries narrower words; this prototype does not add multi-beat flit assembly.

## File map

| File | Role |
| --- | --- |
| [rtl/ucie_sync_fifo.v](rtl/ucie_sync_fifo.v) | Unmodified copy of the repository's `UCIe_sync_FIFO.v`. |
| [rtl/ucie_raw_link_ctrl.sv](rtl/ucie_raw_link_ctrl.sv) | Local reset/startup controller for each endpoint. |
| [rtl/ucie_raw_endpoint.sv](rtl/ucie_raw_endpoint.sv) | Transparent TX/RX paths, FIFO connections, and transfer gating. |
| [rtl/ucie_elastic_pipe.sv](rtl/ucie_elastic_pipe.sv) | Registered, stall-safe channel storage. |
| [rtl/ucie_ideal_channel.sv](rtl/ucie_ideal_channel.sv) | Two independent elastic pipelines. |
| [rtl/ucie_raw_link_top.sv](rtl/ucie_raw_link_top.sv) | Connects two endpoints, controllers, and the channel. |
| [tb/tb_ucie_sync_fifo.sv](tb/tb_ucie_sync_fifo.sv) | FIFO queue scoreboard and directed/random tests. |
| [tb/tb_ucie_raw_link.sv](tb/tb_ucie_raw_link.sv) | Streaming sources/sinks, two direction-specific scoreboards, and link scenarios. |
| [raw_link.f](raw_link.f) | Explicit RTL source list; no dependencies outside this folder. |

The existing switch, parser, CRC, retry, reorder, and CSR files are not part of this build. Original repository RTL is unchanged.

## Interface contract

The top-level application ports have matching A and B names:

```text
TX input:   *_tx_data_i, *_tx_valid_i, *_tx_ready_o
RX output:  *_rx_data_o, *_rx_valid_o, *_rx_ready_i
Control:    clk, rst_n, channel_ready_i, a_active_o, b_active_o
Status:     per-endpoint TX/RX full and occupancy outputs
```

A transfer occurs on a rising clock edge when both valid and ready are high. A sender must hold valid and data stable while waiting for ready. Data has no defined meaning when valid is low. Payload bits are opaque: every pattern, including an all-zero word, is legal.

`channel_ready_i` is a startup/availability status, not per-word ready. It is modeled externally; no PHY performs training in this prototype. Each local controller progresses through `RESET`, `WAIT_CHANNEL`, and `ACTIVE`. It waits for channel readiness and the peer's independent initialization-done indication. A peer does not have to become active first, avoiding a circular startup dependency.

All data acceptance is gated while reset is asserted or the endpoint is inactive. Common reset clears all FIFO pointers and channel valid bits, discarding in-flight traffic. It does not clear FIFO memory contents, which are invalid after reset and are never exposed as valid output until replaced by new traffic. Independently clocked or independently reset endpoints are outside this milestone.

## Verification

The FIFO testbench uses a queue to check head data, ordering, occupancy, empty/full flags, simultaneous reads/writes, rejected full writes, pointer wrap, and reset with queued data. It also issues 1000 randomized read/write requests.

The link testbench enqueues the exact payload on every accepted application TX transfer and compares the full received word on every accepted application RX transfer. This detects corruption, loss, duplication, and reordering. Sources retain stalled words. RTL assertions independently check stalled TX, RX, and channel output stability.

| Link case | Main check |
| --- | --- |
| `reset_and_startup` | Pending traffic is not accepted before channel readiness; startup completes without deadlock. |
| `active_idle` | An active, idle link produces no traffic. |
| `single_A_to_B`, `single_B_to_A` | One exact transfer in each direction independently. |
| `back_to_back_A_to_B`, `back_to_back_B_to_A` | Ordered bursts and sustained one-word-per-cycle delivery. |
| `full_duplex` | Concurrent traffic and sustained delivery in both directions. |
| `long_B_stall`, `long_A_stall` | 80-cycle receiver stalls saturate the selected path while the other direction continues. |
| `both_full_then_drain` | Both paths reach full capacity, backpressure their sources, then drain without loss. |
| `all_zero_payloads`, `all_one_payloads` | Payload patterns are not interpreted as headers or control tokens. |
| `random_payloads_and_stalls` | 512 arbitrary full-width payloads in each direction with random source gaps and sink stalls. |
| `reset_in_flight` | Reset flushes all ten slots per direction and fresh traffic succeeds afterward. |

At the end of each case, the testbench checks that accepted traffic equals delivered traffic plus traffic explicitly flushed by reset. It keeps consuming for additional cycles to detect trailing duplicates and verifies all FIFOs are empty. Per-case and global watchdogs prevent a deadlocked test from passing silently.

## Next integration steps

After this prototype, define and implement the selected standard FDI/RDI transfer rules, including receive-capacity management, then replace the local startup model with the required state and negotiation behavior. Physical lane mapping, clock-domain crossing, and PHY training require separate implementation and verification. The passing results here establish the documented digital model's behavior, not complete UCIe compliance.
