# Adapter capability and CXL link management test plan

Status: proposed verification plan, 2026-12-07. No RTL, testbench, or build changes
are part of this document. Retry and replay remain deferred in this plan; retry for
68B flits was added later and has its own suite, RT-01..14 (see
[TEST_RESULTS.md](TEST_RESULTS.md#68b-flit-retry)).

The next milestone verifies capability negotiation, coordinated link states and
recovery, and CXL ARB/MUX with ARB/MUX Link Management Packets (ALMPs). Success
means that two modeled endpoints agree on an implemented configuration, activate
the correct CXL interfaces, route their traffic correctly, and handle state
changes without silent loss or unintended delivery.

## 1. Operating scope

| Item | Planned scope |
| --- | --- |
| Specification baseline | UCIe 1.0 adapter rules and CXL 3.0 ARB/MUX rules, with UCIe-specific mapping taking precedence over the native CXL PHY mapping. |
| Main operating target | CXL 256-byte Standard Format 4, CRC enabled, retry disabled. |
| Endpoints | A is a Downstream Port (DP); B is an Upstream Port (UP). Run initiator-sensitive cases from each permitted end. |
| CXL interfaces | One CXL stack with separate CXL.io and CXL.cachemem interfaces. Exercise CXL.mem on cachemem; do not claim a cache-coherence implementation. |
| Stack count | Stack 0 only. CXL.io and CXL.cachemem are two protocol interfaces within that stack, not Stack 0 and Stack 1. |
| Data width | Preserve the current 512-bit interface and four beats per 256-byte flit. |
| PHY | Behavioral readiness/state model, extended as necessary to drive state requests and status. Lane training and electrical operation are outside this plan. |
| Clocks | Common clock for this milestone. Independent-clock/CDC verification is deferred. |
| Speed | No non-raw operation above 8 GT/s while retry is absent. This plan does not establish physical line rate. |
| Link states | Reset, Active, Retrain, LinkReset, Disabled, LinkError, and applicable L1/L2 and Active.PMNAK control flows. PHY power removal is modeled. |
| Deferred | Retry buffer, ACK/NAK, sequence/replay machinery, a second CXL stack, optional L0p negotiation, and physical PHY implementation. |

“Complete capability negotiation” means complete negotiation and error handling
for the declared supported profile. It does not mean advertising all UCIe
formats. Before writing tests, establish which compatibility/fallback modes that
profile requires. Required fallback support is an acceptance gate; a Format 4
transport alone must not be reported as full CXL/UCIe interoperability.

## 2. Existing coverage to preserve

The [existing report](TEST_RESULTS.md) records five codec cases, three sideband
cases, and 41 link cases across four seeds. These establish formatting, CRC,
FIFO behavior, two-direction transfers, basic negotiation, Active entry, common
reset, timeout behavior, and sticky errors for the current subset.

Extend this coverage rather than replacing its data-integrity checks. The current
link testbench assumes one protocol stream and a fixed startup message count;
those assumptions must be replaced with protocol-aware and state-aware monitors.
Existing fixtures cover CXL.mem. Additional independently checked CXL.io and ALMP
fixtures will be needed.

## 3. Verification architecture

```text
  A local configuration stimulus                  B local configuration stimulus
                  |                                               |
                  v                                               v
  A CXL.io BFM <--> A ARB/MUX                 B ARB/MUX <--> B CXL.io BFM
  A cachemem BFM <-> + adapter                 + adapter <-> B cachemem BFM
                  |                                               |
                  v                                               v
               A PHY <======== two mainband directions =========> B PHY

            A controller <====== sideband transports ======> B controller

  Passive monitors:
    local FDI handshakes / RDI transfers / mainband headers and ALMPs /
    sideband packets / adapter states / both protocol vLSMs / queue accounting
                                  |
                                  v
  Independent capability resolver + state reference model + protocol scoreboards
```

BFM means bus functional model: testbench logic that supplies protocol traffic,
requests states, and consumes receive traffic. It is not a complete CXL device.

The normal remote endpoint is another RTL adapter. Stimulus sets A's and B's
local capability inputs independently; neither controller may read the other's
configuration directly. A controlled peer BFM or packet injector supplies
malformed, delayed, and contradictory messages in negative tests. Add a test in
which the peer's on-wire advertisement differs from its testbench configuration;
the receiver must use the checked received message.

Three controls must remain distinct:

- Adapter capability and link-management messages travel on sideband.
- CXL ALMPs travel on mainband through the formatting/CRC path.
- Ordinary CXL.io/cachemem traffic is gated by the corresponding virtual link
  state. Mainband must be available for ALMPs before ordinary traffic is enabled;
  otherwise Active entry can deadlock.

## 4. Reference behavior to establish first

Create these verification contracts before implementation begins. They turn the
cases below into tests with specific expected outcomes.

| Contract | Required definition |
| --- | --- |
| Capability profile | For every advertised bit: hardware support, software enable, dependencies, reserved-field behavior, and required compatibility modes. The current `0x8e` / `0x16` constants are not proof of operational support. |
| Capability resolver | Independent field-by-field rules from UCIe Sections 3.1 and 3.3, including role bits, protocol requirements, Stack 0 selection, retry disabled, format priority, and incompatible cases. Do not copy the DUT's bitwise-AND implementation into the oracle. |
| State hierarchy | Separate expected RDI state, adapter state, and CXL.io/cachemem virtual states. Define which layer originates each message and when traffic may resume. |
| State transitions | Enumerate legal transitions and priorities from the applicable FDI/RDI rules. Distinguish a graceful state request from an abrupt reset or fault. |
| Recovery ownership | State which queued flits are preserved, drained, or explicitly aborted for each transition, and how the protocol BFM learns that work was aborted. |
| Arbitration | Select a policy satisfying CXL requirements, define programmable weight behavior, and calculate a finite service bound for continuously eligible streams. |
| Packet mapping | Independently define Format 4 headers for CXL.io, cachemem, ALMPs, and adapter NOPs, plus each protocol's DLP/reserved-field treatment. Existing `tx_base()` always selects cachemem and cannot validate these new paths. |
| Timing | Define each timeout's start, pause, restart, and expiration conditions. Keep the watchdog separate from DUT timers and exercise threshold boundaries. |

Changing the negotiated protocol/format during Retrain is not equivalent to a new
negotiation. Verify mode stability until the PHY reaches Reset, then allow a new
exchange. Use the actual UCIe reset hierarchy, not just a local testbench flag.

## 5. Capability negotiation cases

Run valid profiles with symmetric and asymmetric capability sets. For each case,
check exact transmitted fields, remote capture, the reference resolver's result,
both endpoints' selected configuration, and the traffic-enable decision.

| ID | Stimulus | Required observation |
| --- | --- | --- |
| CAP-01 | Both endpoints support the target profile. | Correct DP/UP exchange; Format 4, Stack 0, retry disabled; matching results at both ends. |
| CAP-02 | Start UP early and delay DP readiness. | UP obeys advertisement ordering; no premature completion or user traffic. |
| CAP-03 | Peer advertises additional supported options, including retry, while local retry remains disabled. | Resolve common capabilities by field rules; retry stays disabled. Extra peer options alone do not force rejection. |
| CAP-04 | Remove CXL 256B support from one peer. | Select a required and implemented fallback if available; otherwise report incompatibility and keep ordinary traffic disabled. |
| CAP-05 | Remove required CXL.io support or provide inconsistent CXL capability combinations. | Reference rules reject invalid CXL operating profiles. CXL.mem alone is not treated as a complete CXL stack. |
| CAP-06 | Advertise differing cache/mem options. | Enable only the valid resolved combination. Unsupported local engines are never advertised or activated. |
| CAP-07 | Exercise Raw, Format 5/6, PCIe, 68B, retimer, and Stack 1 fields individually and in combinations. | Correct common-profile selection or defined incompatibility; never activate an unimplemented data format or second stack. |
| CAP-08 | Finalized configuration includes a capability absent from one advertisement, or violates a field dependency. | Receiver detects invalid finalization before enabling normal traffic. |
| CAP-09 | Inject wrong role/routing, opcode, subcode, or phase; duplicate/reorder a message. | Apply the reference rule for that message/state. No accidental progress, unintended state change, or generic assumption that all duplicates are errors. |
| CAP-10 | Flip header/data parity bits; vary reserved fields. | Detect parity faults; handle reserved fields according to their definitions. No malformed capability reaches committed configuration. |
| CAP-11 | Delay or suppress each expected message; inject matching and unrelated Stall messages. | Check deadline boundaries, permitted refresh behavior, error reporting, and bounded termination. Unrelated traffic cannot indefinitely postpone timeout. |
| CAP-12 | Pause sideband consumption until credits exhaust, then release it. | Packet order preserved; no queue overflow or credit error; negotiation finishes when delay remains within its deadline. |
| CAP-13 | Reset at each negotiation phase, including a pending TX packet. | Clear peer/selected state and stale messages; restart a fresh exchange. |
| CAP-14 | Change local inputs after commitment; then perform Retrain and finally a PHY Reset. | Operating mode stays stable without Reset; new capabilities take effect through a fresh exchange after Reset. |
| CAP-15 | Inject an advertisement different from the peer's local testbench inputs. | Receiver captures the on-wire capability data, proving that no direct remote configuration shortcut exists. |
| CAP-16 | Advertise every required fallback profile identified in the profile contract. | Resolver selects the normative result; supported fallback has a working data-path test. An unimplemented required fallback blocks the completeness claim. |

## 6. Link-state management and recovery cases

Observe both endpoint state hierarchies, messages, traffic gating, and queue
accounting. Parameterize cases over requester, legal start state, direction,
protocol, and beat position.

| ID | Stimulus | Required observation |
| --- | --- | --- |
| LSM-01 | Normal Reset-to-Active with delayed PHY and receiver readiness. | RDI, adapter, and vLSM activation follows the required hierarchy. Neither protocol starts early. |
| LSM-02 | Request graceful Retrain with traffic drained, from either permitted end. | Stop/resume at legal boundaries, coordinate with the modeled PHY, retain the negotiated mode, and resume new traffic. |
| LSM-03 | Request Retrain with queued TX/RX flits and an RDI stall. | Meet transition/drain rules and preserve traffic that the contract promises to preserve. No beat interleaving, duplicate delivery, or silent discard. |
| LSM-04 | Abruptly lose PHY readiness at each TX/RX beat position. | No malformed delivery; report the fault and account for incomplete/uncertain work. Recovery does not invent missing data. |
| LSM-05 | Request LinkReset during idle, traffic, and partial assembly. | Coordinate the request, reach the required lower-layer state, invalidate affected work as specified, and perform fresh negotiation when Reset is reached. |
| LSM-06 | Request Disabled, then perform the permitted exit/reset sequence. | Stop protocol traffic and retain the defined disabled behavior until a legal exit. No spontaneous resume. |
| LSM-07 | Inject a local fault or remote LinkError request in each applicable phase. | Propagate the correct state hierarchy and first fault; coordinate peer handling and prevent normal corrupted-flit delivery. |
| LSM-08 | Request competing transitions at nearby cycles. | Apply normative transition priorities consistently. Include LinkError with LinkReset/Disabled and locally/remote-initiated races. |
| LSM-09 | Delay, drop, or contradict a state response; hold receiver activation acknowledgment low. | No premature transition; legal wait or defined timeout/error outcome. |
| LSM-10 | Delay packets from the previous activation attempt across a modeled reset boundary. | Reset invalidates local transport/control state; only legal messages belonging to the fresh sequence advance it. Do not assume wire epoch tags exist. |
| LSM-11 | Enter and exit L1/L2 using modeled PHY power states. | Coordinate protocol virtual states, adapter, and RDI in order; obey drain/handshake rules and sideband wake requirements. |
| LSM-12 | Reject or abort a power-state request while traffic arrives. | Exercise applicable Active.PMNAK behavior; avoid deadlock and resume traffic only when the required handshakes finish. |
| LSM-13 | Repeat reset/retrain/disable/recovery cycles under randomized two-direction traffic. | No resource leak, stale FIFO data, stuck credit, or cumulative loss of progress. |
| LSM-14 | Recover from a no-retry integrity error through the legal reset path, then submit fresh traffic. | New traffic succeeds; pre-error uncertain work is reported as aborted rather than silently replayed. |
| LSM-15 | Delay the applicable clock-request acknowledgment and wake handshakes at startup and PM exit. | Respect interface sequencing and hold requests as required; no premature state/data enable. Exercise control handshakes with the common simulation clock still running. |

Recovery without replay has a deliberate limit: if a flit is corrupted or lost,
the adapter cannot guarantee delivery of that original flit. A graceful, drained
transition should preserve all promised work; a destructive transition must
report and account for aborted work. Testbench resubmission after reset is new
protocol work, not adapter replay.

## 7. CXL arbitration and demultiplexing cases

Supply independent CXL.io and cachemem sources/sinks at both ends. Use legal,
independently decoded fixtures, and track each stream separately. Arbitration
operates at complete-flit boundaries; stalls inside a flit must not change its
owner.

| ID | Stimulus | Required observation |
| --- | --- | --- |
| ARB-01 | CXL.io traffic only, in each direction. | Correct IO header/DLP mapping, CRC, FIFO passage, and delivery exclusively to the IO sink. |
| ARB-02 | Cachemem traffic only, in each direction. | Preserve existing CXL.mem checks and deliver exclusively to the cachemem sink. |
| ARB-03 | Both sources continuously eligible. | Match the chosen arbitration policy and service bound; neither eligible nonzero-weight stream starves. |
| ARB-04 | Program supported weight combinations, including unequal weights. | Check grant accounting against the policy, not an assumed strict alternation. Handle zero/invalid values as defined by the contract. |
| ARB-05 | Sparse IO with saturated cachemem, then reverse the load. | Bounded service for the sparse stream; use available capacity without selecting an ineligible source. |
| ARB-06 | Stall RDI at beats 0, 1, 2, and 3 of each protocol's flit. | Hold data and grant ownership; complete all four accepted beats before switching. |
| ARB-07 | Exercise RX identifiers for IO, cachemem, ALMPs, adapter NOPs, and invalid/unnegotiated selections. | Deliver to the correct sink or control consumer; apply specified filtering/error handling. ALMPs and NOPs never appear as user data. |
| ARB-08 | Hold one vLSM below Active, then change its state while the other is running. | Enforce the CXL dependency on IO state and per-interface eligibility; do not assume arbitrary independent operation is legal. |
| ARB-09 | Saturate both protocols and both directions with randomized legal stalls. | Preserve order within each stream, data integrity, flit ownership, and defined fairness. No cross-stream or cross-endpoint misdelivery. |
| ARB-10 | Queue control ALMPs while data queues are full or TX is stalled. | Management traffic progresses under the selected policy once the transport is available; no resource-dependency deadlock. |
| ARB-11 | Reset or request a destructive transition during a granted flit. | Follow the queue-abort contract; do not concatenate a surviving prefix with a new protocol's suffix. |

There is no RX-ready signal in the existing interface subset. BFMs must consume
valid receive beats. Slow-consumer tests must model the actual protocol credit
and buffering contract, not add an imaginary ready signal. Scope the credit BFM
so that full protocol credit engines are not silently claimed as implemented.

## 8. ALMP generation, reception, and state handling cases

Use CXL 256B-mode encodings mapped to UCIe Format 4. Do not import the native
CXL PHY's CRC/FEC layout or 68B-mode ALMP replication and status-synchronization
rules into this data path. The generator and reference decoder must be separate.

| ID | Stimulus | Required observation |
| --- | --- | --- |
| ALMP-01 | Generate and independently decode each supported request/status encoding. | Check message category, request/status distinction, target protocol, state, reserved fields, byte placement, and UCIe CRCs. |
| ALMP-02 | Initial Active entry for both virtual links. | First ALMP follows DP/UP startup rules; each vLSM completes the required bilateral Active request/status exchange before user traffic. |
| ALMP-03 | Delay one protocol's readiness and one endpoint's response independently. | No premature Active status or data enable; correct dependencies and continued control progress. |
| ALMP-04 | Deliver a complete ALMP across four RDI beats with legal local stalls. | Decode only the complete checked flit; never react to an incomplete prefix. |
| ALMP-05 | Interleave legal ALMPs with both protocols' data at flit boundaries. | Preserve ordering and control delivery; no management packet leaks to either user sink. |
| ALMP-06 | Exercise permitted simultaneous requests and request/status ordering. | Follow the per-state CXL 256B rules; no duplicated response obligation, deadlock, or blanket rejection of valid concurrency. |
| ALMP-07 | Inject unsolicited/duplicate status, invalid request states, reserved categories, or unsupported target selection. | Use an encoding/state-specific reference outcome; no unintended vLSM transition. Check required error/report/ignore behavior. |
| ALMP-08 | Request L1/L2, accept, reject, and abort using applicable status/Active.PMNAK flows. | Correct virtual state and higher/lower-layer coordination; traffic gating matches state completion. |
| ALMP-09 | Stop or corrupt an ALMP in this no-retry model. | No transition based on corrupted content. Check the defined timeout/fault/reset response, without expecting automatic retransmission. |
| ALMP-10 | Exercise reset, Retrain, and return to Active while ALMP work is pending. | Correct transition-specific handling; stale status cannot spuriously activate a virtual link. Apply 256B/UCIe rules rather than 68B-only synchronization. |
| ALMP-11 | Saturate data and management queues near an activation deadline. | Control traffic gets bounded service when RDI permits transfer; no circular wait between Active gating and ALMP transmission. |
| ALMP-12 | Send an ALMP on mainband and separately inject an ALMP-shaped payload into sideband. | Only the correct transport/encoding reaches the ALMP engine; sideband follows its own message validation. |

## 9. End-to-end acceptance scenarios

| ID | Scenario | Required result |
| --- | --- | --- |
| E2E-01 | Configure local capabilities, negotiate, enter adapter Active, complete both ALMP handshakes, exchange both protocols in both directions. | Match the reference configuration, state trace, arbitration contract, wire format, and per-stream outputs. |
| E2E-02 | Use asymmetric capability sets with a valid common target profile. | Both endpoints select and actually operate the same resolved configuration. |
| E2E-03 | Establish Active, drain, Retrain, and resume sustained mixed traffic. | No loss/duplication of promised preserved work; no capability renegotiation without Reset. |
| E2E-04 | LinkReset to PHY Reset, change a legal local profile, renegotiate, and resume. | Correct new configuration; no old flit, message, or virtual state leaks into the new run. |
| E2E-05 | Corrupt data or ALMP without retry; recover through the specified reset flow. | Error is observable, affected work accounted for, and fresh post-recovery traffic succeeds. |
| E2E-06 | Enter/exit modeled power states during mixed traffic and simultaneous wake requests. | Correct drain and wake ordering with no duplicate delivery or stuck state. |
| E2E-07 | Incompatible/malformed negotiation with sources trying to send early. | No ordinary traffic accepted/delivered before the corresponding eligibility conditions; defined bounded failure. |
| E2E-08 | Repeated seeded mixed traffic and legal state transitions. | Close counters/queues at each drain boundary; no resource leak, stale output, or watchdog expiration. |

## 10. Scoreboards, assertions, and coverage

Maintain separate expectations for endpoint, direction, protocol, and a
testbench-only reset generation. The reset generation is not a new on-wire field.
Tag fixtures or track sequence externally so that duplicates cannot hide behind
identical payloads.

At each drained boundary, account for every accepted complete user flit:

```text
accepted complete flits = delivered complete flits + explicitly aborted flits
```

During traffic, include queued/in-flight flits as another category. Track partial
beat assemblies separately, and track locally generated/consumed ALMPs and NOPs
separately from user flits. Do not infer complete acceptance from only the first
beat of a flit. For an abrupt fault, distinguish receiver delivery from sender
completion; no-retry transport cannot provide a missing delivery acknowledgment.

Check these properties continuously:

- Accepted TX beat means valid, irdy, and trdy at the clock edge; stalled data
  stays stable and the selected protocol/flit owner does not change.
- No queue overflow/underflow, sideband credit error, or unintended FIFO pop.
- Protocol selection and format remain consistent with committed negotiation.
- CRC and header checks precede receive delivery and ALMP state effects.
- Each protocol's FDI state reflects its vLSM, not merely the adapter/RDI Active bit.
- Mainband control eligibility and user-data eligibility are checked separately.
- State/message ordering follows the hierarchy, including concurrent requests.
- All waits have a reference-model bound or an intentional externally held wait;
  the testbench watchdog cannot turn a deadlock into a pass.

Record coverage for:

| Dimension | Required coverage |
| --- | --- |
| Negotiation | Valid profiles, one-sided extras, required fallbacks, invalid dependencies, all exchange phases, and message/timeout boundaries. |
| State machines | Every applicable legal transition and specified illegal-request outcome, from each permitted initiator. Mark excluded transitions explicitly. |
| ARB/MUX | IO/cachemem/ALMP ownership, weights, queue empty/full boundaries, simultaneous eligibility, and stalls at every beat. |
| ALMPs | Supported request/status/state/target combinations, concurrent handshakes, PMNAK, invalid encodings, and no-retry failures. |
| Recovery crosses | Direction × protocol × beat position × queued/empty state × transition/fault, pruning combinations that are illegal by construction. |
| Integrity | Per-stream order, exact wire mapping, no duplicate/misrouted delivery, and complete abort accounting. |

Use explicit SystemVerilog counters/reports if the installed simulator does not
support the desired functional-covergroup features. Do not substitute code
coverage for the scenario matrix.

## 11. Planned test development and execution order

1. Freeze the profile, fallback obligations, message mappings, and transition/abort
   contracts. Build independent capability, ALMP, and state reference models.
2. Add negotiation unit cases and two-endpoint CAP cases.
3. Add adapter/RDI state cases with controlled PHY and protocol BFMs.
4. Add CXL.io fixtures, separate protocol interfaces, and ARB/MUX unit cases.
5. Add ALMP codec/vLSM cases, then join the adapter and virtual-state hierarchies.
6. Add L1/L2/PMNAK control cases and the integrated recovery scenarios.
7. Run directed suites first, then existing seeds `1`, `7`, `42`, and `2026` with
   randomized mixed traffic and legal state changes. Reproduce failures by seed
   and produce focused waveforms.

For each seeded mixed-traffic run, target at least 256 complete user flits from
each of the four source streams (two protocols at two endpoints). Repeat each
applicable recovery transition at least ten times per permitted initiator across
the stress suite, alongside the directed beat-position cases. These are proposed
test volumes; service and timeout limits still come from the contracts above.

Continue using Verilator with assertions. Possible future build targets are
`test-capability`, `test-state`, `test-arbmux`, `test-almp`, and the combined link
regression. These targets are proposals; this document does not add them.

## 12. Exit criteria

- Every applicable case in CAP, LSM, ARB, ALMP, and E2E has a recorded result;
  expected failures demonstrate the specified error outcome rather than hanging.
- Required profile/fallback obligations are satisfied. Unsupported optional
  features are neither advertised nor silently selected.
- Independent reference models agree with both endpoints' configuration, traffic,
  and legal state progression.
- Directed tests, seeded integration, lint, and existing regression behaviors
  pass, with any intentionally changed expectations documented.
- Per-stream scoreboards close and all accepted work is delivered or explicitly
  accounted for under the transition contract.
- Applicable transition/cross coverage closes with documented exclusions; no
  unresolved assertion failure, starvation, timeout, or unexplained dropped flit.
- Results identify the tested digital profile. They do not claim retry support,
  physical 8 GT/s operation, complete CXL transactions, or universal conformance.

## References

- [UCIe 1.0 specification](../UCIe_Specification_rev1p0_final_2022Jul26_public_clean.pdf):
  Sections 2.2, 3.1–3.5, 3.7, 6.1.2–6.1.3, and Chapter 8. Use Tables 15/16 for
  protocol/format resolution and Section 3.2.3 for Format 4 mapping.
- [CXL 3.0 specification](https://computeexpresslink.org/wp-content/uploads/2024/02/CXL-3.0-Specification.pdf):
  Chapter 5 for vLSMs, ALMPs, and arbitration; Section 8.2.5 for arbitration
  controls; Section 14.5 for related verification scenarios. Apply the 256B-mode
  rules and UCIe mappings rather than the native CXL PHY packet layout.
- [Current implementation boundaries](README.md#cxl-fixtures-and-implemented-boundaries),
  [block diagrams](BLOCK_DIAGRAM.md), and [existing test results](TEST_RESULTS.md).
