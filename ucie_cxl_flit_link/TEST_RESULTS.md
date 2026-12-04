# Test results

Validation date: 2026-12-02. Simulator: Verilator 5.055 devel. All SV suites ran with `--assert` enabled; default fatal-on-warning behavior was retained.

Configuration: UCIe 1.0 Format 4, CXL.cachemem, Stack 0, CRC enabled, retry disabled; 512-bit beats, four beats per flit, four-entry TX/RX flit FIFOs, two-cycle mainband latency, common 100 MHz clock and common reset. The integration test uses a 64-clock timeout instead of the RTL's 800,000-clock default.

| Validation | Result |
| --- | --- |
| Saved CXL fixtures | 512 request/response frames independently decoded and golden wire frames verified. |
| Codec/CRC unit suite | 5 cases passed. |
| Sideband transport unit suite | 3 cases passed. |
| Integrated link, seed 1 | 41 cases passed. |
| Integrated link, seed 7 | 41 cases passed. |
| Integrated link, seed 42 | 41 cases passed. |
| Integrated link, seed 2026 | 41 cases passed. |
| RTL lint | Passed without warnings. |
| Waveform run, seed 1 | 41 cases passed; `build/cxl_flit_link.vcd` generated. |
| Reused FIFO and CRC generator | Byte-for-byte identical to the original repository files. |

The default regression has 172 passing case executions: 5 codec/CRC, 3 sideband, and 41 link cases for each of four seeds. The waveform run repeats seed 1 separately.

## Unit checks

The codec suite compares the CRC equations against an independent bit-serial calculation for 1,090 inputs: zero, all ones, all 1,024 single-bit inputs, and 64 pseudorandom inputs. It also checks 128 synthetic format/round-trip inputs, all 512 CXL golden fixtures, every bit position in the 256-byte wire frame (protected and reserved), and sideband field/parity behavior.

The sideband suite checks two-slot credit exhaustion/recovery, ordering under packet-consumption pauses, and reset flushing. The transport is packet-level and does not model serial PHY pins.

## Integrated cases

- `startup_and_idle`
- `single_A_to_B`
- `single_B_to_A`
- `full_duplex_256_flits`
- `random_gaps_and_TX_stalls`
- `TX_FIFO_saturation`
- `RDI_stall_at_beat_0`
- `RDI_stall_at_beat_1`
- `RDI_stall_at_beat_2`
- `RDI_stall_at_beat_3`
- `reset_after_TX_beat_0`
- `reset_after_TX_beat_1`
- `reset_after_TX_beat_2`
- `reset_after_TX_beat_3`
- `reset_after_RX_beat_0`
- `reset_after_RX_beat_1`
- `reset_after_RX_beat_2`
- `reset_after_RX_beat_3`
- `PHY_not_ready`
- `receiver_activation_wait`
- `CRC0_error`
- `CRC1_error`
- `CRC_field_error`
- `reverse_CRC_error`
- `unsupported_header`
- `unnegotiated_Stack1`
- `reserved_header_ignored`
- `reserved_bytes_ignored`
- `adapter_NOP_filter`
- `SB_control_parity`
- `SB_data_parity`
- `unsupported_adapter_mode`
- `unsupported_CXL_mode`
- `negotiation_timeout`
- `negotiation_total_deadline`
- `unexpected_SB_message`
- `unexpected_startup_message`
- `Stall_refreshes_timeout`
- `reset_during_negotiation`
- `PHY_loss_is_sticky`
- `FDI_source_midflit_bubble`

The full-duplex case transfers 256 flits in each direction and requires at least 32 consecutive valid receive beats per direction. Randomized traffic exercises another 256 flits per direction with source gaps between flits and independent RDI TX stalls. Exact wire formatting and protocol-owned data are checked with separate scoreboards. Error cases require the expected sticky cause and prevent normal corrupted-flit delivery; peer LinkError coordination is checked where applicable.

The total-deadline test deliberately allows intermediate negotiation progress while delaying overall completion beyond the timeout. A separate Stall test runs beyond that deadline with valid matching Stall refreshes and then completes startup. Reset tests cover all four TX and RX beat positions and restart cleanly.

## Reproduce

```bash
make test
make lint
make trace
```

Logs are regenerated under `build/`. The [README](README.md) documents modeled behavior and excluded features. Passing these suites verifies the selected digital adapter subset, not complete CXL/UCIe conformance or memory execution.

## Reused source fingerprints

- `rtl/ucie_sync_fifo.v`: SHA-256 `7cfe47600543ce08522865ac0ee1118fa9db8d9d8f303fbdd9f1a9a9d650ba21`
- `rtl/ucie_crc_gen.sv`: SHA-256 `f6473fb36ec9bc89f0bfd3f8d557843abac22e5dc363144d208eca81772c96d1`
