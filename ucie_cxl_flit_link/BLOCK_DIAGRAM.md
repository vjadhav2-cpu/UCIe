# Implemented CXL flit link: module block diagrams

These diagrams describe the RTL in this folder. A is endpoint 0 (Downstream
Port, DP), and B is endpoint 1 (Upstream Port, UP). Each endpoint has two FDI
protocol interfaces of one CXL stack (Stack 0): protocol index 0 is CXL.io and
index 1 is CXL.cachemem. The protocol layers are testbench bus functional
models (`tb/link_harness.svh`); they supply CXL flits and drive the FDI state
handshakes but are not a CXL device.

`u_name` is an RTL instance name; the name below it is its module type.
`A.u_name` means `gen_endpoint[0].u_name` and `B.u_name` means
`gen_endpoint[1].u_name`, both inside `ucie_cxl_flit_link_top`.

## 1. Two chiplets and the channels between them

```text
                       ucie_cxl_flit_link_top

        CHIPLET A / endpoint 0 (DP)             CHIPLET B / endpoint 1 (UP)
   +------------------+------------------+  +------------------+------------------+
   | CXL.io BFM       | CXL.cachemem BFM |  | CXL.io BFM       | CXL.cachemem BFM |
   +--------+---------+--------+---------+  +--------+---------+--------+---------+
            | FDI [0]          | FDI [1]             | FDI [0]          | FDI [1]
            v                  v                     v                  v
   +-------------------------------------+  +-------------------------------------+
   | A.u_arbmux  ucie_arbmux             |  | B.u_arbmux  ucie_arbmux             |
   |   two vLSMs, ALMP engine, FDI state |  |   two vLSMs, ALMP engine, FDI state |
   | A.u_data    ucie_adapter_datapath   |  | B.u_data    ucie_adapter_datapath   |
   |   per-protocol queues, arbiter,     |  |   per-protocol queues, arbiter,     |
   |   codec, RX demultiplexer           |  |   codec, RX demultiplexer           |
   | A.u_ctrl    ucie_adapter_ctrl       |  | B.u_ctrl    ucie_adapter_ctrl       |
   |   capability exchange, Adapter LSM  |  |   capability exchange, Adapter LSM  |
   +------------------+------------------+  +------------------+------------------+
                      | RDI                                    | RDI
   +------------------v------------------+  +------------------v------------------+
   | A.u_phy  ucie_phy_model             |  | B.u_phy  ucie_phy_model             |
   |   u_ltsm ucie_phy_ltsm (training)   |  |   u_ltsm ucie_phy_ltsm (training)   |
   +-------------------------------------+  +-------------------------------------+

     A.u_phy TX --> [A.u_mainband: data+valid+clock on, 2 clocks] --> B.u_phy RX
     A.u_phy RX <-- [B.u_mainband: data+valid+clock on, 2 clocks] <-- B.u_phy TX
     Sideband: one link per direction, shared by u_ctrl and u_phy (section 4)
```

The “UCIe Adapter” is `u_arbmux`, `u_data`, and `u_ctrl` together; there is no
wrapper module. `u_arbmux` is the CXL ARB/MUX and is the Protocol Layer of the
Adapter LSM in `u_ctrl`. The two PHY models train the link and agree RDI
state changes with sideband messages. Apart from the sideband and mainband there
is no connection between the chiplets; the mainband channel also tells whether the
sender's forwarded clock runs. All clocked modules
share `clk` and active-low `rst_n`.

Mainband carries CXL.io flits, CXL.cachemem flits, and ARB/MUX Link Management
Packets (ALMPs), in UCIe Format 4 (256B) or, after a 68B negotiation, Format 2.
Sideband carries capability exchange,
`LinkMgmt.Adapter0.*` state messages, the PHYs' `LinkMgmt.RDI.*`
state messages, and their training messages.

## 2. Inside one adapter: data path

