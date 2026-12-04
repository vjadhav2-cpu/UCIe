"""Generate the guide's SVG/PNG figures and a seven-page visual PDF.

Run from any directory: python3 docs/diagrams/generate_diagrams.py
Requires Pillow. DejaVu Sans fonts are used for consistent SVG and PNG layout.
All figures are authored here; no network access or image-generation service is used.
"""

from html import escape
from math import atan2, cos, sin, hypot
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


ROOT = Path(__file__).resolve().parent
W, H, SCALE = 1200, 1480, 2
INK, MUTED = "#172B45", "#53657B"
PALETTE = {
    "blue": ("#EAF3FF", "#3674B5"),
    "teal": ("#E5F5F0", "#27866E"),
    "violet": ("#F0ECFF", "#7561B1"),
    "amber": ("#FFF2DC", "#B17A24"),
    "gray": ("#F0F3F6", "#728197"),
    "red": ("#FDECEB", "#B84D4B"),
}
FONT_DIR = Path("/usr/share/fonts/truetype/dejavu")
PAGES = []


class Figure:
    def __init__(self, number, name, title, subtitle):
        self.number, self.name = number, name
        self.im = Image.new("RGB", (W * SCALE, H * SCALE), "white")
        self.d = ImageDraw.Draw(self.im)
        self.svg = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">',
                    f'<title>{escape(title)}</title>',
                    f'<desc>{escape(subtitle)}</desc>',
                    '<rect width="1200" height="1480" fill="white"/>']
        self.text(54, 38, f"UCIe BEGINNER GUIDE / FIGURE {number:02}", 16, MUTED, True)
        self.text(54, 80, title, 36, INK, True)
        self.text(54, 137, subtitle, 19)
        self.line([(54, 182), (1146, 182)], "#DEE5ED", 2)

    def font(self, size, bold=False):
        name = "DejaVuSans-Bold.ttf" if bold else "DejaVuSans.ttf"
        return ImageFont.truetype(str(FONT_DIR / name), round(size * SCALE))

    def text(self, x, y, value, size=20, color=MUTED, bold=False, center=False):
        font = self.font(size, bold)
        width = self.d.textlength(value, font=font) / SCALE
        left = x - width / 2 if center else x
        if left < 0 or left + width > W:
            raise ValueError(f"Text outside canvas: {value}")
        self.d.text((left * SCALE, y * SCALE), value, font=font, fill=color, anchor="lt")
        weight = ' font-weight="700"' if bold else ""
        anchor = ' text-anchor="middle"' if center else ""
        self.svg.append(f'<text x="{x}" y="{y + size * .79}" font-family="DejaVu Sans, sans-serif" font-size="{size}" fill="{color}"{weight}{anchor}>{escape(value)}</text>')

    def line(self, points, color=MUTED, width=3, dashed=False):
        self.svg.append(f'<polyline points="{" ".join(f"{x},{y}" for x,y in points)}" fill="none" stroke="{color}" stroke-width="{width}" stroke-linejoin="round"' + (' stroke-dasharray="9 7"' if dashed else '') + '/>')
        for (x1, y1), (x2, y2) in zip(points, points[1:]):
            length = hypot(x2 - x1, y2 - y1)
            if not length:
                continue
            if dashed:
                for start in range(0, int(length), 16):
                    end = min(start + 9, length)
                    self.d.line([(SCALE * (x1 + (x2-x1)*t/length), SCALE * (y1 + (y2-y1)*t/length)) for t in [start, end]], fill=color, width=width*SCALE)
            else:
                self.d.line([(x1*SCALE, y1*SCALE), (x2*SCALE, y2*SCALE)], fill=color, width=width*SCALE)

    def rect(self, x, y, w, h, fill, stroke, dashed=False, radius=15):
        self.svg.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{radius}" fill="{fill}" stroke="{stroke}" stroke-width="2"' + (' stroke-dasharray="9 7"' if dashed else '') + '/>')
        self.d.rounded_rectangle((x*SCALE, y*SCALE, (x+w)*SCALE, (y+h)*SCALE), radius=radius*SCALE, fill=fill, outline=None if dashed else stroke, width=2*SCALE)
        if dashed:
            self.line([(x+radius,y), (x+w-radius,y)],stroke,2,True)
            self.line([(x+w,y+radius), (x+w,y+h-radius)],stroke,2,True)
            self.line([(x+w-radius,y+h), (x+radius,y+h)],stroke,2,True)
            self.line([(x,y+h-radius), (x,y+radius)],stroke,2,True)

    def box(self, x, y, w, h, title, lines=(), tone="blue", status=None, planned=False):
        fill, stroke = PALETTE[tone]
        if self.d.textlength(title, font=self.font(22, True)) / SCALE > w-16:
            raise ValueError(f"Title too wide for box: {title}")
        if status and self.d.textlength(status, font=self.font(14, True)) / SCALE > w-16:
            raise ValueError(f"Status too wide for box: {status}")
        self.rect(x, y, w, h, fill, stroke, planned)
        self.text(x+w/2, y+20, title, 22, INK, True, True)
        for i, value in enumerate(lines):
            width = self.d.textlength(value, font=self.font(18)) / SCALE
            if width > w-24:
                raise ValueError(f"Text too wide for {title}: {value}")
            self.text(x+w/2, y+56+i*26, value, 18, MUTED, center=True)
        if status:
            self.text(x+w/2, y+h-27, status, 14, stroke, True, True)

    def panel(self, x, y, w, h, title, tone="gray"):
        fill, stroke = PALETTE[tone]
        self.rect(x,y,w,h,fill,stroke)
        self.text(x+22,y+20,title,19,stroke,True)

    def arrow(self, points, label=None, color=MUTED, dashed=False, label_at=None):
        self.line(points, color, 3, dashed)
        x,y=points[-1]
        px,py=points[-2]
        angle=atan2(y-py,x-px)
        vertices=[(x,y), (x-13*cos(angle-.45),y-13*sin(angle-.45)), (x-13*cos(angle+.45),y-13*sin(angle+.45))]
        self.d.polygon([(a*SCALE,b*SCALE) for a,b in vertices],fill=color)
        self.svg.append(f'<polygon points="{" ".join(f"{a},{b}" for a,b in vertices)}" fill="{color}"/>')
        if label:
            lx,ly=label_at or ((points[0][0]+x)/2+12,(points[0][1]+y)/2-10)
            self.text(lx,ly,label,16,color)

    def note(self, y, heading, lines, tone="gray"):
        self.box(54,y,1092,76+26*len(lines),heading,lines,tone)

    def finish(self, status=True):
        self.line([(54,1365),(1146,1365)],"#DEE5ED",2)
        if status:
            self.text(54,1390,"Solid outline: RTL present     Dashed outline: planned or system context",16)
            self.text(54,1420,"PRESENT / PARTIAL describes code availability; it does not mean fully verified.",15)
        else:
            self.text(54,1390,"Conceptual view. Read the guide for mode-specific rules and implementation status.",16)
        self.text(1146,1435,f"{self.number:02} / 07",16,MUTED,center=True)
        (ROOT/f"{self.name}.svg").write_text("\n".join(self.svg)+"\n</svg>\n")
        self.im.save(ROOT/f"{self.name}.png",optimize=True)
        PAGES.append(self.im)


