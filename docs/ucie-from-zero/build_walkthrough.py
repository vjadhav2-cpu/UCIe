"""Build an independent UCIe introduction. Requires Python 3 and Pillow.

Run: python3 docs/ucie-from-zero/build_walkthrough.py
No project documentation, RTL, existing illustrations, or network resources are read.
The layout and educational examples below are the complete input to this builder.
"""

from html import escape
from math import atan2, cos, sin
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


OUT = Path(__file__).resolve().parent
ASSETS = OUT / "images"
ASSETS.mkdir(exist_ok=True)
WIDTH, HEIGHT, S = 1400, 1750, 2
BG, INK, SOFT = "#FAFAF6", "#122B40", "#506578"
BLUE, TEAL, GOLD, RED = "#2667C9", "#087F75", "#A7620E", "#C04343"
PALE_BLUE, PALE_TEAL, PALE_GOLD = "#E7F0FE", "#DFF2EC", "#FFF0D3"
FONT = Path("/usr/share/fonts/truetype/dejavu")
PAGES = []
CATALOG = []


class Page:
    def __init__(self, num, slug, title, intro, takeaway, source=""):
        self.num, self.slug = num, slug
        self.image = Image.new("RGB", (WIDTH*S, HEIGHT*S), BG)
        self.draw = ImageDraw.Draw(self.image)
        self.svg = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{WIDTH}" height="{HEIGHT}" viewBox="0 0 {WIDTH} {HEIGHT}">',
                    f'<title>{escape(title)}</title><desc>{escape(intro)}</desc>',
                    f'<rect width="{WIDTH}" height="{HEIGHT}" fill="{BG}"/>']
        self.text(75,48,"UCIe / START FROM ZERO",18,SOFT,True)
        self.text(1325,48,f"{num:02} / 10",18,SOFT,True,align="right")
        self.text(75,107,title,49,INK,True)
        self.paragraph(75,187,intro,1190,26)
        self.card(75,1470,1250,125,"white")
        self.text(105,1495,"THE IDEA TO KEEP",15,TEAL,True)
        self.paragraph(105,1530,takeaway,1180,25,INK)
        for i in range(10):
            self.circle(85+i*27,1668,5,BLUE if i<num else "#D9E1E6")
        if source:
            self.text(1325,1658,source,15,SOFT,align="right")
        self.text(75,1706,"Original teaching illustrations. Examples and sizes are schematic.",14,SOFT)
        CATALOG.append((num,slug,title,intro))

    def font(self,size,bold=False):
        return ImageFont.truetype(str(FONT/("DejaVuSans-Bold.ttf" if bold else "DejaVuSans.ttf")),round(size*S))

    def measure(self,text,size,bold=False):
        return self.draw.textlength(text,font=self.font(size,bold))/S

    def text(self,x,y,text,size=24,color=INK,bold=False,align="left"):
        w=self.measure(text,size,bold)
        left=x-w/2 if align=="center" else x-w if align=="right" else x
        if left<0 or left+w>WIDTH or y+size>HEIGHT:
            raise ValueError(f"Text exceeds page: {text}")
        self.draw.text((left*S,y*S),text,font=self.font(size,bold),fill=color,anchor="lt")
        anchor={"left":"start","center":"middle","right":"end"}[align]
        self.svg.append(f'<text x="{x}" y="{y+size*.8}" font-family="DejaVu Sans, sans-serif" font-size="{size}" text-anchor="{anchor}" fill="{color}" font-weight="{700 if bold else 400}">{escape(text)}</text>')

    def paragraph(self,x,y,text,width,size=24,color=SOFT,bold=False):
        lines=[]
        for para in text.split("\n"):
            line=""
            for word in para.split():
                candidate=f"{line} {word}".strip()
                if self.measure(candidate,size,bold)>width and line:
                    lines.append(line); line=word
                else: line=candidate
            lines.append(line)
        for i,line in enumerate(lines): self.text(x,y+i*size*1.45,line,size,color,bold)
        return y+len(lines)*size*1.45

    def card(self,x,y,w,h,fill="white",stroke=None,r=24):
        self.draw.rounded_rectangle((x*S,y*S,(x+w)*S,(y+h)*S),r*S,fill,outline=stroke,width=2*S)
        self.svg.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="{fill}"'+(f' stroke="{stroke}" stroke-width="2"' if stroke else '')+'/>')

    def circle(self,x,y,r,fill):
        self.draw.ellipse(((x-r)*S,(y-r)*S,(x+r)*S,(y+r)*S),fill)
        self.svg.append(f'<circle cx="{x}" cy="{y}" r="{r}" fill="{fill}"/>')

    def line(self,points,color=SOFT,width=3,dashed=False):
        self.svg.append(f'<polyline points="{" ".join(f"{x},{y}" for x,y in points)}" fill="none" stroke="{color}" stroke-width="{width}"'+(' stroke-dasharray="10 8"' if dashed else '')+'/>')
        for (x,y),(a,b) in zip(points,points[1:]):
            if dashed:
                distance=((a-x)**2+(b-y)**2)**.5
                for start in range(0,int(distance),18):
                    end=min(start+10,distance)
                    self.draw.line([(S*(x+(a-x)*t/distance),S*(y+(b-y)*t/distance)) for t in [start,end]],fill=color,width=width*S)
            else: self.draw.line([(x*S,y*S),(a*S,b*S)],fill=color,width=width*S)

    def arrow(self,points,color=BLUE,width=5):
        self.line(points,color,width)
        x,y=points[-1]; a,b=points[-2]; theta=atan2(y-b,x-a)
        tri=[(x,y),(x-18*cos(theta-.48),y-18*sin(theta-.48)),(x-18*cos(theta+.48),y-18*sin(theta+.48))]
        self.draw.polygon([(a*S,b*S) for a,b in tri],fill=color)
        self.svg.append(f'<polygon points="{" ".join(f"{a},{b}" for a,b in tri)}" fill="{color}"/>')

    def badge(self,x,y,n,color=BLUE):
        self.circle(x,y,23,color)
        self.text(x,y-12,str(n),24,"white",True,"center")

    def chip(self,x,y,w,h,name,job,color=BLUE):
        for i in range(6):
            xx=x+30+i*(w-60)/5
            self.line([(xx,y-13),(xx,y+h+13)],"#B6C8CE",6)
        self.card(x,y,w,h,color,r=20)
        self.card(x+16,y+16,w-32,h-32,INK,r=13)
        self.text(x+w/2,y+45,name,29,"white",True,"center")
        self.text(x+w/2,y+94,job,23,"#DCEBF5",align="center")
        for i in range(3):
            self.card(x+32+i*(w-80)/3,y+h-68,(w-100)/3,34,color,r=5)

    def label(self,x,y,title,body,width=510,color=BLUE):
        self.text(x,y,title,28,color,True)
        return self.paragraph(x,y+48,body,width,24)

    def message(self,x,y,w,title,body,color=BLUE,fill=PALE_BLUE):
        self.card(x,y,w,150,fill,color)
        self.text(x+24,y+24,title,25,color,True)
        self.paragraph(x+24,y+70,body,w-48,23)

    def finish(self):
        self.image.save(ASSETS/f"{self.slug}.png",optimize=True)
        (ASSETS/f"{self.slug}.svg").write_text("\n".join(self.svg)+"\n</svg>\n")
        PAGES.append(self.image)