```text
        CXL.io BFM (FDI [0])                 CXL.cachemem BFM (FDI [1])
      TX |              ^ RX                TX |              ^ RX
         v              |                      v              |
  +------------------------------------------------------------------------+
  | u_data : ucie_adapter_datapath                                         |
  |                                                                        |
  |  gen_tx[0]                          gen_tx[1]                          |
  |  +----------------------+           +----------------------+           |
  |  | assemble 4 beats     |           | assemble 4 beats     |           |
  |  | PID must be 01 (io)  |           | PID must be 10 (cm)  |           |
  |  +----------+-----------+           +----------+-----------+           |
  |             v                                  v                       |
  |  +----------------------+           +----------------------+           |
  |  | u_txq ucie_sync_fifo |           | u_txq ucie_sync_fifo |           |
  |  | 4 x 2048-bit protocol|           | 4 x 2048-bit protocol|           |
  |  | flits (unformatted)  |           | flits (unformatted)  |           |
  |  +----------+-----------+           +----------+-----------+           |
  |             |      ALMP bytes from u_arbmux    |                       |
  |             v              v                   v                       |
  |  +------------------------------------------------------------+       |
  |  | arbiter: ALMP first, then weighted round robin io/cachemem  |       |
  |  | owner locked from first presented beat to fourth accepted   |       |
  |  +------------------------------+-----------------------------+       |
  |                                 v                                      |
  |  +------------------------------------------------------------+       |
  |  | u_codec : ucie_flit_codec (TX half)                         |       |
  |  | tx_base(): PID, Stack 0, reserved bits/bytes; CRC0 + CRC1   |       |
  |  +------------------------------+-----------------------------+       |
  |                                 v  RDI TX: 4 x 512-bit beats           |
  |                                                                        |
  |                                 ^  RDI RX: 4 x 512-bit beats           |
  |  +------------------------------+-----------------------------+       |
  |  | assemble 4 beats; u_codec RX half: CRC0/CRC1, Stack bit, PID |       |
  |  +----+-------------+--------------+---------------+-----------+       |
  |       | PID 01      | PID 10       | PID 11        | PID 00            |
  |       v             v              v               v                   |
  |  +-----------+ +-----------+  ALMP bytes 2..5   NOP: counted,          |
  |  | gen_rx[0] | | gen_rx[1] |  to u_arbmux       filtered               |
  |  | u_rxq     | | u_rxq     |                                           |
  |  | 4 x 2048  | | 4 x 2048  |                                           |
  |  +-----+-----+ +-----+-----+                                           |
  +--------|-------------|-------------------------------------------------+
           v             v
      FDI [0] RX     FDI [1] RX      (data/valid only; no receive ready)
```

TX queues hold complete protocol flits; formatting and CRC insertion happen at
the serializer from the queue head (or from the pending ALMP bytes), so the
same codec instance serves all three sources. The arbiter grants only at flit
boundaries, and an owner, once presented on RDI, stays fixed until all four
beats are accepted. RX checks the whole candidate before routing it; a bad CRC,
Stack 1 header, flit for a closed vLSM, or a full RX queue raises `fault_o` and
nothing is delivered.

The codec instance contains four CRC generators:

```text
  u_data.u_codec : ucie_flit_codec
  +-----------------------------------------------------------------+
  | owner flit --> tx_base(pid) --+--> u_tx0 : ucie_crc_gen --> CRC0 |
  |                               +--> u_tx1 : ucie_crc_gen --> CRC1 |
  | RX candidate ---------------+--> u_rx0 : ucie_crc_gen --> cmp 0  |
  |                             +--> u_rx1 : ucie_crc_gen --> cmp 1  |
  |                             +--> PID / Stack check, protocol view|
  +-----------------------------------------------------------------+
```

### 68B mode (Format 2)

The diagram above shows 256B mode. When negotiation selects Format 2, the same
queues and arbiter are used, and these blocks replace `u_codec` and the
four-beat serializer and assembler:

```text
  arbiter (one 64B payload per grant)
       |
       v
  +---------------------------------------------------------------+
  | u_tx68 : ucie_flit68_tx                                        |
  | {header 2B, payload 64B, CRC 2B} --> shift by carry_len --> OR |
  |                     carry (tail of previous flit) -------------^
  | no flit ready: PDS header + zero padding, then 2 zero beats    |
  +-------------------------------+-------------------------------+
                                  v  RDI TX: packed 64B beats

                                  ^  RDI RX: packed 64B beats
  +-------------------------------+-------------------------------+
  | u_rx68 : ucie_flit68_rx                                        |
  | held bytes + new beat --> first 68B: CRC, Stack, PID, payload  |
  | next header is a PDS: drop padding, consume 2 zero beats       |
  +-------------------------------+-------------------------------+
                                  v
       same PID demultiplexer, RX queues and ALMP path as 256B mode
```

Each 68B flit is one FDI beat and uses the low 64 bytes of a queue entry. Each
block contains one `ucie_crc_gen`.

With Retry negotiated, `u_retry` sits between the arbiter and the packer, and
behind the unpacker:

```text
  arbiter --new flit--> u_retry : ucie_flit68_retry --flit + header--> u_tx68
                        | sequence number, replay buffer (32 flits)
                        | order: replay, then new flit, then NOP with Ack/Nak
                        | Nak or timeout: close the stream, then replay from byte 0
                        ^
  u_rx68 --good flits / damage--+--next in order only--> PID demultiplexer
```

