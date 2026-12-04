# Implemented CXL flit link: module block diagrams

These diagrams describe the RTL in this folder. A is endpoint 0 (DP/host), and B
is endpoint 1 (UP/device). Each endpoint can send and receive at the same time.
The protocol sources and checkers are simulation code in `tb_cxl_link.sv`;
they supply CXL flits rather than implementing a complete CXL device.

In the diagrams, `u_name` is an RTL instance name and the name below it is its
module type. `A.u_name` means `gen_endpoint[0].u_name`; `B.u_name` means
`gen_endpoint[1].u_name`, both inside `ucie_cxl_flit_link_top`.

## 1. Two chiplets and the channels between them

```text
                 ucie_cxl_flit_link_top

       CHIPLET A / endpoint 0                  CHIPLET B / endpoint 1
     +-------------------------+             +-------------------------+
     | CXL source and checker  |             | CXL source and checker  |
     |     (testbench)         |             |     (testbench)         |
     +-------------------------+             +-------------------------+
             | TX     ^ RX                           | TX     ^ RX
             v        |          FDI                 v        |
     +-------------------------+             +-------------------------+
     |      UCIe Adapter A     |             |      UCIe Adapter B     |
     |                         |             |                         |
     | A.u_data                |             | B.u_data                |
     | ucie_adapter_datapath   |             | ucie_adapter_datapath   |
     |  - TX FIFO: u_tx        |             |  - TX FIFO: u_tx        |
     |  - RX FIFO: u_rx        |             |  - RX FIFO: u_rx        |
     |  - codec: u_codec       |             |  - codec: u_codec       |
     |                         |             |                         |
     | A.u_ctrl                |<--sideband->| B.u_ctrl                |
     | ucie_adapter_ctrl       |   see #3    | ucie_adapter_ctrl       |
     +-------------------------+             +-------------------------+
             | TX     ^ RX                           | TX     ^ RX
             v        |          RDI                 v        |
     +-------------------------+             +-------------------------+
     | A.u_phy                 |             | B.u_phy                 |
     | ucie_phy_model          |             | ucie_phy_model          |
     |        TX / RX          |             |        TX / RX          |
     +-------------------------+             +-------------------------+

     A.u_phy.TX ----> [ A.u_mainband ] --------------------> B.u_phy.RX
                        ucie_mainband_channel
                        512-bit data + valid, 2 clocks

     A.u_phy.RX <-------------------- [ B.u_mainband ] <---- B.u_phy.TX
                                       ucie_mainband_channel
                                       512-bit data + valid, 2 clocks
```

“UCIe Adapter” groups `u_data` and `u_ctrl`; it is not an additional wrapper
module. Each `u_phy` is one instance with both TX and RX ports. The channel
connections drawn below the boxes connect those same PHY instances.

FDI is the protocol-to-adapter interface. RDI is the adapter-to-PHY interface.
Mainband carries formatted CXL flits; sideband carries startup and link-management
messages. Sideband transport is instantiated separately from `u_phy` in this RTL.
All clocked modules share `clk` and active-low `rst_n`.

## 2. Inside one UCIe adapter: every data-path block

This structure exists in both A and B. Follow TX downward and RX upward.
Assembly registers and beat selectors are logic inside `u_data`, not separate
module instances. The codec's TX and RX functions are shown separately below,
but they belong to the same `u_codec` instance.

