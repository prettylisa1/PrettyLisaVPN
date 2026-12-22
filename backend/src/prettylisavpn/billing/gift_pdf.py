"""Approved single-page certificate. Render only in memory, without purchaser data."""

import json
from io import BytesIO
from pathlib import Path
from threading import Lock

from reportlab.graphics import renderPDF
from reportlab.graphics.barcode.qr import QrCodeWidget
from reportlab.graphics.shapes import Drawing
from reportlab.lib.colors import HexColor as C
from reportlab.pdfbase import pdfmetrics as fm
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfgen.canvas import Canvas

ASSETS = Path(__file__).with_name("gift_assets")
TERMS = {1: "на 1 месяц", 3: "на 3 месяца", 12: "на 1 год", 1200: "пожизненно ∞"}
W, H = 480, 676
_render_lock = Lock()
for weight in (400, 500, 600, 700):
    fm.registerFont(TTFont(str(weight), str(ASSETS / f"{weight}-static.ttf")))


def certificate(code: str, months: int, origin: str) -> bytes:
    with _render_lock:
        return _render(code, months, origin + "/account/")


def _render(code: str, months: int, url: str) -> bytes:
    out = BytesIO()
    c = Canvas(out, pagesize=(W, H))
    c.setTitle("PrettyLisaVPN · подарочный сертификат")
    c.setAuthor("PrettyLisaVPN")
    deep = "#2C016D"
    purple = "#5F22D9"
    ink = "#21132F"
    muted = "#544B65"
    white = "#FFFFFF"
    mint = "#51D6CA"

    def bg(col: str) -> None:
        c.setFillColor(C(col))

    def box(x: float, y: float, w: float, h: float, r: float, col: str) -> None:
        bg(col)
        c.roundRect(x, H - y - h, w, h, r, fill=1, stroke=0)

    def txt(
        x: float,
        y: float,
        s: str,
        size: float = 12,
        weight: int = 400,
        col: str = ink,
        align: str = "left",
    ) -> None:
        c.setFont(str(weight), size)
        bg(col)
        {"left": c.drawString, "center": c.drawCentredString, "right": c.drawRightString}[align](
            x, H - y, s
        )

    def path(a: list[tuple[float, ...]], colour: str) -> None:
        p = c.beginPath()
        p.moveTo(*a[0])
        for b in a[1:]:
            if len(b) == 2:
                p.lineTo(*b)
            else:
                p.curveTo(*b)
        p.close()
        bg(colour)
        c.drawPath(p, stroke=0, fill=1)

    def star(x: float, y: float, r: float, col: str) -> None:
        c.saveState()
        c.translate(x, H - y)
        c.scale(r, r)
        path(
            [
                (0, 1),
                (0.12, 0.22, 0.22, 0.12, 1, 0),
                (0.22, -0.12, 0.12, -0.22, 0, -1),
                (-0.12, -0.22, -0.22, -0.12, -1, 0),
                (-0.22, 0.12, -0.12, 0.22, 0, 1),
            ],
            col,
        )
        c.restoreState()

    box(0, 0, W, H, 0, "#F6F3FC")
    c.saveState()
    p = c.beginPath()
    p.rect(0, H - 301, W, 301)
    c.clipPath(p, stroke=0)
    c.linearGradient(0, H - 280, 460, H, [C("#260453"), C("#40098D"), C(purple)], extend=True)
    for i in range(6):
        c.setLineWidth(0.6)
        c.setStrokeColor(C("#8149DA"))
        c.setStrokeAlpha(0.48)
        c.circle(386, H - 170, 107 + 14 * i, fill=0)
    c.restoreState()
    c.saveState()
    c.translate(31 - 45 * 0.22, H - 53 - 46.5 * 0.22)
    c.scale(0.0165, 0.0165)
    bg(white)
    lock = c.beginPath()
    for operators, points in json.loads((ASSETS / "lock.json").read_text()):
        offset = 0
        for op in operators:
            n = (2, 2, 6, 0)[op]
            (lock.moveTo, lock.lineTo, lock.curveTo, lock.close)[op](*points[offset : offset + n])
            offset += n
    c.drawPath(lock, fill=1, stroke=0, fillMode=0)
    c.restoreState()
    txt(57, 46, "PrettyLisaVPN", 16, 600, white)
    txt(449, 44, "подарочный сертификат", 11, 500, white, "right")
    txt(30, 111, "вам дарят", 33, 500, white)
    txt(28, 158, "premium", 46, 700, white)
    txt(31, 198, TERMS[months], 26, 600, mint)
    for sx, sy, sr, colour in [
        (284, 89, 8, mint),
        (443, 110, 6, white),
        (305, 214, 5, "#D6BDFF"),
        (457, 192, 9, mint),
        (274, 153, 3, white),
        (402, 69, 4, mint),
        (321, 72, 3, white),
        (422, 233, 4, white),
    ]:
        star(sx, sy, sr, colour)
    c.saveState()
    c.translate(366, H - 161)
    c.rotate(-11)
    c.scale(0.98, 0.98)
    # Folded box, lid and satin ribbon
    path([(-63, 17), (5, 5), (5, -73), (-63, -57)], "#BD92FB")
    path([(5, 5), (62, 25), (62, -51), (5, -73)], "#8850DB")
    path([(-63, 17), (5, 5), (62, 25), (62, 8), (5, -12), (-63, 3)], "#6730B6")
    path([(-39, 13), (-21, 10), (-21, -67), (-39, -63)], "#54E5D5")
    path([(26, 13), (43, 19), (43, -58), (26, -65)], "#2ABDAF")
    path([(-70, 35), (0, 56), (69, 42), (4, 19)], "#EBDFFF")
    path([(-70, 35), (4, 19), (4, -4), (-70, 12)], "#D7B3FF")
    path([(4, 19), (69, 42), (69, 19), (4, -4)], "#A470F3")
    path([(-45, 29), (22, 51), (41, 47), (-25, 25), (-25, 2), (-45, 7)], "#72F2E0")
    path([(-43, 43), (-23, 49), (48, 35), (48, 12), (29, 5), (29, 28)], "#45D3C5")
    path([(-43, 43), (-23, 49), (48, 35), (29, 28)], "#9EFFEF")
    path([(1, 40), (-37, 25, -63, 57, -48, 75), (-33, 91, -4, 69, 1, 40)], "#25B7AE")
    path([(0, 40), (-18, 77, -49, 85, -46, 61), (-58, 92, -14, 105, 4, 43)], "#A5F8EA")
    path([(-6, 44), (-27, 42, -40, 48, -42, 60), (-32, 73, -15, 58, -6, 44)], "#57249B")
    path([(0, 38), (11, 83, 43, 94, 49, 73), (55, 53, 28, 34, 0, 38)], "#51D6CA")
    path([(0, 38), (20, 69, 42, 87, 49, 66), (53, 92, 16, 104, -4, 42)], "#9BFFEA")
    path([(7, 43), (30, 45, 41, 54, 43, 66), (38, 77, 19, 59, 7, 43)], "#38116E")
    path(
        [(-1, 43), (-21, 41, -39, 33, -53, 18), (-43, 20), (-45, 11), (-28, 27, -16, 33, 1, 35)],
        "#37B7AE",
    )
    path(
        [(0, 45), (26, 45, 39, 34, 55, 18), (43, 21), (43, 11), (30, 28, 16, 34, -1, 34)], "#62E6D8"
    )
    bg("#B9FFF2")
    c.roundRect(-10, 32, 20, 19, 6, fill=1, stroke=0)
    c.restoreState()
    box(24, 245, 432, 126, 17, "#E7DFF6")
    box(24, 241, 432, 126, 17, white)
    txt(240, 269, "код сертификата", 13, 500, purple, "center")
    txt(240, 302, code, 25, 600, deep, "center")
    c.setDash(3, 3)
    c.setLineWidth(1)
    c.setStrokeColor(C("#D8C8F5"))
    c.line(36, H - 320, 444, H - 320)
    c.setDash()
    for x in [24, 456]:
        bg("#F6F3FC")
        c.circle(x, H - 320, 8, fill=1, stroke=0)
    txt(240, 347, "одноразовый код · активируйте в своём аккаунте", 11, 400, muted, "center")
    txt(32, 404, "что входит в подарок", 19, 600, deep)
    txt(32, 429, "PrettyLisaVPN шифрует соединение и позволяет выбирать", 13, 400)
    txt(32, 447, "страну сервера. с premium можно пользоваться VPN", 13, 400)
    txt(32, 465, "без ограничений по времени на 5 устройствах.", 13, 400)
    txt(32, 506, "как активировать", 19, 600, deep)
    for i, (y, lines) in enumerate(
        [
            (534, ["войдите в личный кабинет на сайте", "или в приложении PrettyLisaVPN."]),
            (575, ["в разделе оплаты откройте", "«промокод или сертификат»."]),
            (616, ["введите код, нажмите «применить»,", "затем «активировать сертификат»."]),
        ]
    ):
        bg("#E8DFFD")
        c.circle(43, H - y + 3, 10, stroke=0, fill=1)
        txt(43, y + 1, str(i + 1), 11, 600, purple, "center")
        for j, line in enumerate(lines):
            txt(62, y + 16 * j, line, 12, 400)
    box(335, 507, 112, 112, 12, white)
    drawing = Drawing(106, 106)
    drawing.add(QrCodeWidget(url, barWidth=106, barHeight=106, barFillColor=C(deep), barLevel="M"))
    renderPDF.draw(drawing, c, 338, H - 616)
    txt(391, 632, "открыть кабинет", 11, 500, purple, "center")
    c.linkURL(url, (330, H - 640, 451, H - 505), relative=0, thickness=0)
    txt(32, 661, "если у вас уже есть premium, подарок продлит оплаченный срок.", 11, 400, muted)
    c.showPage()
    c.save()
    return out.getvalue()