## 3. Inside one adapter: control

```text
   lp_state_req, lp_rx_active_sts, lp_stallack, lp_wake_req, lp_clk_ack,
   lp_linkerror (per protocol)                       |
                                                     v
  +-------------------------------------------------------------------+
  | u_arbmux : ucie_arbmux                                            |
  |  vLSM[io], vLSM[cm]: Reset, Active, Active.PMNAK, L1, L2, Retrain,|
  |                      LinkReset, Disabled, LinkError               |
  |  ALMP TX selection (status before request, io before cachemem)    |
  |  ALMP RX checks; PM entry (UP initiates, DP accepts or PMNAK)     |
  |  pl_state_sts, pl_rx_active_req, pl_stallreq, pl_wake_ack,        |
  |  pl_clk_req, pl_inband_pres/pl_protocol_vld (per protocol)        |
  +----+-----------------------------+--------------------------+-----+
       | upper_req, fault            | tx_open / tx_eligible /  | ALMP
       v                             | rx_open / discard        | valid/bytes
  +---------------------------+      v                          v
  | u_ctrl : ucie_adapter_ctrl|   u_data (section 2)        u_data
  |  capability exchange      |
  |  Adapter LSM via sideband |---- mb_tx_open, mb_rx_open, tx_block, abort --> u_data
  |  RDI request / LinkError  |---- rdi_state_req, rdi_linkerror --> u_phy
  |  timers, first error      |<--- rdi_state_sts, pl_inband_pres --- u_phy
  |  RDI clock/wake handshakes|---- lp_wake_req, lp_clk_ack --------> u_phy
  |                           |<--- pl_wake_ack, pl_clk_req --------- u_phy
  |  speed limit check        |<--- pl_speedmode, pl_lnk_cfg -------- u_phy
  +-------------+-------------+
                | adapter sideband packets (section 4)
```

Propagation is top-down for destructive states (Adapter LinkError, Disabled,
LinkReset force both vLSMs) and bottom-up for requests (the ARB/MUX resolves
the vLSM requests into one Adapter request: Disabled > LinkReset > exit >
PM when every enabled vLSM is in PM > Active).

## 4. Sideband: A to B (B to A is identical)

```text
   A.u_ctrl                          A.u_phy
   adapter messages                  PHY messages: training (u_ltsm) first,
                                     then RDI state request/response
   srcid 001b, dstid 101b            srcid 010b, dstid 110b
        | ^ ready/credit_return           | ^ ready
        v |                               v |
   +------------------------------------------------+
   | A.u_sideband : ucie_sideband_transport         |
   |  u_queue 2x128 --> alternating arbiter <-- PHY |
   |  stage0 -> stage1 (2 clocks)                   |
   +-----------------------+------------------------+
                           v packet + valid (one link)
   +------------------------------------------------+
   | B.u_router : ucie_sideband_router              |
   |  good parity and dstid 110b? ---- yes ---------+--> B.u_phy
   |  no: u_queue 8x128                             |
   |   pending --> pl_clk_req; waits for lp_clk_ack |
   |   when the RDI state is clock gated            |
   +-----------------------+------------------------+
                           v packet + valid
                       B.u_ctrl
```

`allow_i` pauses and `drop_i` discards adapter messages, `phy_allow_i` and
`phy_drop_i` do the same for PHY messages, and `xor_mask_i` corrupts
them. `credit_return_o` returns an adapter slot when its packet leaves the
queue; it is not a remote acknowledgment. The test injector (`sb_inject_*`)
delivers a packet to either router, so injected packets are routed like real ones.

## 5. Follow one CXL.io flit from A to B

1. The A CXL.io BFM supplies four 512-bit beats on FDI [0]; a beat transfers when
   `valid && irdy && trdy`. `trdy` for a new flit needs the io vLSM Active, no PM
   stall, no destructive request in progress, and queue space.
2. `A.u_data.gen_tx[0]` assembles the flit, checks PID `01b`, and pushes it into
   its TX queue.
3. When the RDI is Active, the mainband is open, and no ALMP is pending, the
   arbiter grants CXL.io (by weighted round robin if cachemem is also eligible).
   The codec formats the head flit and four beats leave on RDI; the queue entry is
   popped after the fourth accepted beat.
4. `A.u_mainband` delays each beat by two clocks into `B.u_phy`.
5. B assembles four beats, checks CRC0/CRC1 and the header, sees PID `01b`, and
   pushes the protocol view into the CXL.io RX queue if that vLSM's receiver is
   open.
6. B's FDI [0] presents four beats to the CXL.io BFM.

