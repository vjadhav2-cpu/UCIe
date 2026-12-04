# UCIe from zero

**Start with the [illustrated PDF](UCIe_From_Zero.pdf).** No knowledge of chiplets, UCIe, or hardware design is assumed.

Follow one story: a calculating chiplet asks another chiplet for information from memory. The request asks for location 12; the reply brings back the value 42. The numbers are teaching examples, not a protocol encoding.

Blue consistently identifies the request and chiplet A. Teal identifies chiplet B. Gold identifies the response. Read each page from top to bottom and follow the arrowheads.

## One system can use several small chips

![Two chiplets share a package. A performs calculations; B manages access to memory.](images/01_chiplets.png)

The package is the shared home. Each chiplet is a separate piece of silicon with its own job. [Scalable illustration](images/01_chiplets.svg).

## The chips need shared rules

![UCIe provides a common connection between the chiplets, with traffic in both directions.](images/02_common_connection.png)

UCIe expands to Universal Chiplet Interconnect Express. It standardizes die-to-die connectivity; connected components still need compatible protocols and capabilities. [Scalable illustration](images/02_common_connection.svg). Background: [UCIe Consortium specifications](https://www.uciexpress.org/specifications).

## Watch one request and its reply

![A asks to read location 12. B accesses memory and replies with the value 42.](images/03_request_and_reply.png)

The address identifies a location. The returned data is the value found there. The request and reply are distinct messages. [Scalable illustration](images/03_request_and_reply.svg).

## Three jobs make the link work

![Matching stacks at the two endpoints give messages meaning, manage the link, and transfer electrical signals.](images/04_three_jobs.png)

The technical names follow the plain-language jobs: protocol layer, die-to-die adapter, and physical layer. [Scalable illustration](images/04_three_jobs.svg). Background: [UCIe specification revision 1.1, Section 1.1](https://tmng-al.uspto.gov/resting2/api/casedoc/cms/case/99231699/tmdocument/20250612064611159321SPE0011.pdf#page=28).

## A message can travel in smaller pieces

![One example message is illustrated as four flits. Eight binary digits illustrate one byte.](images/05_message_chunks.png)

The four-piece picture explains the concept. Actual sizes and field arrangements depend on the selected format. [Scalable illustration](images/05_message_chunks.svg). Background: [UCIe specification revision 1.1, Section 3.3](https://tmng-al.uspto.gov/resting2/api/casedoc/cms/case/99231699/tmdocument/20250612064611159321SPE0011.pdf#page=55).

## First make the connection ready

![Prepare the connection, agree on supported settings, and then transfer normal traffic. Main-band and sideband paths are distinguished.](images/06_prepare_the_link.png)

This is a simplified startup overview rather than a state-machine sequence. [Scalable illustration](images/06_prepare_the_link.svg). Background: the [UCIe Consortium introduction Q&A](https://www.uciexpress.org/post/introduction-to-ucie-webinar-q-a-recap) explains training coordination, sideband, and parameter negotiation.

## Check for damage along the way

![An example bit error causes an integrity-check mismatch and a recovery request to the sender.](images/07_detect_and_retry.png)

CRC detects corruption; recovery can require retransmission when the selected mode supports CRC and retry. [Scalable illustration](images/07_detect_and_retry.svg). Background: [UCIe specification revision 1.1, Sections 3.7 and 3.8](https://tmng-al.uspto.gov/resting2/api/casedoc/cms/case/99231699/tmdocument/20250612064611159321SPE0011.pdf#page=73).

## Sometimes the receiver needs time

![A full buffer causes traffic to wait until processing frees space and the flow-control rules allow sending to resume.](images/08_wait_for_space.png)

This queue illustrates capacity management. It does not prescribe a UCIe wire-level handshake or a universal credit scheme. [Scalable illustration](images/08_wait_for_space.svg).

## Follow the complete journey

![The request descends A's stack, crosses the connection, and ascends B's stack. The response travels in the reverse direction.](images/09_whole_journey.png)

Follow blue for the request to read location 12, then gold for the response carrying 42. B's memory logic performs the read after interpreting the request. [Scalable illustration](images/09_whole_journey.svg).

## Keep the vocabulary nearby

![A short dictionary defines chiplet, package, protocol, adapter, PHY, flit, lane, CRC, retry, buffer, and flow control.](images/10_quick_dictionary.png)

[Scalable illustration](images/10_quick_dictionary.svg).

## Scope and sources

These original educational drawings introduce the basic communication model. They use a hypothetical pair of compatible chiplets rather than a repository implementation. Physical arrangements, sizes, messages, and timing are schematic. Protocol-specific behavior and mode-specific features require the relevant specifications.

The public primary references used to check the concepts are:

- **A:** [UCIe Consortium specifications](https://www.uciexpress.org/specifications), for the purpose and scope of UCIe.
- **B:** [UCIe Consortium introduction webinar Q&A](https://www.uciexpress.org/post/introduction-to-ucie-webinar-q-a-recap), for startup, sideband, and link-management background.
- **C:** [UCIe specification revision 1.1](https://tmng-al.uspto.gov/resting2/api/casedoc/cms/case/99231699/tmdocument/20250612064611159321SPE0011.pdf), for layers, formats, CRC, and retry. Specification copyright: © 2022–2023 UNIVERSAL CHIPLET INTERCONNECT EXPRESS, INC. ALL RIGHTS RESERVED.

## Regenerate the illustrations

The [builder](build_walkthrough.py) contains all drawing instructions and teaching text. It generates the PDF, ten PNG illustrations, ten SVG illustrations, and a [preview sheet](preview.png).

With Python 3, Pillow, and DejaVu Sans fonts available:

```bash
python3 docs/ucie-from-zero/build_walkthrough.py
```
