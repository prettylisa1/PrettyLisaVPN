"""Render Android launcher paths into an opaque iOS icon (Pillow, resvg-py)."""
from io import BytesIO
import xml.etree.ElementTree as ET

from PIL import Image
from resvg_py import svg_to_bytes


def render_launcher(source, destination):
    vector = ET.parse(source).getroot()
    android = "{http://schemas.android.com/apk/res/android}"
    group = vector.find("group")
    x, y = (group.get(android + k) for k in ("pivotX", "pivotY"))
    sx, sy = (group.get(android + k) for k in ("scaleX", "scaleY"))
    width, height = (vector.get(android + k) for k in ("viewportWidth", "viewportHeight"))
    paths = "".join(
        f'<path fill="{p.get(android + "fillColor")}" d="{p.get(android + "pathData")}"/>'
        for p in group.findall("path")
    )
    svg = (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 {width} {height}">'
        f'<rect width="100%" height="100%" fill="{vector.find("path").get(android + "fillColor")}"/>'
        f'<g fill-rule="evenodd" transform="translate({x} {y}) scale({sx} {sy}) translate(-{x} -{y})">'
        f'{paths}</g></svg>'
    )
    Image.open(BytesIO(svg_to_bytes(svg_string=svg))).convert("RGB").save(destination)