An ALMP follows steps 3–5 with PID `11b`; at B its bytes 2..5 go to
`B.u_arbmux` instead of an RX queue.

## 6. Complete RTL instance hierarchy

```text
ucie_cxl_flit_link_top
|
+-- gen_endpoint[0]  (A, DP)          gen_endpoint[1]  (B, UP): identical
    +-- u_ctrl       : ucie_adapter_ctrl
    +-- u_arbmux     : ucie_arbmux
    +-- u_data       : ucie_adapter_datapath
    |   +-- gen_tx[0].u_txq : ucie_sync_fifo  (CXL.io TX, 2048 bits x 4)
    |   +-- gen_tx[1].u_txq : ucie_sync_fifo  (cachemem TX, 2048 bits x 4)
    |   +-- u_codec  : ucie_flit_codec
    |   |   +-- u_tx0, u_tx1, u_rx0, u_rx1 : ucie_crc_gen
    |   +-- u_tx68   : ucie_flit68_tx  (u_crc : ucie_crc_gen)
    |   +-- u_rx68   : ucie_flit68_rx  (u_crc : ucie_crc_gen)
    |   +-- u_retry  : ucie_flit68_retry
    |   +-- gen_rx[0].u_rxq : ucie_sync_fifo  (CXL.io RX, 2048 bits x 4)
    |   +-- gen_rx[1].u_rxq : ucie_sync_fifo  (cachemem RX, 2048 bits x 4)
    +-- u_phy        : ucie_phy_model
    |   +-- u_ltsm   : ucie_phy_ltsm
    +-- u_mainband   : ucie_mainband_channel   (this endpoint -> peer)
    +-- u_sideband   : ucie_sideband_transport (this endpoint -> peer)
    |   +-- u_queue  : ucie_sync_fifo  (adapter TX messages, 128 bits x 2)
    +-- u_router     : ucie_sideband_router    (this endpoint's receiver)
        +-- u_queue  : ucie_sync_fifo  (adapter RX messages, 128 bits x 8)
```

In total there are **twelve FIFO instances** (four TX, four RX, two sideband TX,
two sideband RX) and
twelve CRC generators: eight in the two Format 4 codecs and four in the 68B
packers and unpackers. `ucie_flit_pkg.sv` is a
package of shared types and functions. The link-level testbenches
(`tb_capability`, `tb_state`, `tb_arbmux`, `tb_almp`, `tb_cxl_link`, `tb_flit68`, `tb_retry68`, `tb_rdi`) include
`tb/link_harness.svh`, which instantiates the top as `dut`.

## RTL navigation

| Block | Source |
| --- | --- |
| Top and endpoint wiring | [ucie_cxl_flit_link_top.sv](rtl/ucie_cxl_flit_link_top.sv) |
| Queues, arbiter, serializer, RX demultiplexer | [ucie_adapter_datapath.sv](rtl/ucie_adapter_datapath.sv) |
| vLSMs, ALMPs, FDI handshakes | [ucie_arbmux.sv](rtl/ucie_arbmux.sv) |
| Capability exchange, Adapter LSM, errors | [ucie_adapter_ctrl.sv](rtl/ucie_adapter_ctrl.sv) |
| Formatting and CRC checks | [ucie_flit_codec.sv](rtl/ucie_flit_codec.sv) |
| 68B packer and unpacker | [ucie_flit68_tx.sv](rtl/ucie_flit68_tx.sv), [ucie_flit68_rx.sv](rtl/ucie_flit68_rx.sv) |
| 68B retry engine | [ucie_flit68_retry.sv](rtl/ucie_flit68_retry.sv) |
| CRC calculation | [ucie_crc_gen.sv](rtl/ucie_crc_gen.sv) |
| FIFO implementation, reused for all twelve queues | [ucie_sync_fifo.v](rtl/ucie_sync_fifo.v) |
| PHY model: RDI states, training | [ucie_phy_model.sv](rtl/ucie_phy_model.sv), [ucie_phy_ltsm.sv](rtl/ucie_phy_ltsm.sv) |
| Mainband pipeline | [ucie_mainband_channel.sv](rtl/ucie_mainband_channel.sv) |
| Sideband transmit queue, arbiter, and pipeline | [ucie_sideband_transport.sv](rtl/ucie_sideband_transport.sv) |
| Sideband receive router and queue | [ucie_sideband_router.sv](rtl/ucie_sideband_router.sv) |
| Shared definitions | [ucie_flit_pkg.sv](rtl/ucie_flit_pkg.sv) |

See the [implementation README](README.md) for supported behavior and the
[test results](TEST_RESULTS.md) for verification coverage.