def chiplets():
    p=Page(1,"01_chiplets","One system can use several small chips.",
           "A chiplet is a small silicon chip designed to work with other chips. A package holds them together.",
           "Several chiplets can share the work of one computing system.","Background: source A on page 10")
    p.card(90,360,1220,680,"#EAF0EB","#C7D5CD",40)
    p.text(130,397,"ONE PACKAGE",20,TEAL,True)
    p.chip(180,510,410,230,"Chiplet A","Does calculations",BLUE)
    p.chip(810,510,410,230,"Chiplet B","Looks after memory",TEAL)
    p.card(810,810,410,135,PALE_GOLD)
    p.text(1015,837,"Memory",29,GOLD,True,"center")
    p.text(1015,889,"Stores information",23,GOLD,align="center")
    p.line([(1015,753),(1015,810)],TEAL,4)
    p.label(145,1125,"Chiplet = a team member","Each chiplet has a job. In our example, A calculates and B manages access to memory.",510)
    p.label(765,1125,"Package = their shared home","The package provides physical connections between the chips.",480,TEAL)
    p.finish()


def shared_rules():
    p=Page(2,"02_common_connection","The chips need shared rules.",
           "To exchange information, both ends must agree on how the connection works.",
           "UCIe provides a standardized way for chiplets to communicate.","Background: source A on page 10")
    p.text(700,330,"UCIe",92,BLUE,True,"center")
    p.text(700,450,"Universal Chiplet Interconnect Express",28,SOFT,align="center")
    p.chip(130,620,350,230,"Chiplet A","Sender or receiver",BLUE)
    p.chip(920,620,350,230,"Chiplet B","Sender or receiver",TEAL)
    for y in [675,705,735,765]: p.line([(490,y),(910,y)],"#9FBBDF",5)
    p.arrow([(510,640),(890,640)],BLUE)
    p.arrow([(890,815),(510,815)],GOLD)
    p.text(700,890,"Physical connections inside the package",24,align="center")
    p.card(115,1010,1170,310,"white")
    p.label(155,1050,"Both ends agree on...","Electrical signaling, link operation, and supported ways to carry traffic.",520)
    p.label(755,1050,"The system still decides...","What each message means and what work happens after it arrives.",470,TEAL)
    p.text(155,1260,"Connected chiplets still need compatible protocols and capabilities.",23)
    p.finish()


