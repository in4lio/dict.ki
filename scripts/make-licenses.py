#!/usr/bin/env python3
"""Collects the licence texts of the Swift packages that go into the app, for its page "Licences and sources".

Reads the packages pinned in the project's Package.resolved, takes the licence and notice files from their SwiftPM
checkouts, and writes DictKI/Resources/licenses.json, which the app ships. mlx-swift compiles further code into the app
(MLX, mlx-c, fmt, nlohmann json, metal-cpp, PocketFFT), whose notices are taken too.

The file is not kept in git: some notices name their authors' e-mail addresses, and the public repository takes none
(scripts/check-public.sh). It is built before every build of the app, as scripts/install-on-iphone.sh does, from the
checkouts the build uses. A checkout at another revision than its pin stops the script.

    /usr/bin/python3 -I scripts/make-licenses.py [checkouts folder]

The checkouts folder defaults to .xcbuild-app/SourcePackages/checkouts, then .xcbuild-sim/SourcePackages/checkouts.
"""

import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
RESOLVED = ROOT / "DictKI.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
OUT = ROOT / "DictKI/Resources/licenses.json"

# Code that mlx-swift compiles into the app from its own folders, each under its own licence.
MLX_PARTS = [
    ("MLX", "Source/Cmlx/mlx/LICENSE"),
    ("mlx-c", "Source/Cmlx/mlx-c/LICENSE"),
    ("{fmt}", "Source/Cmlx/fmt/LICENSE"),
    ("JSON for Modern C++ (nlohmann)", "Source/Cmlx/json/LICENSE.MIT"),
    ("metal-cpp", "Source/Cmlx/metal-cpp/LICENSE.txt"),
]
POCKETFFT = "Source/Cmlx/mlx/mlx/3rdparty/pocketfft.h"


def kind(text):
    if "Apache License" in text and "Version 2.0" in text:
        return "Apache-2.0"
    if "Permission is hereby granted, free of charge" in text:
        return "MIT"
    if "Redistribution and use in source and binary forms" in text:
        return "BSD-3-Clause" if "Neither the name" in text else "BSD-2-Clause"
    return "notice"


def read(path):
    return path.read_text(encoding="utf-8", errors="replace").strip()


def checkouts_folder():
    if len(sys.argv) > 1:
        return pathlib.Path(sys.argv[1])
    for candidate in (".xcbuild-app", ".xcbuild-sim"):
        folder = ROOT / candidate / "SourcePackages/checkouts"
        if folder.is_dir():
            return folder
    sys.exit("no SwiftPM checkouts found: build the app once, or name the folder")


def main():
    folder = checkouts_folder()
    pins = json.loads(RESOLVED.read_text())["pins"]
    packages = []
    for pin in sorted(pins, key=lambda p: p["identity"]):
        url = pin["location"].removesuffix(".git")
        name = url.rsplit("/", 1)[-1]
        checkout = folder / name
        if not checkout.is_dir():
            sys.exit(f"no checkout of {name} in {folder}")
        revision = subprocess.run(["git", "-C", str(checkout), "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
        if revision != pin["state"]["revision"]:
            sys.exit(f"{name}: the checkout is at {revision[:12]}, the pin at {pin['state']['revision'][:12]}")
        texts = []
        for file in sorted(checkout.iterdir()):
            if file.is_file() and file.name.upper().startswith(("LICENSE", "LICENCE", "NOTICE", "COPYING")):
                text = read(file)
                texts.append({"title": f"{name}, {file.name}", "kind": "notice" if file.name.upper().startswith("NOTICE") else kind(text), "text": text})
        if name == "mlx-swift":
            for title, relative in MLX_PARTS:
                text = read(checkout / relative)
                texts.append({"title": title, "kind": kind(text), "text": text})
            header = read(checkout / POCKETFFT)
            notice = header.split("/*", 1)[1].split("*/", 1)[0].strip()
            texts.append({"title": "PocketFFT", "kind": kind(notice), "text": notice})
        if not texts:
            sys.exit(f"{name}: no licence file")
        packages.append({"name": name, "version": pin["state"].get("version") or revision[:12], "url": url, "texts": texts})
    OUT.write_text(json.dumps({"packages": packages}, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(f"wrote {OUT.relative_to(ROOT)}: {len(packages)} packages, {sum(len(p['texts']) for p in packages)} texts")


if __name__ == "__main__":
    main()
