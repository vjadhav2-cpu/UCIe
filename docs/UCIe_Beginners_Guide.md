# UCIe beginner guide

UCIe, short for **Universal Chiplet Interconnect Express**, connects dies within a chip package. This project explores a system in which several chiplets exchange traffic through a central switch, with an adapter handling each chiplet's link functions.

Start here if you are joining the project and want to understand what the blocks do, why they are needed, and how they relate to the RTL. Basic knowledge of binary numbers, clocks, and digital logic is enough for the first sections. Familiarity with Verilog or SystemVerilog helps when following the code references.

The architectural references are the [README](../README.md) and [UCIe Gameplan](../UCIe%20Gameplan.pdf). Protocol explanations use the repository's [UCIe 1.0 specification](../UCIe_Specification_rev1p0_final_2022Jul26_public_clean.pdf). The central switch, custom headers, and TileLink mapping are project design choices. Several parts of the complete system are still planned or partially implemented; see [Current implementation status](#current-implementation-status) before trying an integrated simulation.

Prefer to start with pictures? Open the [seven-page visual walkthrough PDF](UCIe_Visual_Walkthrough.pdf). The same illustrations appear beside their explanations below. Each picture can also be opened as an SVG to zoom in without losing sharpness.

In implementation diagrams, a **solid block outline** means RTL is present and a **dashed block outline** means the block is planned or is system context. Labels such as **PARTIAL** identify incomplete implementations. Arrow meanings are explained within each figure; code availability does not imply complete verification.

## Reading path