def read_story():
    p=Page(3,"03_request_and_reply","Watch one request and its reply.",
           "Our story: chiplet A needs a value stored in memory managed by chiplet B.",
           "A request asks for work. A response brings the result back.")
    p.chip(110,400,350,230,"Chiplet A","Needs a value",BLUE)
    p.chip(940,400,350,230,"Chiplet B","Accesses memory",TEAL)
    p.message(500,340,400,"REQUEST","Read location 12.")
    p.arrow([(470,560),(930,560)],BLUE)
    p.badge(510,550,1)
    p.card(940,760,350,220,PALE_GOLD)
    p.text(1115,795,"Memory",30,GOLD,True,"center")
    p.text(1115,856,"Location 12",25,align="center")
    p.text(1115,911,"Value = 42",31,GOLD,True,"center")
    p.arrow([(1115,643),(1115,750)],TEAL)
    p.arrow([(1240,750),(1240,643)],TEAL)
    p.badge(1170,695,2,TEAL)
    p.arrow([(940,590),(870,590),(870,1040),(300,1040),(300,643)],GOLD)
    p.message(430,1100,500,"RESPONSE","The value at location 12 is 42.",GOLD,PALE_GOLD)
    p.badge(980,1040,3,GOLD)
    p.paragraph(130,1320,"Location 12 is an example address: it identifies where to look.\n42 is the example data: the information returned.",1140,24)
    p.finish()


def layers():
    p=Page(4,"04_three_jobs","Three jobs make the link work.",
           "UCIe separates the work into layers. Meet each job before learning its technical name.",
           "The protocol gives meaning, the adapter manages the link, and the PHY handles signals.","Background: source C on page 10")
    p.text(310,310,"CHIPLET A / SEND",21,BLUE,True,"center")
    p.text(1090,310,"CHIPLET B / RECEIVE",21,TEAL,True,"center")
    rows=[(385,"Give the message meaning","Protocol layer",PALE_BLUE,BLUE),
          (670,"Manage link traffic","Die-to-die adapter",PALE_TEAL,TEAL),
          (955,"Send or receive signals","Physical layer / PHY",PALE_GOLD,GOLD)]
    for y,title,term,fill,col in rows:
        for x in [100,880]:
            p.card(x,y,420,160,fill)
            p.text(x+210,y+32,title,23,col,True,"center")
            p.text(x+210,y+94,term,23,align="center")
    for y in [545,830]:
        p.arrow([(310,y),(310,y+125)],BLUE)
        p.arrow([(1090,y+125),(1090,y)],TEAL)
    p.text(360,585,"FDI",21)
    p.text(1140,585,"FDI",21)
    p.text(360,870,"RDI",21)
    p.text(1140,870,"RDI",21)
    p.arrow([(520,1035),(880,1035)],BLUE)
    p.text(700,995,"Package wires",22,align="center")
    p.card(130,1225,1140,175,"white")
    p.paragraph(165,1258,"FDI: Flit-aware Die-to-Die Interface (protocol <-> adapter).\nRDI: Raw Die-to-Die Interface (adapter <-> PHY).\nAn interface is the boundary where two blocks exchange signals.",1070,23)
    p.finish()


