"""Package the clean Vite output for Chrome Web Store before native builds."""

import json
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile


def main():
    dist = Path("dist")
    manifest = json.loads((dist / "manifest.json").read_text(encoding="utf-8"))
    source = json.loads(Path("public/manifest.json").read_text(encoding="utf-8"))
    manifest.pop("key")
    manifest["name"] = source["name"]
    output = Path("review") / f"PrettyLisaVPN-Chrome-{manifest['version']}-webstore.zip"
    output.parent.mkdir(exist_ok=True)
    with ZipFile(output, "w", compression=ZIP_DEFLATED) as archive:
        archive.writestr("manifest.json", json.dumps(manifest, indent=2))
        for path in sorted(dist.rglob("*")):
            if not path.is_file() or path == dist / "manifest.json":
                continue
            relative = path.relative_to(dist)
            if relative.parts[0] not in {
                "_locales", "assets", "flags", "fonts", "licenses", "background.js",
                "build-identity.json", "icon.png", "logo.svg", "popup.html", "popup.js",
            }:
                raise ValueError(f"Expected clean browser build, found {relative}")
            archive.write(path, relative)


if __name__ == "__main__":
    main()