1. Read [Chiplets and the communication problem](#chiplets-and-the-communication-problem) and [The UCIe layers](#the-ucie-layers) to understand the system.
2. Follow [A transfer from chiplet A to chiplet B](#a-transfer-from-chiplet-a-to-chiplet-b) to see how the blocks work together.
3. Read [Inside the switch](#inside-the-switch) and [Inside the adapter](#inside-the-adapter) before opening RTL files.
4. Use [The RTL file map](#the-rtl-file-map), [Registers and software control](#registers-and-software-control), and [A first simulation](#a-first-simulation) while working in the repository.

## Chiplets and the communication problem

A **die** is a piece of fabricated silicon. A **chiplet** is a die designed to work with other dies as part of a larger system. A **package** holds these dies and provides their physical connections.

A system can distribute functions across chiplets: one might contain processor cores, another an accelerator, and another memory interfaces. The connections must carry both data and the information needed to interpret that data. For example, a memory write needs an address, write data, a size, and a way to identify its request or response.

UCIe defines a common die-to-die connection. The surrounding system still needs to decide where a request should go and how it interacts with memory and caches.

The project architecture includes these components:

| Component | Meaning and role |
| --- | --- |
| CPU cores and caches | Execute programs and keep frequently used data close to the cores. L1, L2, and L3 identify levels in the cache hierarchy. |
| HBM | High Bandwidth Memory, a form of stacked memory. A memory controller manages accesses to it. |
| DMA engine | Direct Memory Access engine. Moves data between locations after software configures the transfer, reducing the CPU's work per data item. |
| NoC | Network on Chip. Connects cores, memory controllers, and other blocks inside a chiplet. |
| TileLink-C | An on-chip transaction protocol that includes cache coherence support. The planned bridge maps transactions between this protocol and the project's link representation. |
| UCIe adapter | Handles the adapter-layer functions between the protocol logic and PHY. |
| PHY | Physical layer. Provides the logic and electrical signaling needed to carry data across the die-to-die connection. |
| Central switch | Selects the outgoing port for traffic received on an incoming port. |

In the README, **CC-NUMA** describes a cache-coherent non-uniform memory access architecture: memory access cost depends on where memory is located, while coherence mechanisms maintain a consistent view of cached data. Routing flits through a switch alone does not implement that coherence mechanism.

![Four chiplets connect through their adapters and PHYs to a central switch. Dashed blocks identify planned system components.](diagrams/01_system.png)

*Figure 1. The system at a glance. Each chiplet uses its local NoC, adapter, and PHY to communicate through the switch. The switch selects a path; the endpoint memory and coherence logic interpret the operation.* [Open scalable diagram](diagrams/01_system.svg).

## The UCIe layers

UCIe 1.0 separates communication into three main layers. See specification Section 1.1 and Figure 7.

![The protocol layer connects through FDI to the adapter, which connects through RDI to the physical layer and package wires.](diagrams/02_layers.png)

*Figure 2. Read from top to bottom: the protocol defines the operation, the adapter manages link traffic, and the PHY transfers information across the package.* [Open scalable diagram](diagrams/02_layers.svg).

### Protocol layer

The protocol layer defines what the traffic means. A request might mean “read this address” or “write these bytes.” UCIe 1.0 includes support for PCIe, CXL, and streaming protocols; the selected protocol and mode determine the relevant rules and formats.

This project proposes a TileLink-C bridge. That bridge must preserve transaction information when encoding and decoding traffic. TileLink-to-UCIe mapping requires a defined project interface and packet format; drawing a connection between the blocks does not define that mapping.

### Die to die adapter

The **D2D adapter** coordinates the protocol layer with the PHY. Depending on the negotiated mode, its functions include CRC generation and checking, retry, parameter negotiation, and link state management.

CRC and retry work together: CRC detects corruption, and retry provides a way to send affected traffic again. The detailed behavior depends on the chosen UCIe mode; a conceptual retry example is not a complete retry protocol.

### Physical layer

The PHY transfers information over the package connection. Its responsibilities include link training, clocking, and applicable lane handling. A **lane** is a physical data path; multiple lanes provide parallel transfer capacity.

The Gameplan shows a 16-lane PHY. In UCIe 1.0, a standard-package module uses 16 main-band data lanes and an advanced-package module uses 64. Lane count and an internal RTL bus width describe different things. See specification Section 1.1.3.

### FDI and RDI

**FDI** means Flit-aware Die-to-Die Interface and connects the protocol layer to the adapter. **RDI** means Raw Die-to-Die Interface and connects the adapter to the PHY. These are internal interfaces with data, control, and state rules.

The repository's switch exposes simplified `data`, `valid`, and `ready` ports described in comments as “FDI-style.” Those signals alone do not establish implementation of the full standard FDI interface.

The PHY also has a **sideband** connection for management tasks such as parameter exchange and link coordination. Main-band traffic carries the primary data stream. The [UCIe introductory Q&A](https://www.uciexpress.org/post/introduction-to-ucie-webinar-q-a-recap) explains the sideband's role in training, debug, and management.

## Packets flits and bus transfers

A **transaction** is an operation, such as a read or write. A **packet** is an encoded message carrying some part of that operation. A **flit**, short for flow control unit, is a unit used to transfer and manage traffic. A packet may require multiple flits, depending on the chosen format.

A flit can contain a **header**, which identifies or describes the traffic, and a **payload**, which carries the message content. Error protection and other control fields depend on the format.

An internal bus **beat** is the data transferred in one accepted bus transfer. A complete protocol flit may span several beats. Keep the units explicit:

| Quantity | Size | Meaning here |
| --- | --- | --- |
| Default `FLIT_WIDTH` | 256 bits = 32 bytes | The switch treats each word of this width as one project flit. |
| A 256-byte protocol flit | 2048 bits | A size used by certain UCIe modes; it is eight times 256 bits. |
| CRC generator input | 1024 bits = 128 bytes | The fixed input width of `ucie_crc_gen.sv`. |

A 256-byte message takes eight accepted transfers on a 256-bit bus if all bits carry message data. That arithmetic does not define the project's packetization, padding, or CRC coverage. Those details still need a common format.

## A transfer from chiplet A to chiplet B

Suppose software asks a DMA engine on chiplet A to copy data from local memory to a memory region on chiplet B. This is an architectural example, following the Gameplan's three phases. The full chain is not yet integrated in this repository.

![Three numbered phases follow a DMA transfer: prepare and send on A, route through the switch, then receive and deliver to memory on B.](diagrams/03_transfer.png)

*Figure 3. Follow each column from top to bottom, then follow the colored link arrow to the next column. This is the complete architectural journey; several participating blocks are still planned.* [Open scalable diagram](diagrams/03_transfer.svg).

Each physical link needs PHY and adapter handling at both ends. The switch RTL begins at a simplified internal flit interface; it does not directly accept physical lane signals.

### Phase 1 prepares and sends the request

1. Software configures the DMA with source, destination, and transfer size.
2. The DMA obtains source data through the local memory system and issues the required outgoing transactions through the NoC.
3. The protocol bridge encodes those transactions for transport, including the information needed to identify the remote destination and match responses.
4. The TX path prepares the selected flit format and applicable CRC protection. Flow control prevents transmission when the relevant receive capacity is unavailable.
5. The adapter and PHY transfer traffic once the link is ready.

The HBM, NoC, and DMA blocks in the Gameplan describe participants in the transfer. HBM does not itself initiate the DMA operation; the engine reads or writes memory through the memory system.

### Phase 2 routes traffic through the switch

Assume the traffic arrives at switch port 0, carries project destination ID `0x2A`, and must leave port 2. The routing table contains:

```text
Destination ID 0x2A -> egress mask 0100 -> port 2
```

The parser extracts the destination ID. An ingress FIFO stores the flit while the switch looks up the route. If several inputs want port 2, its arbiter chooses one. The crossbar carries the selected data to port 2's egress FIFO, and the formatter presents it to the next block.

Routing answers **where** to send the flit. Arbitration answers **which waiting input goes next**. The crossbar provides the selected **data connection**.

### Phase 3 receives and delivers the request

Chiplet B's receive path interprets the incoming traffic and checks its integrity. In a complete implementation, valid traffic passes through any required buffering and clock-domain crossing, then the protocol bridge reconstructs the transaction. The NoC delivers a remote write request to the destination memory controller.

The Gameplan labels the receive TileLink boundary with the D channel. For a basic TileLink read/write exchange, **A carries requests and D carries responses**. A write arriving from another chiplet must become a request toward the destination device; the response returns toward the requester. The direction depends on whether the bridge acts as a host or a device at each boundary. See the signal and operation definitions in the [OpenTitan TileLink-UL documentation](https://opentitan.org/book/hw/ip/tlul/).

A copy also needs completion tracking and any required ordering or coherence actions. Arrival at the switch's output is only one step toward completion of the memory operation.

## Inside the switch

The more developed switch wrapper is [UCIe_switch_top.sv](../UCIe_switch_top.sv). At its default settings it has four ports, 256-bit project flits, 8-bit destination IDs, and FIFOs with 16 entries.

![Switch data flows down the left through parser, ingress FIFO, crossbar, and egress FIFO. The routing table, request matrix, and arbiter on the right control the selected path.](diagrams/04_switch.png)

*Figure 4. Solid arrows carry flit data. Dashed arrows carry destination information, requests, grants, or configuration. The example sends destination `0x2A` from input 0 to output 2.* [Open scalable diagram](diagrams/04_switch.svg).

Data travels through the crossbar. The routing table and arbiters produce the control signals that select its path.

### Parser and ingress FIFO

**Ingress** means incoming. The switch parser extracts a type and destination ID and passes the complete flit onward. At the default widths, the switch's project header is:

| Bits | Interpretation |
| --- | --- |
| `[255:248]` | Type: `0x01` data, `0x02` control, or `0x10` credit. Other values cause a parse error. |
| `[247:240]` | Destination ID used for routing. |
| `[239:0]` | Remaining bits passed through by the switch. |

This is a custom bring-up layout in `ucie_flit_parser`, not a standard UCIe header definition. Recognizing a credit type does not implement credit accounting.

A **FIFO**, meaning First In First Out, stores entries in arrival order. The switch uses one ingress FIFO for data and a parallel FIFO for destination IDs, with matching push and pop controls. The oldest entry is the **head** and can be inspected before it is removed.

An ingress FIFO lets an input wait when its chosen output is busy. Since routing considers the head, a blocked head can also delay entries behind it that want a different output. This is called **head-of-line blocking**.

### Routing table

The table maps destination IDs to output-port masks. With `ID_WIDTH=8`, it has 256 entries. With four ports, each entry is four bits wide:

| Mask | Selected output |
| --- | --- |
| `0001` | Port 0 |
| `0010` | Port 1 |
| `0100` | Port 2 |
| `1000` | Port 3 |

These are **one-hot** values: exactly one bit is set. Configure one output per destination for the intended unicast operation. The RTL does not validate the mask, so multiple set bits can request several outputs for the same ingress.

After reset, every route is `0001`, selecting port 0. Although comments use “default/drop,” the code does not implement a separate drop action for these reset entries. A zero mask creates no output request and leaves the head waiting.

The destination ID and port number are different identifiers. Software can map many destination IDs to the same output port.

### Arbitration and crossbar

If inputs 0 and 1 both want output 2, only one can use that output in a transfer opportunity. The **round-robin arbiter** rotates priority after completed grants so waiting inputs can take turns. Its `grant` is one-hot, `grant_valid` indicates a winner, and `grant_done` tells it when to advance priority.

The **request matrix** expresses demand as `req_matrix[egress][ingress]`. The corresponding grant matrix tells the crossbar which input to select for each output.

An **N by N crossbar** can connect any of N inputs to any of N outputs. Different outputs can select different inputs concurrently. Each output still selects only one input at a time in the intended configuration. The current crossbar registers its output and reports `ingress_consumed` to remove forwarded heads from ingress FIFOs.

### Egress buffering and output

**Egress** means outgoing. The egress FIFO stores selected flits until the downstream block can accept them. The formatter presents the head on `flit_out_data` and coordinates output acceptance.

Correct buffering must keep data stable during a stall and remove each flit exactly once. The current formatter and registered crossbar/FIFO handoffs need verification under stalls and consecutive traffic; the presence of those blocks alone does not prove lossless operation.

## Flow control and handshakes

Flow control prevents a sender from overrunning the storage available downstream. Two mechanisms appear in the architecture: local ready/valid handshakes and planned link credit accounting.

![A stalled ready/valid transfer holds data A until acceptance. A separate credit example shows capacity being consumed on send and returned when receive space is freed.](diagrams/05_flow_control.png)

*Figure 5. Read the top panel for a local handshake and the bottom panel for remote capacity accounting. These are conceptual examples; the implemented interfaces still need the integration work described below.* [Open scalable diagram](diagrams/05_flow_control.svg).

### Ready and valid

For a conventional synchronous ready/valid interface, a transfer happens on the active clock edge when both signals are high:

```text
transfer = valid AND ready
```

`valid` says the sender is presenting a data item; `ready` says the receiver can accept it. While `valid=1` and `ready=0`, the sender must keep that item available and stable until acceptance.

| Clock edge | valid | ready | Data presented | Result |
| --- | --- | --- | --- | --- |
| 1 | 1 | 0 | A | A waits. |
| 2 | 1 | 0 | A | A still waits. |
| 3 | 1 | 1 | A | A transfers once. |
| 4 | 1 | 1 | B | B transfers once. |
| 5 | 0 | 1 | Irrelevant | No transfer. |

The receiver applies **backpressure** by lowering ready. In a correctly connected pipeline, that pressure propagates upstream as buffers fill.

In this switch, `ucie_sync_fifo` internally accepts a push only when not full. However, the switch parser reports ready continuously and does not receive the FIFO's full state. Consequently, an upstream sender can see acceptance while the full FIFO rejects the later push. This connection needs completion before ingress backpressure can be relied on.

### Credits

A credit is permission to use a defined amount of receive capacity. For a conceptual queue with four credits, a sender can consume four credits before it must wait for returns. The actual credit unit and rules must follow the selected interface and mode; a credit need not mean one 256-bit project word.

The Gameplan includes a TX credit manager. No standalone TX credit-manager RTL is present in the current repository. Ordinary FIFO ready signals do not substitute for a complete link credit protocol.

## Inside the adapter

The adapter has separate **TX**, or transmit, and **RX**, or receive, directions. Link control and software-visible registers coordinate their operation.

### Transmit path

The planned TX path prepares traffic for the link:

![The source TX path contains a planned packetizer and credit manager, the existing CRC generator, and a planned PHY connection.](diagrams/06_tx.png)

*Figure 6. The source converts transactions into link traffic. The CRC computation block exists, while its placement into a common packet format and the surrounding transmit functions remain to be integrated.* [Open scalable diagram](diagrams/06_tx.svg).

A packetizer must define which fields carry the transaction, how a larger message spans transfers, and how the receiver reconstructs it. The CRC generator computes check bits; surrounding logic must place them into the selected format.

The repository contains `ucie_crc_gen.sv`, a combinational block with a 1024-bit `data_in` and 16-bit `crc_out`. It has no clock and does not append a CRC to a packet itself. Its comments refer to specification Section 3.6 and Appendix B. A complete TX packetizer and credit manager are not present here.

### Receive path

[UCIe_rx_path.sv](../UCIe_rx_path.sv) connects a standalone receive skeleton:

![The RX parser feeds integrity checks. Good flits enter a sequence-tagged FIFO; errors trigger a retry request. Planned CDC and protocol delivery lead to the destination memory system.](diagrams/07_rx.png)

*Figure 7. Follow the good-flit path downward and the error branch to the right. The asynchronous FIFO crosses clock domains before the planned protocol bridge delivers a transaction to the NoC.* [Open scalable diagram](diagrams/07_rx.svg).

The parser's default bring-up layout differs from the switch header:

| Bits | RX skeleton interpretation |
| --- | --- |
| `[255:248]` | Type |
| `[247:232]` | Sequence number |
| `[231:200]` | Header |
| `[15:0]` | CRC field |

Its `payload_o` carries the entire original flit, including those fields. The middle bits have no additional field extraction in this parser. Its format and boundary checks are placeholders. Sending a switch-formatted word directly into this parser does not establish a shared transaction format: the parsers assign different meanings to overlapping bits.

The error detector combines CRC, format, and boundary errors. Its three-bit error code is `{boundary_error, format_error, crc_error}`, so `3'b001` indicates a CRC error.

The retry skeleton captures a sequence number when it observes an error in its idle state, pulses a retry request, and returns to idle. A complete retry mechanism also needs remote coordination, retained transmit data, acknowledgments, and rules for repeated errors and replay. A retry pulse alone cannot recover data.

Despite its name, `UCIe_reorder_fifo.sv` currently preserves arrival order and stores a sequence tag alongside each flit. It does not sort entries or wait for a missing sequence number.

### CRC and error recovery

**CRC** means Cyclic Redundancy Check. The sender calculates check bits from the protected data; the receiver calculates them again and compares the result with the received check bits. A mismatch indicates corruption. CRC does not repair data or provide cryptographic authentication.

For an illustrative error case, a receiver detects corruption associated with sequence 17 and requests recovery. A complete transmitter-side retry mechanism must retain enough information to replay the affected traffic according to the protocol. Successful recovery must also preserve the required delivery order and avoid duplicate delivery. These are integration requirements beyond the current retry skeleton.

### Link management

Before normal transfer, the endpoints must establish that their connection is usable and resolve relevant operating parameters. **Link training** prepares the physical connection. Adapter link management coordinates higher-level operating state and protocol choices.

The Gameplan includes an RDI controller and sideband handling. Standalone implementations of those blocks are not present here. The switch's `ucie_link_monitor` only observes `link_up` and derives a disabled-port mask; it is not a PHY training controller or a complete adapter link state machine.

## Clocks resets and clock domain crossing

A clock domain contains logic timed by a particular clock. The planned NoC and UCIe link can use different clocks. Moving data between unrelated clocks requires **CDC**, or clock domain crossing, logic.

An asynchronous FIFO is a common solution for a stream: the writer and reader use their own clocks, and synchronized pointer information tracks available space and data. Gray-coded pointers reduce the number of changing bits during pointer updates, but a correct implementation also requires suitable synchronization and timing constraints.

The switch's `ucie_sync_fifo` is synchronous and uses one clock. It cannot serve as an asynchronous FIFO. The Gameplan marks the link-to-NoC asynchronous FIFO and write buffer as future work.

The switch also exposes `clk` and `cfg_clk`. Configuration signals and status pass directly between their domains without a CDC bridge. For initial simulation, drive these inputs from the same clock. Independent clocks need a defined crossing mechanism and reset strategy.

`rst_n` denotes an active-low reset: a value of zero asserts reset. The switch's `cfg_rst_n` separately resets its configuration logic. Reset deassertion must be handled appropriately in every clock domain when integrating the design.

## Registers and software control

A **CSR**, or Control and Status Register, lets software configure hardware or inspect its state. Routing entries and link controls affect behavior; status registers report conditions such as a full FIFO or an error.

The switch CSR block and adapter CSR block are separate register spaces with different interfaces. Their offsets must be interpreted relative to the correct block.

### Switch registers

`ucie_switch_csr`, inside `UCIe_switch_top.sv`, exposes a simplified APB-style interface. The following are byte offsets separated by four bytes:

| Offset | Register | Purpose |
| --- | --- | --- |
| `0x000` | `PORT_ENABLE` | Stores a software enable mask; currently not connected to link-monitor disable control. |
| `0x004` | `PORT_STATUS` | Reads the disabled-port mask. A set bit means disabled. |
| `0x008` | `ING_FIFO_FULL` | Reads ingress full flags. |
| `0x00C` | `EGR_FIFO_FULL` | Reads egress full flags. |
| `0x010` | `RT_ADDR` | Selects a destination ID. |
| `0x014` | `RT_WDATA` | Holds the output-port mask to write. |
| `0x018` | `RT_RDATA` | Reads the selected route. |
| `0x01C` | `RT_WE` | Bit 0 requests a routing-table write; the strobe self-clears. |

For the earlier example, the intended programming sequence is:

```text
write 0x010 = 0x0000002A   select destination 0x2A
write 0x014 = 0x00000004   select output port 2
write 0x01C = 0x00000001   request the update
read  0x018                inspect the selected route
```

Use a common clock for the current configuration and datapath interfaces. Allow the write strobe to reach the routing table before checking readback. The CSR block registers its read data while asserting ready continuously, so APB read timing needs validation before connection to a host. The address decoder uses only `paddr[4:2]`, causing higher addresses to alias these offsets.

### Adapter registers

[UCIe_csr_pkg.sv](../adapter_csr_block/UCIe_csr_pkg.sv) defines the adapter offsets, which follow the UCIe 1.0 specification. [UCIe_adapter_csr_block.sv](../adapter_csr_block/UCIe_adapter_csr_block.sv) connects the register groups using direct read/write enables, a 12-bit address, and 32-bit data; it does not expose the switch's APB ports.

The specification puts these registers in two separate places, so the block has two address spaces. The `csr_dvsec_sel` input picks one:

- `csr_dvsec_sel = 0`: the **D2D Adapter registers**, the first 4KB of the D2D/PHY register block (specification section 7.5.3). In a real system software reaches them through memory-mapped I/O.
- `csr_dvsec_sel = 1`: the **UCIe Link DVSEC** registers (section 7.5.1). In a real system they sit in PCIe configuration space.

The same offset reaches a different register in each space. For example, `0x010` is Uncorrectable Error Status in the D2D space and Link Control in the DVSEC space.

D2D Adapter registers (`csr_dvsec_sel = 0`):

| Offsets | Group | Purpose |
| --- | --- | --- |
| `0x000` through `0x00C` | Block header | Vendor ID, register block type 0 (D2D/PHY), version 0, and block length `0x2000` at `0x008`. |
| `0x010`, `0x014`, `0x018` | Uncorrectable error status, mask, and severity | Records uncorrectable errors and classifies them as fatal or non-fatal. |
| `0x01C`, `0x020` | Correctable error status and mask | Records correctable errors. A masked correctable error does not set its status bit. |
| `0x024` through `0x02C` | Header logs 1 and 2 | Records error context, including the first fatal error. |
| `0x030` | Error and link testing control | Stores test and CRC-injection controls. |
| `0x034` through `0x050` | Parity logs 0 to 3 | Records parity errors. Logs 2 and 3 are for four-module adapters, so they read as 0 here. |
| `0x054` through `0x060` | Adapter capability logs | Stores the advertised and finalized adapter capabilities. |
| `0x064` through `0x070` | CXL capability logs | Stores the advertised and finalized CXL capabilities. |

UCIe Link DVSEC registers (`csr_dvsec_sel = 1`):

| Offsets | Group | Purpose |
| --- | --- | --- |
| `0x00C` | Link capability | Reports capability inputs. |
| `0x010` | Link control | Stores requested mode, width, speed, training, and related controls. |
| `0x014` | Link status | Reports hardware state and records link events. Its error bits follow the D2D mask and severity registers. |
| `0x018` | Notification control | Link event notification control in bits `[15:0]`; error notification control (specification offset `0x1A`) in bits `[31:16]`. |

The PCIe DVSEC header registers (`0x000` through `0x008`) are not implemented.

A **sticky** status bit stays set after an event so software can observe it later. **Write one to clear**, also called W1C or RW1C, means writing a one clears the corresponding stored bit; writing zero leaves it unchanged. If hardware reports an event in the same cycle that software clears the bit, the bit stays set, so no event is lost.

[csr_tb/](../csr_tb/) is a self-checking testbench for this block. It checks every register's reset value at its specification offset, read/write and write-one-to-clear behavior, masks and severity, the capability logs, and that the two address spaces stay separate. Run it with `make -C csr_tb test`.

The adapter register block provides `irq_link_event` and `irq_link_error` outputs. Connecting these to a system interrupt controller remains an integration task. Its configuration and hardware-status ports also need connections to the actual adapter and PHY logic. Register storage alone does not create those functions.

## The RTL file map

Read the smaller building blocks before tracing the top-level wiring. Filenames and module names are case-sensitive.

| File | Main module or content | What to learn from it |
| --- | --- | --- |
| [UCIe_sync_FIFO.v](../UCIe_sync_FIFO.v) | `ucie_sync_fifo` | FIFO storage, head peek, pointers, and full/empty detection. |
| [UCIe_routing_table.v](../UCIe_routing_table.v) | `ucie_routing_table` | Destination lookup and route programming. |
| [UCIe_arbiter_rr.v](../UCIe_arbiter_rr.v) | `ucie_arbiter_rr` | One-hot grants and rotating priority. |
| [UCIe_crossbar.v](../UCIe_crossbar.v) | `ucie_crossbar` | Data selection, registered outputs, and consumption signals. |
| [UCIe_switch_top.sv](../UCIe_switch_top.sv) | `ucie_switch_top` and local helper modules | How the switch blocks connect. Includes its parser, formatter, link monitor, and CSR logic. |
| [UCIe_switch_top.v](../UCIe_switch_top.v) | Alternative `ucie_switch_top` and helper stubs | A separate structural version with a different configuration interface. |
| [ucie_crc_gen.sv](../ucie_crc_gen.sv) | `ucie_crc_gen` | A combinational CRC network. |
| [tb_top.cpp](../tb_top.cpp) | Verilator testbench | Exercises the CRC generator only. |
| [UCIe_rx_flitparser.sv](../UCIe_rx_flitparser.sv) | `UCIe_rx_flitparser` | RX field extraction and placeholder checks. |
| [UCIe_rx_crc_check.sv](../UCIe_rx_crc_check.sv) | `UCIe_rx_crc_check` | Intended CRC comparison wrapper; its generator connection needs repair. |
| [UCIe_rx_error_detect.sv](../UCIe_rx_error_detect.sv) | `UCIe_rx_error_detect` | Error aggregation and error-code bits. |
| [UCIe_retry_handler.sv](../UCIe_retry_handler.sv) | `UCIe_retry_handler` | A small retry-request state machine. |
| [UCIe_reorder_fifo.sv](../UCIe_reorder_fifo.sv) | `UCIe_reorder_fifo` | FIFO storage of data and sequence tags; contains an extra `endmodule`. |
| [UCIe_rx_path.sv](../UCIe_rx_path.sv) | `UCIe_rx_path` | The standalone RX skeleton and its integration points. |
| [adapter_csr_block](../adapter_csr_block/) | Package, wrapper, and four register groups | Adapter configuration, link state, error, and capability registers. |

Both switch top files declare `ucie_switch_top` and overlapping helper names. Select one version in a build; do not compile every `.v` and `.sv` file together. Some `.v` files also use SystemVerilog constructs, so use a tool configuration that supports them.

## Current implementation status

The README and Gameplan describe the target system. The status below describes the checked-in sources reviewed for this guide.

| Area | Present state |
| --- | --- |
| Switch FIFO, routes, arbiter, and crossbar | Behavioral RTL is present and connected in the `.sv` top. End-to-end correctness still needs simulation. |
| Switch parser and formatter | Present with a custom header and simplified interface. Ingress backpressure and output stall behavior need work. |
| Link monitor and switch software control | Monitor present; its `sw_port_dis` input is left unconnected. The stored `PORT_ENABLE` value does not drive it. |
| CRC generator | Standalone combinational implementation with an existing C++ smoke test. |
| RX chain | Skeleton present; build errors and pipeline integration issues remain. |
| Adapter CSRs | Register package, wrapper, configuration, link state, error, and status modules present as a separate block. |
| TX packetizer, TX credit manager, full RDI controller, and sideband encoder/decoder | Planned in the reference architecture; standalone RTL is absent from this repository. |
| PHY, TileLink bridge, DMA, NoC, memory controllers, and coherence integration | System context or future integration work; implementations are absent here. |
| Asynchronous FIFO and receive write buffer | Planned; RTL is absent here. |

### RX integration issues

`UCIe_reorder_fifo.sv` ends with an extra `endmodule`, which prevents RX compilation. Beyond that syntax issue, the CRC wrapper instantiates ports named `data_i` and `crc_o`, while the generator declares `data_in` and `crc_out`. The wrapper's default protected-data slice is 240 bits, while the generator input is 1024 bits. Connecting them correctly also requires an explicit choice of protected bytes, bit order, and padding.

Each registered RX stage adds delay. Its data, sequence number, error flags, and valid signal must continue to describe the same flit. The current wrapper forwards parser data and metadata directly to later stages without matching all intervening valid/error delays. Consecutive flits therefore need an alignment review. The FIFO's `push_ready_o` also does not propagate back to the always-ready parser.

### Switch integration issues

Ingress readiness does not reflect FIFO space. Registered arbiter grants, crossbar outputs, and ingress-pop feedback also need to remain aligned with the correct FIFO head. Egress logic needs to account for capacity while transfers are in flight, and the formatter must preserve its held word during a stall. Verify these cases with a scoreboard before relying on sustained throughput or lossless forwarding.

The link monitor initializes a four-bit counter to `4'hF`; its code does not implement the four-cycle delay claimed in a comment. Its unconnected software-disable input must also be resolved before using the port-disable behavior.

For configuration, resolve the missing port-control connection, the read-response timing, and the clock crossings described above before treating the CSRs as a complete software interface.

## A first simulation

Start with the existing CRC test. It is small and independent of the incomplete switch and adapter integration. You need Verilator, a C++ compiler, and `make` available in your environment.

From the repository root:

```bash
mkdir -p waves
verilator --cc --exe --build --trace \
  --top-module ucie_crc_gen \
  ucie_crc_gen.sv tb_top.cpp
./obj_dir/Vucie_crc_gen
```

The testbench writes `waves/dump.vcd`, which can be opened in a waveform viewer such as GTKWave. Its current expected summary is:

```text
Results: 13 passed, 0 failed
```

These checks cover zero input, selected bit patterns, a padded input, bit-flip sensitivity, and combinational updates. They are smoke checks; most do not compare against independently computed reference values. Passing them does not establish complete CRC conformance or validate the RX chain.

To check syntax and elaboration of the `.sv` switch variant without running traffic:

```bash
verilator --lint-only --timing \
  --top-module ucie_switch_top \
  UCIe_switch_top.sv UCIe_sync_FIFO.v UCIe_routing_table.v \
  UCIe_arbiter_rr.v UCIe_crossbar.v
```

Lint checks source structure and can report suspicious code. A clean result does not establish correct transfer timing, arbitration, or backpressure. `tb_top.cpp` is not a switch testbench.

### Next verification exercises

1. **FIFO:** Push distinct values, stop when full, then pop them and check order. Exercise simultaneous push/pop and pointer wrap.
2. **Routing:** Program destination `0x2A` to mask `0100` and check lookup and readback. Check the reset route to port 0.
3. **Arbitration:** Keep multiple requests active and drive `grant_done` only for completed work. Check that grants are one-hot and waiting requesters receive service.
4. **Switch:** Use uniquely numbered flits and a scoreboard that compares accepted inputs with expected outputs. Exercise competing inputs, concurrent independent outputs, long output stalls, and FIFO-full conditions. Check for loss, duplication, misrouting, and unstable stalled data.
5. **RX:** After resolving build and format issues, send consecutive flits with different sequence numbers and injected errors. Check that each result and retry request refers to the correct input.

For any simulation, distinguish a signal being asserted from a transfer being accepted. Count accepted transfers at the documented interface boundary.

## Common questions

**Why have both an adapter and a switch?** The adapter manages its die-to-die link functions. The switch chooses among paths to several destinations. A point-to-point system can use adapters without a central switch.

**Does UCIe automatically provide cache coherence?** Coherence depends on the transported protocol and the complete system implementation. This project's routing fabric does not implement cache coherence by itself.

**Does a good CRC guarantee a completed memory write?** CRC checks integrity of the protected data. Successful memory completion additionally depends on routing, protocol handling, destination acceptance, and required responses.

**Is retry the same as retraining?** Retry retransmits traffic under the relevant recovery rules. Retraining reestablishes or adjusts link operation. An error does not make these actions interchangeable.

**Does the RX reorder FIFO reorder traffic?** The current implementation stores sequence tags but outputs entries in arrival order. Its name describes an intended direction for development.

**Where should a new developer begin?** Run the CRC example, read the synchronous FIFO, then trace destination lookup, arbitration, and crossbar selection through the `.sv` switch wrapper. Keep the implementation-status section nearby while following the larger architecture.

## References for further reading

- [Project README](../README.md): original system, switch, and adapter diagrams.
- [Visual walkthrough PDF](UCIe_Visual_Walkthrough.pdf): seven illustrated pages covering the system, layers, transfer, switch, flow control, TX, and RX. The editable diagram generator is [generate_diagrams.py](diagrams/generate_diagrams.py); run it with Python and Pillow to regenerate the SVGs, PNGs, and PDF.
- [UCIe Gameplan](../UCIe%20Gameplan.pdf): the three architectural phases, including planned CDC and receive buffering.
- [Local UCIe 1.0 specification](../UCIe_Specification_rev1p0_final_2022Jul26_public_clean.pdf): Section 1.1 for layers, Chapters 2 and 3 for protocol/adapter behavior, Section 3.6 and Appendix B for CRC, Section 3.7 for retry, and Chapter 8 for internal interfaces.
- [UCIe introductory Q&A](https://www.uciexpress.org/post/introduction-to-ucie-webinar-q-a-recap): background on link initialization, sideband, and physical connectivity.
- [OpenTitan TileLink-UL documentation](https://opentitan.org/book/hw/ip/tlul/): an implementation reference for basic A-channel requests and D-channel responses. The project's full TileLink-C mapping requires the applicable TileLink specification and coherence rules.