def chunks():
    p=Page(5,"05_message_chunks","A message can travel in smaller pieces.",
           "A large message may need several transfer units. In flit-based operation, these units are called flits.",
           "A message describes the work. Flits are units used to carry and control traffic.","Background: source C on page 10")
    p.card(145,355,1110,185,INK)
    p.text(700,392,"ONE MESSAGE",22,"#BDCFDE",True,"center")
    p.text(700,451,"Here is the data you requested.",36,"white",True,"center")
    p.arrow([(700,540),(700,655)],BLUE)
    for i in range(4):
        x=145+i*285
        p.card(x,690,255,185,PALE_BLUE,BLUE)
        p.text(x+127,730,f"Flit {i+1}",30,BLUE,True,"center")
        p.text(x+127,795,f"Piece {i+1}",24,align="center")
    p.text(700,920,"Four pieces are shown only to illustrate the idea.",23,align="center")
    p.card(145,1020,1110,335,"white")
    p.text(185,1060,"And what is the information made of?",28,INK,True)
    for i,bit in enumerate("00101010"):
        x=190+i*80
        p.card(x,1140,62,72,PALE_TEAL)
        p.text(x+31,1158,bit,32,TEAL,True,"center")
    p.text(870,1162,"8 bits = 1 byte",27,TEAL,True)
    p.paragraph(185,1260,"A bit is a 0 or 1. Actual flit sizes and fields depend on the selected format.",1020,24)
    p.finish()


def startup():
    p=Page(6,"06_prepare_the_link","First, make the connection ready.",
           "The two endpoints prepare the physical connection and agree on supported operating choices before normal traffic starts.",
           "Link startup establishes a usable connection and compatible operating settings.","Background: source B on page 10")
    for i,(x,title,body,fill,col) in enumerate([
        (95,"Prepare","Check and train the physical connection.",PALE_BLUE,BLUE),
        (515,"Agree","Exchange capabilities and choose supported settings.",PALE_TEAL,TEAL),
        (935,"Transfer","Begin normal traffic when the link is ready.",PALE_GOLD,GOLD)]):
        p.card(x,380,370,315,fill)
        p.badge(x+45,425,i+1,col)
        p.text(x+35,490,title,34,col,True)
        p.paragraph(x+35,553,body,300,25)
    p.arrow([(470,530),(505,530)],BLUE)
    p.arrow([(890,530),(925,530)],TEAL)
    p.text(700,745,"A simplified overview, not an exact state-machine sequence.",22,align="center")
    p.chip(125,950,310,225,"Endpoint A","PHY",BLUE)
    p.chip(965,950,310,225,"Endpoint B","PHY",TEAL)
    for y in [1025,1055,1085]: p.line([(450,y),(950,y)],BLUE,5)
    p.text(700,970,"Main-band / primary traffic",23,BLUE,align="center")
    p.line([(450,1150),(950,1150)],TEAL,4,True)
    p.text(700,1195,"Sideband / management",23,TEAL,align="center")
    p.paragraph(145,1320,"A lane is a physical data path. Several lanes carry information in parallel.\nSideband supports tasks such as startup coordination and management.",1110,24)
    p.finish()


