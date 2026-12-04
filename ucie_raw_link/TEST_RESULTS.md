# Initial test results

Validation date: 2026-12-01. Simulator: Verilator 5.055 devel. Commands run from this folder.

Configuration: `DATA_WIDTH=512`, `FIFO_DEPTH=4`, `CHANNEL_STAGES=2`, common clock and common reset.

| Check | Result |
| --- | --- |
| FIFO unit suite | 4 cases passed, including 1000 randomized read/write requests. |
| Link suite with seed 1 | 14 cases passed. |
| Link suite with seed 7 | 14 cases passed. |
| Link suite with seed 42 | 14 cases passed. |
| Link suite with seed 2026 | 14 cases passed. |
| Standalone RTL lint | Passed without warnings. |
| Waveform run with seed 1 | 14 cases passed; generated `build/raw_link.vcd`. |

All listed cases completed with assertions enabled. Each link run covered independent directions, full duplex, long stalls, saturation and drain, all-zero/all-one/random payloads, startup gating, and reset in flight. The burst and full-duplex cases also required at least 32 consecutive output transfers per tested direction.

The reset-in-flight test filled all ten transport slots per direction. For each direction, it recorded 74 accepted words: ten deliberately flushed by reset and 64 delivered after restart. All other cases completed with accepted counts equal to delivered counts and no reset discard.

Reproduce with:

```bash
make test
make lint
make trace
```

Detailed per-case output is regenerated under `build/fifo.log` and `build/link_seed_<seed>.log`. The [README](README.md) describes the interface assumptions and test coverage.
