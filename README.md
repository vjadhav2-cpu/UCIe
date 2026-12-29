# UCIe — RTL and Chiplet Link Simulation

Verilog and SystemVerilog prototypes for chiplet communication, with two self-contained simulation projects: a raw streaming link and a CXL flit link with adapter formatting, CRC checks, sideband negotiation, and error handling.

The repository also preserves the original switch, receive-path, FIFO, CRC, and adapter register blocks, alongside illustrated guides and design references.

**Start here:** [Run the simulations](#quick-start) · [Explore the CXL block diagrams](ucie_cxl_flit_link/BLOCK_DIAGRAM.md) · [Learn UCIe from zero](docs/ucie-from-zero/README.md)

## Project status

The two link projects have independent source lists, Makefiles, and self-checking testbenches. They model a pair of endpoints using a common clock and reset. They are digital transport prototypes; the tested subsets and their limits are described below and in each project's README.

| Area | What is available | Scope |
| --- | --- | --- |
| [Raw streaming link](ucie_raw_link/README.md) | Bidirectional 512-bit payload transport, TX/RX FIFOs, elastic channels, ready/valid flow control, and startup gating. | Opaque payloads with no headers, CRC, or retry; an ideal digital channel. |
| [CXL flit link](ucie_cxl_flit_link/README.md) | UCIe 1.0 Standard 256-byte Format 4 with 68-byte Format 2 fallback, CRC generation/checking, capability exchange, activation, sideband packet transport, and sticky error handling. | Selected FDI/RDI behavior with CXL.mem fixtures and modeled PHYs; retry is disabled. |
| Original switch and receive blocks | Routing table, round-robin arbitration, crossbar, FIFOs, parser, CRC, error, retry, and reorder source files. | Separate source blocks; the link regressions do not establish integrated switch operation. |
| [Adapter CSR blocks](adapter_csr_block/) | Configuration, status, link-state, and error registers at the UCIe 1.0 offsets, with a testbench in [csr_tb](csr_tb/). | Separate register-block sources; these are not connected to the two link simulations. |
| [Learning resources](#documentation-and-design-references) | Beginner guide, illustrated walkthroughs, diagrams, PDFs, and a module reference. | Includes both implemented behavior and broader architectural plans. |

## Quick start

### Requirements

- Verilator with SystemVerilog timing and assertion support. The recorded regressions used Verilator **5.055 devel**.
- A C++ compiler and GNU Make.
- Python 3 for CXL fixture verification; only the Python standard library is required for the simulation tests.
- Optional: GTKWave or another VCD viewer for waveforms.

Clone the repository and run the commands from its root:

```bash
git clone https://github.com/vjadhav2-cpu/UCIe.git
cd UCIe

# Raw streaming link: FIFO tests and two-endpoint regression
make -C ucie_raw_link test
make -C ucie_raw_link lint

# CXL flit link: fixtures, codec, sideband, and two-endpoint regression
make -C ucie_cxl_flit_link test
make -C ucie_cxl_flit_link lint
```

Both link regressions use seeds `1`, `7`, `42`, and `2026` by default. Compile errors, assertion failures, scoreboard mismatches, and timeouts return a nonzero exit status.

To run one integration seed or generate waveforms:

```bash
make -C ucie_raw_link test-link SEEDS=42
make -C ucie_cxl_flit_link test-link SEEDS=42

make -C ucie_raw_link trace
make -C ucie_cxl_flit_link trace
```

The trace targets use seed `1` and write:

- `ucie_raw_link/build/raw_link.vcd`
- `ucie_cxl_flit_link/build/cxl_flit_link.vcd`

Logs and generated simulator files stay in each project's ignored `build/` directory. Run `make -C ucie_raw_link clean` or `make -C ucie_cxl_flit_link clean` to remove that project's build outputs.

## Raw streaming link

The raw link carries a stream in each direction. Every endpoint has a TX FIFO and an RX FIFO, and each channel direction contains an independent elastic pipeline.

```mermaid
flowchart LR
    AS["A source"] --> AT["A TX FIFO"]
    AT --> AB["A to B elastic channel"]
    AB --> BR["B RX FIFO"]
    BR --> BK["B sink"]
    BS["B source"] --> BT["B TX FIFO"]
    BT --> BA["B to A elastic channel"]
    BA --> AR["A RX FIFO"]
    AR --> AK["A sink"]
```

Default parameters are a 512-bit payload width, four entries per endpoint FIFO, and two channel stages. That provides ten storage slots per direction. Ready/valid handshakes propagate backpressure while preserving stalled data. The testbench checks ordering, loss, duplication, full-duplex traffic, saturation, random stalls, and reset during traffic.

See the [raw link README](ucie_raw_link/README.md) for the interface contract, source map, parameters, and verification details.

## CXL flit link

The CXL project connects two modeled chiplets through adapters, PHY models, and mainband and sideband channels. Each 256-byte flit uses four 512-bit transfers. The diagram shows one mainband direction; the reverse direction has its own data storage and operates simultaneously.

```mermaid
flowchart LR
    A["A protocol fixture source"] --> TX["A adapter<br/>4-beat assembly<br/>Format 4 + CRC<br/>TX flit FIFO"]
    TX --> PA["A PHY model"]
    PA --> MB["Mainband channel"]
    MB --> PB["B PHY model"]
    PB --> RX["B adapter<br/>4-beat assembly<br/>CRC check<br/>RX flit FIFO"]
    RX --> B["B protocol fixture checker"]
    AC["A startup and link control"] <--> SB["Shared sideband<br/>arbiter + router"]
    SB <--> BC["B startup and link control"]
```

The implementation includes:

- Format 4 field placement, two CRCs, reserved-byte handling, and adapter NOP filtering.
- Four-entry complete-flit TX/RX FIFOs in each adapter.
- Selected FDI/RDI transmit handshakes and receive-valid behavior; receive mainband has no ready signal.
- Adapter and CXL capability exchange, receiver activation, and entry to Active.
- PHY link training over the sideband: partner detection, speed and width, retrain, and lost-link detection.
- Packet-level sideband shared by adapter and PHY messages, with arbitration, routing by destination, local message credits, and parity checks.
- Sticky errors for corruption, unsupported traffic, negotiation failures, and other checked conditions, with peer LinkError coordination.
- 512 CXL.mem request/response fixture frames with independently checked fields and golden wire data.

See the [CXL README](ucie_cxl_flit_link/README.md) for interface rules and error codes, and the [module block diagrams](ucie_cxl_flit_link/BLOCK_DIAGRAM.md) for FIFO, codec, control, and channel connections.

## Verification

The checked-in reports record the following completed regressions. The commands in [Quick start](#quick-start) reproduce the tests on your machine.

| Project | Recorded validation | Report |
| --- | --- | --- |
| Raw link | 4 FIFO cases and 14 link cases for each of four seeds; 60 case executions, plus lint and a separate waveform run. | [Results — December 1, 2026](ucie_raw_link/TEST_RESULTS.md) |
| CXL flit link | Codec, sideband, capability, link-state, arbitration, and ALMP suites, plus PHY, link, 68B, and RDI suites for each of four seeds; 4,118 case executions, plus fixture verification, lint, and a separate waveform run. | [Results — December 20, 2026](ucie_cxl_flit_link/TEST_RESULTS.md) |

Tests use assertions and scoreboards to compare accepted traffic against received data. CXL negative tests also check CRC failures, sideband parity, unsupported messages, startup timeouts, PHY loss, and reset at partial-flit boundaries.

These results apply to the documented digital models and selected interfaces. They do not establish complete UCIe/CXL conformance, electrical operation, or integrated switch verification.

## Repository layout

```text
UCIe/
├── README.md                    # Project overview and quick start
├── ucie_raw_link/                # Self-contained raw streaming simulation
│   ├── rtl/                     # Endpoints, FIFOs, controllers, channels
│   ├── tb/                      # FIFO and link testbenches
│   ├── Makefile
│   └── TEST_RESULTS.md
├── ucie_cxl_flit_link/           # Self-contained CXL flit simulation
│   ├── rtl/                     # Adapter, codec, PHY and channel models
│   ├── tb/                      # Unit/integration tests and saved fixtures
│   ├── tools/                   # Fixture generation and verification
│   ├── BLOCK_DIAGRAM.md
│   ├── Makefile
│   └── TEST_RESULTS.md
├── adapter_csr_block/            # Adapter register blocks (UCIe 1.0 register map)
├── csr_tb/                      # Adapter register block testbench
├── docs/                        # Beginner guide, PDFs, and diagrams
│   └── ucie-from-zero/          # Illustrated introduction and its builder
├── UCIe_*.v / UCIe_*.sv         # Original switch and receive-path sources
├── ucie_crc_gen.sv              # Original CRC generator
└── tb_top.cpp                   # Original CRC C++ testbench
```

Use each simulation project's explicit source list and Makefile. Compiling every RTL file in the repository together would mix independent designs and copies of shared modules.

## Documentation and design references

| Resource | What to use it for |
| --- | --- |
| [UCIe from zero](docs/ucie-from-zero/README.md) · [Illustrated PDF](docs/ucie-from-zero/UCIe_From_Zero.pdf) | Learn chiplets, layers, flits, startup, and flow control through a simple request/reply story. |
| [Beginner guide](docs/UCIe_Beginners_Guide.md) | Connect UCIe terminology and the broader system architecture to the repository's RTL. |
| [Visual walkthrough PDF](docs/UCIe_Visual_Walkthrough.pdf) · [Diagram sources](docs/diagrams/) | Explore the system, layers, transfer path, switch, flow control, TX, and RX. |
| [CXL module block diagrams](ucie_cxl_flit_link/BLOCK_DIAGRAM.md) | Inspect the implemented two-chiplet simulation and its data/control connections. |
| [UCIe Gameplan](UCIe%20Gameplan.pdf) | Read the broader project plan. |
| [Internal architecture](UCIe_Internal_Architecture.pdf) | Review the architecture reference. |
| [Module reference — Word document](ucie_module_reference.docx) | Browse the module reference. |
| [UCIe 1.0 specification](UCIe_Specification_rev1p0_final_2022Jul26_public_clean.pdf) | Consult the checked-in specification reference. |

The illustration builders have their own dependencies, documented with the guides. Regenerating illustrations is separate from running the RTL simulations.

## Implementation boundaries and future integration

The broader architectural plan connects multiple chiplets through a switch, with TileLink-C bridges, cores and caches, DMA, HBM, and a cache-coherent non-uniform memory access (CC-NUMA) system. Those system components are architectural context rather than an implemented end-to-end system in this repository.

The current link simulations use a common clock and reset and ideal digital channels. Physical lane signaling, electrical behavior, lane training (the CXL link models only the sideband part of PHY training), clock-domain crossing, and power management require further work. The raw link uses ordinary ready/valid interfaces instead of the standard FDI/RDI rules.

The CXL simulation exercises CXL.mem fixtures in the selected Format 4 subset. It does not implement a memory backend, coherence, enumeration, protocol credit engines, CXL.io/PCIe operation, replay/retry, or the complete UCIe state machines. CRC errors stop normal traffic and require reset for recovery. Its advertised capability profile and remaining limitations are detailed in the [CXL implementation boundaries](ucie_cxl_flit_link/README.md#cxl-fixtures-and-implemented-boundaries).

Future integration can connect the standalone link models to the switch and CSR blocks, add protocol-side execution, and extend state, recovery, clocking, and PHY behavior with corresponding verification.

## Project history

This repository preserves the original [UCIe-RTL project](https://github.com/shivang710/UCIe-RTL) and its Git history. The standalone raw and CXL simulations and expanded learning material build on those sources; the original contributors remain attributed in the commit history.