```text
                          CXL protocol testbench
                        TX |                 ^ RX
                           | 512 bits/beat   |
                      FDI  v                 |  FDI
  +-----------------------------------------------------------------------+
  | UCIe Adapter                                                          |
  |                                                                       |
  |  u_data : ucie_adapter_datapath                                        |
  |  +-----------------------------+   +-----------------------------+    |
  |  | Assemble 4 accepted beats   |   | Select 4 output beats       |    |
  |  | tx_partial / tx_collect     |   | rx_head / rx_emit           |    |
  |  | 512 bits x 4 -> 2048 bits   |   | 2048 bits -> 512 bits x 4   |    |
  |  +--------------+--------------+   +--------------+--------------+    |
  |                 |                                 ^                   |
  |                 v                                 |                   |
  |  +-----------------------------+   +-----------------------------+    |
  |  | u_codec: TX function        |   | u_rx : ucie_sync_fifo       |    |
  |  | ucie_flit_codec             |   | RX FIFO                     |    |
  |  | Format header + reserved    |   | 4 entries x 2048 bits       |    |
  |  | bytes; insert CRC0 / CRC1   |   | Checked protocol-view flits |    |
  |  +--------------+--------------+   +--------------+--------------+    |
  |                 |                                 ^                   |
  |                 v                                 | good data flit    |
  |  +-----------------------------+   +-----------------------------+    |
  |  | u_tx : ucie_sync_fifo       |   | u_codec: RX function        |    |
  |  | TX FIFO                     |   | ucie_flit_codec             |    |
  |  | 4 entries x 2048 bits       |   | Check CRC0/CRC1 and header; |    |
  |  | Complete formatted flits    |   | restore protocol view      |    |
  |  +--------------+--------------+   +--------------+--------------+    |
  |                 |                                 ^                   |
  |                 v                                 |                   |
  |  +-----------------------------+   +-----------------------------+    |
  |  | Select 4 accepted TX beats  |   | Assemble 4 valid RX beats   |    |
  |  | tx_head / tx_emit           |   | rx_partial / rx_collect     |    |
  |  | 2048 bits -> 512 bits x 4   |   | 512 bits x 4 -> 2048 bits   |    |
  |  +--------------+--------------+   +--------------+--------------+    |
  |                 |                                 ^                   |
  |                 |         RDI mainband            |                   |
  |                                                                       |
  |  u_ctrl : ucie_adapter_ctrl                                            |
  |    active_o ------> u_data.active_i                                    |
  |    datapath_fault_i <------ u_data.fault_o                             |
  |    FDI state / receiver activation <----> protocol testbench            |
  |    RDI state request / status      <----> u_phy                         |
  |    Sideband messages               <----> transports (diagram #3)      |
  +-----------------------------------------------------------------------+
                    |                                 ^
                    v                                 |
             +------------------------------------------------+
             | u_phy : ucie_phy_model                          |
             |      TX                                RX      |
             +------------------------------------------------+
                    |                                 ^
                    v                                 |
           Local u_mainband                  Peer u_mainband
                    |                                 ^
                    v                                 |
               To peer PHY                       From peer PHY
```

The four-entry FIFO depths are defaults, selected by `FIFO_DEPTH`. Each entry
holds one whole 256-byte flit, so each TX or RX FIFO holds 1 KiB by default.
Partial-flit assembly registers provide additional storage before the FIFOs.

The shared codec contains all four CRC modules shown here:

```text
  u_data.u_codec : ucie_flit_codec (one instance per endpoint)
  +------------------------------------------------------------------+
  | TX candidate --> formatting --> u_tx0 : ucie_crc_gen --> CRC0      |
  |                            +--> u_tx1 : ucie_crc_gen --> CRC1      |
  |                     Insert both CRCs --> formatted --> u_tx FIFO  |
  |                                                                  |
  | RX candidate ----------------> u_rx0 : ucie_crc_gen --> compare 0  |
  |              +---------------> u_rx1 : ucie_crc_gen --> compare 1  |
  |              +---------------> header / NOP check                 |
  |                     Checks pass --> canonical --> u_rx FIFO       |
  +------------------------------------------------------------------+
```

CRC0 covers the first 128 bytes. CRC1 covers bytes 128–241 with zero padding
for the CRC generator. A good adapter NOP is counted and filtered. A bad CRC
or unsupported header raises `fault_o` and does not enter the RX FIFO.

## 3. Sideband: both directions and both FIFOs

Sideband packets are 128 bits: 64 bits of header and 64 bits of data. Each
direction has its own `ucie_sideband_transport` and its own queue.

