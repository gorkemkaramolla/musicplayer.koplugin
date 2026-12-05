"""Build the Touch extension and optional KOReader plugin from this checkout."""
import argparse
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("runtime", help="KOReader kindle (K5, armel) release ZIP")
parser.add_argument("output", help="new Kindle installation ZIP")
args = parser.parse_args()
extension = "extensions/musicplayer/"
plugin = "koreader/plugins/musicplayer.koplugin/"

with ZipFile(args.runtime) as runtime, ZipFile(args.output, "x", ZIP_DEFLATED) as package:
    for src, dst in [
        ("koreader/luajit", "luajit"),
        ("koreader/common/dkjson.lua", "dkjson.lua"),
        ("koreader/data/ca-bundle.crt", "data/ca-bundle.crt"),
        ("koreader/COPYING", "COPYING.koreader"),
    ]:
        info = runtime.getinfo(src)
        data = runtime.read(info)
        info.filename = extension + dst
        package.writestr(info, data)
    for name in ("config.xml", "menu.json", "engine.lua", "control.lua", "ipc.lua",
                 "process.lua", "run.sh", "NOTICE"):
        package.write(root / "kindle" / name, extension + name)
    for name in ("audio.lua", "stations.lua", "tags.lua", "mp4.lua", "mp4adts.lua"):
        package.write(root / name, extension + name)
    for path in [*root.glob("*.lua"), *root.glob("icons/**/*.svg")]:
        package.write(path, plugin + path.relative_to(root).as_posix())