def system():
    f=Figure(1,"01_system","How the chiplets connect","A central switch gives each chiplet a path to the other chiplets.")
    for x,y,label in [(80,225,"Chiplet A"),(660,225,"Chiplet B"),(80,960,"Chiplet C"),(660,960,"Chiplet D")]:
        f.panel(x,y,460,330,label,"blue")
        f.box(x+20,y+62,420,105,"Cores / DMA / memory system",["NoC connects local components"],"teal",planned=True)
        f.box(x+20,y+192,255,108,"UCIe adapter",["TX and RX"],"violet",status="PARTIAL")
        f.box(x+300,y+192,140,108,"PHY",["Link pins"],"gray",planned=True)
    f.panel(270,645,660,225,"Central switch / four ports","amber")
    f.box(300,700,600,135,"Buffer -> route -> arbitrate -> forward",["Select an egress port for each incoming flit","Switch RTL is present; integration needs verification"],"amber")
    f.arrow([(470,555),(470,605),(360,605),(360,645)])
    f.arrow([(1030,555),(1030,605),(840,605),(840,645)])
    f.arrow([(360,870),(360,915),(470,915),(470,960)])
    f.arrow([(840,870),(840,915),(1030,915),(1030,960)])
    f.text(600,580,"UCIe links",18,center=True)
    f.text(600,898,"UCIe links",18,center=True)
    f.text(600,1312,"Arrows show example directions; each link carries traffic in both directions.",17,center=True)
    f.text(600,1338,"Each switch port also needs link termination outside this simplified fabric view.",17,center=True)
    f.finish()