def reliability():
    p=Page(7,"07_detect_and_retry","Check for damage along the way.",
           "Electrical transfers can suffer bit errors. A supported CRC-and-retry mechanism helps recover from detected corruption.",
           "CRC detects corruption. Retry sends traffic again; CRC itself does not repair it.","Background: sources B and C on page 10")
    p.message(105,340,470,"SEND","Data + calculated check bits",BLUE,PALE_BLUE)
    p.message(825,340,470,"RECEIVE","Recalculate and compare",TEAL,PALE_TEAL)
    p.arrow([(575,415),(815,415)],BLUE)
    p.circle(700,415,22,RED)
    p.text(700,400,"!",30,"white",True,"center")
    p.text(700,520,"A bit changes",26,RED,True,"center")
    p.text(700,565,"0 -> 1",45,RED,True,"center")
    p.arrow([(1060,490),(1060,720)],TEAL)
    p.card(825,720,470,200,"#FCE7E5")
    p.text(1060,755,"Checks do not match",28,RED,True,"center")
    p.text(1060,820,"Detected error",25,RED,align="center")
    p.arrow([(825,820),(340,820),(340,490)],RED)
    p.text(550,755,"Request recovery",25,RED,True,"center")
    p.card(105,1005,1190,295,"white")
    p.label(145,1045,"CRC","Cyclic Redundancy Check: check bits calculated from protected data.",505)
    p.label(775,1045,"Retry","The sender retains traffic so it can replay it under the recovery rules.",460,TEAL)
    p.paragraph(145,1230,"This is the idea behind recovery. Availability and exact rules depend on the mode.",1090,23)
    p.finish()


def capacity():
    p=Page(8,"08_wait_for_space","Sometimes the receiver needs time.",
           "Incoming traffic may arrive faster than it can be processed. A buffer provides temporary storage.",
           "Flow control coordinates sending with available receive capacity.")
    p.chip(115,390,350,230,"Sender","Has more to send",BLUE)
    p.text(965,370,"Receiver's buffer",29,TEAL,True,"center")
    for i in range(3):
        x=750+i*175
        p.card(x,445,150,165,PALE_TEAL,TEAL)
        p.text(x+75,485,chr(65+i),48,TEAL,True,"center")
        p.text(x+75,558,"occupied",18,TEAL,align="center")
    p.arrow([(480,500),(700,500)],BLUE)
    p.line([(720,460),(720,540)],RED,7)
    p.text(605,555,"Wait",29,RED,True,"center")
    p.card(125,765,1150,385,"white")
    p.badge(175,825,1)
    p.text(225,807,"The buffer is full: hold more traffic upstream.",27,INK,True)
    p.badge(175,930,2,TEAL)
    p.text(225,912,"The receiver processes an entry and frees space.",27,INK,True)
    p.badge(175,1035,3,GOLD)
    p.text(225,1017,"Sending resumes when the applicable rules allow it.",27,INK,True)
    p.paragraph(145,1240,"The technical name is flow control. Some interfaces account for capacity with credits. Others use handshake signals. The exact mechanism depends on the protocol and interface.",1100,25)
    p.text(145,1390,"This queue illustrates the concept; it is not a UCIe wire-level signaling diagram.",21)
    p.finish()