```text
              A -> B                                  B -> A

          A.u_ctrl                                B.u_ctrl
          |      ^                                |      ^
   packet |      | ready /                 packet |      | ready /
  + valid |      | credit_return           + valid |      | credit_return
          v      |                                v      |
 +-----------------------------------+   +-----------------------------------+
 | A.u_sideband                      |   | B.u_sideband                      |
 | ucie_sideband_transport           |   | ucie_sideband_transport           |
 |                                   |   |                                   |
 | +-------------------------------+ |   | +-------------------------------+ |
 | | u_queue : ucie_sync_fifo       | |   | | u_queue : ucie_sync_fifo       | |
 | | 2 entries x 128 bits          | |   | | 2 entries x 128 bits          | |
 | +---------------+---------------+ |   | +---------------+---------------+ |
 |                 |                 |   |                 |                 |
 |                 v                 |   |                 v                 |
 |         +---------------+         |   |         +---------------+         |
 |         | stage0        |         |   |         | stage0        |         |
 |         +-------+-------+         |   |         +-------+-------+         |
 |                 |                 |   |                 |                 |
 |                 v                 |   |                 v                 |
 |         +---------------+         |   |         +---------------+         |
 |         | stage1        |         |   |         | stage1        |         |
 |         +-------+-------+         |   |         +-------+-------+         |
 +-----------------|-----------------+   +-----------------|-----------------+
                   | packet + valid                        | packet + valid
                   v                                       v
               B.u_ctrl                                A.u_ctrl
```

After the queue is consumed, two pipeline stages carry the packet to the peer.
`allow_i` can pause local queue consumption. `ready_o` reports queue acceptance
capacity, and `credit_return_o` returns a local slot when the packet leaves that
queue. This credit return is not a remote acknowledgment or a CXL data credit.
Drop and XOR controls allow the testbench to inject transport faults.

The controllers exchange capabilities, negotiate the supported format, enter
Active, and coordinate LinkError. Their `active_o` signals enable the data paths.
An RX CRC fault reaches the controller through `fault_o`; the controller latches
the error, stops normal traffic, and notifies the peer through sideband. There is
no retry/replay buffer in this implementation.

## 4. Follow one CXL flit from A to B

1. The A testbench source supplies four 512-bit FDI beats. A beat transfers at a
   rising clock edge when `fdi_lp_valid_i && fdi_lp_irdy_i && fdi_pl_trdy_o`.
2. A's `u_data` assembles those beats into a 2048-bit (256-byte) candidate.
   `u_codec` formats the adapter-owned fields and inserts two CRCs. The complete
   formatted flit enters **A's TX FIFO** (`A.u_data.u_tx`).
3. A's `tx_emit` logic selects four 512-bit beats from the FIFO head. Each RDI TX
   beat transfers when `rdi_lp_valid_o && rdi_lp_irdy_o && rdi_pl_trdy_i`.
   The FIFO entry is popped only after the fourth accepted beat.
4. `A.u_phy` passes accepted beats into `A.u_mainband`. The channel delays each
   data/valid pair by two clocks and delivers it to `B.u_phy`.
5. `B.u_phy` supplies RDI RX data/valid to B's `u_data`. B assembles four valid
   beats; its `u_codec` checks the whole flit before allowing a push into
   **B's RX FIFO** (`B.u_data.u_rx`).
6. B's `rx_emit` logic sends four 512-bit FDI RX beats to the B checker. It pops
   the FIFO entry after the fourth beat. The checker compares the received
   protocol view with the expected flit.

The reverse transfer uses **B's TX FIFO → B.u_mainband → A's RX FIFO**.
Both directions operate independently. The receiving FDI and RDI interfaces
have data and valid only: there is no RX-ready signal or backpressure connection
across the channel. The protocol testbench consumes every valid RX beat. An RX
FIFO overflow is an error, not a request for the peer to pause.

```text
  A protocol --data/valid/irdy--> A adapter --data/valid/irdy--> A PHY
             <--trdy----------           <--trdy------------

  A PHY --data/valid--> A channel --data/valid--> B PHY
        -- no reverse ready signal across the channel --

  B PHY --data/valid--> B adapter --data/valid--> B protocol checker
                      (RX has no ready)
```