def layers():
    f=Figure(2,"02_layers","The three UCIe layers","Each layer answers a different question about a transfer.")
    f.box(170,230,860,185,"1  Protocol layer",["What does the message mean?","Read, write, response, and transaction information","Examples in UCIe 1.0: PCIe, CXL, and streaming"],"teal")
    f.arrow([(600,415),(600,490)],"FDI",label_at=(625,443))
    f.box(170,490,860,185,"2  Die-to-die adapter",["How is traffic managed over this link?","Applicable CRC / retry, link state, and parameter negotiation","The project's adapter implementation is partial"],"violet")
    f.arrow([(600,675),(600,750)],"RDI",label_at=(625,703))
    f.box(170,750,860,185,"3  Physical layer",["How does information cross the package?","Training, lane handling, clocking, and electrical signaling","PHY implementation is outside this repository"],"gray")
    f.arrow([(600,935),(600,1010)],"Package wires",label_at=(625,962))
    f.box(300,1010,600,110,"Remote chiplet PHY",["Receive the transmitted information"],"blue")
    f.note(1170,"Remember the boundaries",["FDI: protocol <-> adapter.   RDI: adapter <-> PHY.","A 256-bit internal bus is a different quantity from a 256-byte protocol flit."],"amber")
    f.finish(False)


def transfer():
    f=Figure(3,"03_transfer","Follow one transfer from A to B","Architectural example: a DMA on A copies data into B's memory.")
    for x,title,tone in [(54,"1  SEND / CHIPLET A","blue"),(432,"2  FORWARD / SWITCH","amber"),(810,"3  DELIVER / CHIPLET B","teal")]:
        f.panel(x,230,336,840,title,tone)
    chains=[
        (74,[("DMA + local memory",["Software starts the copy"]),("Protocol bridge",["Encode remote request"]),("Adapter TX",["Format and protect traffic"]),("PHY + UCIe link",["Transmit toward switch"])],"blue"),
        (452,[("Link receive",["Terminate incoming link"]),("Parser + ingress FIFO",["Read destination and wait"]),("Route + arbiter",["Choose port, then input"]),("Crossbar + egress",["Forward toward B"])],"amber"),
        (830,[("PHY + adapter RX",["Receive and check traffic"]),("CDC + protocol bridge",["Reconstruct the request"]),("NoC + controller",["Issue destination write"]),("Destination memory",["Store data; return response"])],"teal")]
    for x,blocks,tone in chains:
        for i,(title,lines) in enumerate(blocks):
            y=310+i*185
            f.box(x,y,296,125,title,lines,tone)
            if i<3: f.arrow([(x+148,y+125),(x+148,y+185)])
    f.arrow([(222,990),(222,1110),(410,1110),(410,280),(600,280),(600,310)],"Link A -> switch",label_at=(105,1130),color="#3674B5")
    f.arrow([(600,990),(600,1180),(790,1180),(790,280),(978,280),(978,310)],"Switch -> link B",label_at=(565,1195),color="#27866E")
    f.note(1230,"Request and response are separate messages",["The return path must preserve response identity, ordering, and completion rules."],"gray")
    f.finish(False)