def whole_journey():
    p=Page(9,"09_whole_journey","Now follow the complete journey.",
           "Return to our example: A asks for the value at location 12. B accesses memory and sends back 42.",
           "Both ends prepare, transfer, check, and interpret traffic to complete an operation.")
    p.card(90,325,500,900,PALE_BLUE)
    p.card(810,325,500,900,PALE_TEAL)
    p.text(340,365,"CHIPLET A",29,BLUE,True,"center")
    p.text(1060,365,"CHIPLET B",29,TEAL,True,"center")
    blocks=[(465,"Request / response","Give meaning to the traffic"),
            (715,"Adapter","Manage supported link functions"),
            (965,"PHY","Turn data into or from signals")]
    for y,title,body in blocks:
        for x,col in [(125,BLUE),(845,TEAL)]:
            p.card(x,y,430,150,"white")
            p.text(x+215,y+30,title,28,col,True,"center")
            p.text(x+215,y+90,body,20,align="center")
    p.arrow([(295,615),(295,715)],BLUE)
    p.arrow([(295,865),(295,965)],BLUE)
    p.arrow([(555,1020),(845,1020)],BLUE)
    p.arrow([(1015,965),(1015,865)],BLUE)
    p.arrow([(1015,715),(1015,615)],BLUE)
    p.arrow([(1105,615),(1105,715)],GOLD)
    p.arrow([(1105,865),(1105,965)],GOLD)
    p.arrow([(845,1085),(555,1085)],GOLD)
    p.arrow([(385,965),(385,865)],GOLD)
    p.arrow([(385,715),(385,615)],GOLD)
    p.text(700,975,"Read 12",20,BLUE,True,"center")
    p.text(700,1120,"Value 42",20,GOLD,True,"center")
    p.text(700,1180,"Package connection",20,align="center")
    p.card(125,1270,1150,145,"white")
    p.paragraph(160,1300,"Blue: the read request travels from A to B.\nGold: the response carrying 42 travels from B to A.\nB's memory-access logic performs the read after interpreting the request.",1080,23)
    p.finish()


def glossary():
    p=Page(10,"10_quick_dictionary","You now have the essential vocabulary.",
           "Read the story again and use these short definitions whenever a technical word feels unfamiliar.",
           "Chiplets do the work. UCIe provides the standardized connection between them.")
    terms=[("Chiplet","A separate small silicon chip in a larger system."),
           ("Package","The structure that houses and connects the chips."),
           ("Protocol","Rules for interpreting requests and responses."),
           ("Adapter","Logic coordinating supported link functions."),
           ("PHY","Physical-layer logic and electrical signaling."),
           ("Flit","A unit used to carry and control traffic."),
           ("Lane","A physical data path across the connection."),
           ("CRC / retry","Detect corruption / send traffic again."),
           ("Buffer","Temporary storage for waiting traffic."),
           ("Flow control","Coordinate traffic with available capacity.")]
    for i,(term,meaning) in enumerate(terms):
        x=110+(i%2)*650; y=320+(i//2)*160
        p.text(x,y,term,26,BLUE if i%2==0 else TEAL,True)
        p.paragraph(x,y+45,meaning,535,23)
    p.card(90,1165,1220,245,"white")
    p.text(125,1190,"Primary sources for the underlying concepts",23,INK,True)
    p.text(125,1240,"A  UCIe Consortium / Specifications",19)
    p.text(125,1272,"uciexpress.org/specifications",18,BLUE)
    p.text(125,1315,"B  UCIe Consortium / Introduction webinar Q&A",19)
    p.text(125,1347,"uciexpress.org/post/introduction-to-ucie-webinar-q-a-recap",17,BLUE)
    p.text(780,1240,"C  UCIe specification, revision 1.1",19)
    p.text(780,1272,"Sections 1.1, 3.3, 3.7 and 3.8",18)
    p.paragraph(780,1312,"Full source links and scope notes are included in the companion README.",480,18)
    p.finish()


def main():
    for build in [chiplets,shared_rules,read_story,layers,chunks,startup,reliability,capacity,whole_journey,glossary]:
        build()
    PAGES[0].save(OUT/"UCIe_From_Zero.pdf","PDF",save_all=True,
                  append_images=PAGES[1:],resolution=340,quality=95,
                  title="UCIe from zero",author="Original educational walkthrough")
    # Keep the preview independently viewable in chat or an image viewer.
    preview=Image.new("RGB",(1250,3*555+555),"#E4E9E7")
    d=ImageDraw.Draw(preview)
    for i,(im,(_,slug,_,_)) in enumerate(zip(PAGES,CATALOG)):
        thumb=im.copy(); thumb.thumbnail((390,500))
        x=15+(i%3)*415; y=15+(i//3)*555
        preview.paste(thumb,(x,y))
        d.text((x,y+510),slug,fill=INK)
    preview.save(OUT/"preview.png",optimize=True)
    print("Generated ten illustrated pages, SVG sources, PDF, and preview.")


if __name__=="__main__":
    main()