These serializers select 512-bit words; they do not model electrical lane
serialization. The PHY model provides readiness/state and TX acceptance gating.
`u_mainband` provides the fixed channel delay. Neither contains a FIFO instance.

## 5. Complete RTL instance hierarchy

```text
ucie_cxl_flit_link_top
|
+-- gen_endpoint[0]  (A)
|   +-- u_ctrl       : ucie_adapter_ctrl
|   +-- u_data       : ucie_adapter_datapath
|   |   +-- u_codec  : ucie_flit_codec
|   |   |   +-- u_tx0 : ucie_crc_gen
|   |   |   +-- u_tx1 : ucie_crc_gen
|   |   |   +-- u_rx0 : ucie_crc_gen
|   |   |   +-- u_rx1 : ucie_crc_gen
|   |   +-- u_tx     : ucie_sync_fifo  (TX, 2048 bits x 4)
|   |   +-- u_rx     : ucie_sync_fifo  (RX, 2048 bits x 4)
|   +-- u_phy        : ucie_phy_model
|   +-- u_mainband   : ucie_mainband_channel  (A -> B)
|   +-- u_sideband   : ucie_sideband_transport (A -> B)
|       +-- u_queue  : ucie_sync_fifo  (sideband, 128 bits x 2)
|
+-- gen_endpoint[1]  (B)
    +-- u_ctrl       : ucie_adapter_ctrl
    +-- u_data       : ucie_adapter_datapath
    |   +-- u_codec  : ucie_flit_codec
    |   |   +-- u_tx0 : ucie_crc_gen
    |   |   +-- u_tx1 : ucie_crc_gen
    |   |   +-- u_rx0 : ucie_crc_gen
    |   |   +-- u_rx1 : ucie_crc_gen
    |   +-- u_tx     : ucie_sync_fifo  (TX, 2048 bits x 4)
    |   +-- u_rx     : ucie_sync_fifo  (RX, 2048 bits x 4)
    +-- u_phy        : ucie_phy_model
    +-- u_mainband   : ucie_mainband_channel  (B -> A)
    +-- u_sideband   : ucie_sideband_transport (B -> A)
        +-- u_queue  : ucie_sync_fifo  (sideband, 128 bits x 2)
```

In total there are **six FIFO instances**: two TX, two RX, and two sideband.
There are two codec instances containing eight CRC-generator instances.
`ucie_flit_pkg.sv` supplies shared types, constants, and functions; it is a package,
not an instantiated block. `tb_cxl_link.sv` instantiates the top as `dut` and adds
sources/checkers. `tb_codec.sv` and `tb_sideband.sv` are separate unit testbenches.

## RTL navigation

| Block | Source |
| --- | --- |
| Top and endpoint wiring | [ucie_cxl_flit_link_top.sv](rtl/ucie_cxl_flit_link_top.sv) |
| Assembly, beat selection, TX/RX FIFO instances | [ucie_adapter_datapath.sv](rtl/ucie_adapter_datapath.sv) |
| Formatting and CRC checks | [ucie_flit_codec.sv](rtl/ucie_flit_codec.sv) |
| CRC calculation | [ucie_crc_gen.sv](rtl/ucie_crc_gen.sv) |
| FIFO implementation, reused for all six queues | [ucie_sync_fifo.v](rtl/ucie_sync_fifo.v) |
| Startup, state, and error control | [ucie_adapter_ctrl.sv](rtl/ucie_adapter_ctrl.sv) |
| PHY model | [ucie_phy_model.sv](rtl/ucie_phy_model.sv) |
| Mainband pipeline | [ucie_mainband_channel.sv](rtl/ucie_mainband_channel.sv) |
| Sideband queue and pipeline | [ucie_sideband_transport.sv](rtl/ucie_sideband_transport.sv) |
| Shared definitions | [ucie_flit_pkg.sv](rtl/ucie_flit_pkg.sv) |

See the [implementation README](README.md) for supported behavior and the
[test results](TEST_RESULTS.md) for verification coverage.