def switch():
    f=Figure(4,"04_switch","Inside the central switch","Example: ingress 0, destination 0x2A, routing mask 0100, egress 2.")
    f.panel(54,220,1092,1010,"Data path and the decisions that control it","amber")
    # Data path stays on the left; control information travels on the right.
    for y,title,lines in [
        (300,"Input flit / port 0",["Project word: 256 bits"]),
        (480,"Parser",["Extract type and destination"]),
        (660,"Ingress FIFO",["Keep the oldest waiting flit"]),
        (840,"Crossbar",["Select the granted input"]),
        (1020,"Egress FIFO + formatter",["Present output on port 2"]),
    ]:
        f.box(95,y,430,120,title,lines,"amber")
        if y<1020: f.arrow([(310,y+120),(310,y+180)])
    f.box(685,300,410,120,"Routing table",["0x2A -> 0100 -> port 2"],"violet")
    f.box(685,510,410,120,"Request matrix",["Which inputs want port 2?"],"violet")
    f.box(685,720,410,140,"Round-robin arbiter",["Choose one waiting input","Grant advances on completion"],"violet")
    f.arrow([(525,710),(600,710),(600,360),(685,360)],"Dest ID",dashed=True,label_at=(545,450))
    f.arrow([(890,420),(890,510)],"Route",dashed=True,label_at=(910,450))
    f.arrow([(890,630),(890,720)],"Requests",dashed=True,label_at=(910,660))
    f.arrow([(685,790),(620,790),(620,900),(525,900)],"Grant",dashed=True,label_at=(548,865))
    f.box(685,1020,410,120,"Software / switch CSR",["Program and inspect routes"],"teal")
    f.arrow([(1095,1040),(1125,1040),(1125,360),(1095,360)],dashed=True)
    f.text(95,1185,"Solid arrows: flit data.  Dashed arrows: control or metadata.",18)
    f.note(1250,"Capacity matters",["A full egress must stop forwarding; ingress readiness must reflect available storage."],"gray")
    f.finish(False)


def tx():
    f=Figure(6,"06_tx","Transmit path on the source chiplet","Planned flow with the existing CRC block shown in context.")
    f.box(250,220,700,120,"DMA / NoC / TileLink bridge",["Produce and encode a remote transaction"],"teal",planned=True)
    f.arrow([(600,340),(600,410)],"Protocol-side / FDI boundary",label_at=(625,365))
    f.panel(175,410,850,620,"UCIe adapter / TX","violet")
    f.box(280,475,640,120,"TX packetizer",["Choose layout and assemble traffic"],"violet",status="PLANNED",planned=True)
    f.arrow([(600,595),(600,640)])
    f.box(280,640,640,145,"CRC generation and placement",["ucie_crc_gen: 1024-bit input -> 16-bit CRC","Formatting logic must place the CRC in the message"],"violet",status="GENERATOR PRESENT / INTEGRATION PLANNED")
    f.arrow([(600,785),(600,830)])
    f.box(280,830,640,125,"TX credit / flow-control manager",["Send only when the required capacity is available"],"violet",status="PLANNED",planned=True)
    f.arrow([(600,955),(600,1115)],"RDI boundary",label_at=(625,1065))
    f.box(280,1115,640,110,"PHY -> package link",["Transfer toward the switch's link receiver"],"gray",planned=True)
    f.note(1250,"Link control runs beside the data path",["The planned RDI controller coordinates state and enables; it is not payload storage."],"amber")
    f.finish()


def rx():
    f=Figure(7,"07_rx","Receive path on the destination chiplet","The RX skeleton is partial; downstream CDC and protocol delivery are planned.")
    f.box(280,215,640,100,"PHY / RDI input",["Traffic arrives from the switch's outgoing link"],"gray",planned=True)
    f.arrow([(600,315),(600,365)])
    f.panel(54,350,1092,625,"UCIe adapter / RX skeleton","violet")
    for y,title,lines in [
        (405,"Flit parser",["Extract fields; placeholder format checks"]),
        (575,"CRC check + error detection",["Compare integrity fields; produce error status"]),
        (795,"Sequence-tagged FIFO",["Arrival order only; no true reordering yet"]),
    ]:
        f.box(140,y,610,120,title,lines,"violet",status="PARTIAL")
    f.arrow([(445,525),(445,575)])
    f.arrow([(445,695),(445,795)],"Good flit",color="#27866E",label_at=(465,736))
    f.box(820,575,280,145,"Retry request",["Capture sequence ID","Pulse retry_req"],"red",status="SKELETON")
    f.arrow([(750,635),(820,635)],color="#B84D4B")
    f.text(835,738,"On an error",16,"#B84D4B")
    f.text(835,770,"Remote replay logic",16)
    f.text(835,796,"is still required.",16)
    f.arrow([(445,915),(445,1030)],"Protocol-side / FDI boundary",label_at=(465,986))
    f.box(140,1030,610,120,"Asynchronous FIFO",["Cross from link clock to NoC clock"],"amber",status="PLANNED",planned=True)
    f.arrow([(445,1150),(445,1200)])
    f.box(140,1200,960,115,"Protocol bridge -> NoC -> memory controller",["For an incoming write: issue a request; return the response separately"],"teal",planned=True)
    f.finish()


def flow():
    f=Figure(5,"05_flow_control","Why a sender sometimes has to wait","Two related ideas: local ready/valid handshakes and link credits.")
    f.panel(54,225,1092,495,"1  Ready / valid at a local interface","blue")
    f.box(100,300,360,115,"Sender",["Presents data A and valid=1"],"blue")
    f.box(740,300,360,115,"Receiver",["ready=0: cannot accept yet"],"amber")
    f.arrow([(460,333),(740,333)],"Data + valid",label_at=(525,300))
    f.arrow([(740,390),(460,390)],"Ready",label_at=(560,425))
    f.text(110,490,"Clock edge",20,INK,True)
    for j,(edge,ready,result) in enumerate([("1","0","A waits"),("2","0","A waits"),("3","1","A transfers")]):
        x=390+j*230
        f.box(x,475,210,160,f"Edge {edge}",["valid = 1",f"ready = {ready}",result],"teal" if ready=="1" else "gray")
    f.text(110,660,"Hold the same data A until an edge where valid AND ready are both 1.",20)
    f.panel(54,770,1092,395,"2  Credits represent remote receive capacity","violet")
    f.box(100,845,360,130,"Sender credit count",["Example starts at 4","Send one credit unit -> 3"],"violet")
    f.box(740,845,360,130,"Remote receive buffer",["Accept one credit unit","Free capacity later"],"violet")
    f.arrow([(460,880),(740,880)],"Traffic",label_at=(550,845))
    f.arrow([(740,950),(600,950),(600,1030),(280,1030),(280,975)],"Credit return",label_at=(450,1058),color="#27866E")
    f.text(110,1120,"At zero credits, wait for capacity to be returned before sending more.",20)
    f.note(1210,"Apply the selected interface rules",["A credit unit is mode-specific; it need not equal one 256-bit project word.","The project's TX credit manager is planned. Switch FIFO backpressure needs completion."],"amber")
    f.finish(False)


def main():
    for build in [system,layers,transfer,switch,flow,tx,rx]:
        build()
    PAGES[0].save(ROOT.parent/"UCIe_Visual_Walkthrough.pdf", "PDF", save_all=True,
                  append_images=PAGES[1:], resolution=290, quality=95,
                  title="UCIe visual walkthrough", author="UCIe-RTL project")
    print("Generated seven SVGs, seven PNGs, and docs/UCIe_Visual_Walkthrough.pdf")


if __name__ == "__main__":
    main()
