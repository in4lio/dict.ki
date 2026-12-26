#!/usr/bin/env python3
"""Collects the licence texts of the Swift packages that go into the app, for its page "Licences and sources".

Reads the packages pinned in the project's Package.resolved, takes the licence and notice files from their SwiftPM
checkouts, and writes DictKI/Resources/licenses.json, which the app ships. Some packages compile code of others into the
app from their own folders (mlx-swift: MLX, mlx-c, fmt, nlohmann json, metal-cpp, PocketFFT and smaller pieces;
mlx-swift-lm: XGrammar with picojson and DLPack). Their notices are taken too, each from its own file or from the
comment at the head of the source.

The script stops rather than write an incomplete file: when a checkout is not at its pin or has local changes, when the
licence files of a package are not the ones listed in EXPECTED, or when a notice is not where it was. A dependency
update that moves a notice therefore stops the build of the app until this script is updated for it.

The file is not kept in git: some notices name their authors' e-mail addresses, and the public repository takes none
(scripts/check-public.sh). It is built before every build of the app, as scripts/install-on-iphone.sh and
scripts/archive-for-app-store.sh do, from the checkouts the build uses.

    /usr/bin/python3 -I scripts/make-licenses.py [checkouts folder]

The checkouts folder defaults to .xcbuild-app/SourcePackages/checkouts, then .xcbuild-sim/SourcePackages/checkouts.
"""

import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
RESOLVED = ROOT / "DictKI.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
OUT = ROOT / "DictKI/Resources/licenses.json"

# The licence and notice files at the top of each package's checkout, as they were when this list was last checked.
EXPECTED = {
    "EventSource": ["LICENSE.md"],
    "mlx-swift": ["LICENSE"],
    "mlx-swift-lm": ["LICENSE"],
    "swift-asn1": ["LICENSE.txt", "NOTICE.txt"],
    "swift-collections": ["LICENSE.txt"],
    "swift-crypto": ["LICENSE.txt", "NOTICE.txt"],
    "swift-huggingface": ["LICENSE"],
    "swift-jinja": ["LICENSE"],
    "swift-numerics": ["LICENSE.txt"],
    "swift-syntax": ["LICENSE.txt"],
    "swift-transformers": ["LICENSE"],
    "yyjson": ["LICENSE"],
}

# Code that a package compiles into the app from its own folders, under its own licence: (title, path in the checkout,
# how the text is taken, a phrase the text must hold, and a line to add, if any). "file" takes the whole file; "head"
# takes the first comment of a source file that holds the phrase, which is where these sources keep their licence;
# "copyright" takes only the copyright lines of that comment, for a header that names its licence nowhere.
EMBEDDED = {
    "mlx-swift": [
        ("MLX", "Source/Cmlx/mlx/LICENSE", "file", "Apple Inc."),
        ("mlx-c", "Source/Cmlx/mlx-c/LICENSE", "file", "ml-explore"),
        ("{fmt}", "Source/Cmlx/fmt/LICENSE", "file", "Victor Zverovich"),
        ("metal-cpp", "Source/Cmlx/metal-cpp/LICENSE.txt", "file", "Apache License"),
        ("PocketFFT", "Source/Cmlx/mlx/mlx/3rdparty/pocketfft.h", "head", "Max-Planck-Society"),
        ("SmallVector (V8), in MLX", "Source/Cmlx/mlx/mlx/small_vector.h", "head", "the V8 project authors"),
        ("ThreadPool, in MLX", "Source/Cmlx/mlx/mlx/threadpool.h", "head", "Jakob Progsch"),
        ("expm1f, in MLX", "Source/Cmlx/mlx/mlx/backend/metal/kernels/expm1f.h", "head", "Norbert Juffa"),
        ("cexpf (Thrust), in MLX", "Source/Cmlx/mlx/mlx/backend/metal/kernels/cexpf.h", "head", "NVIDIA Corporation"),
    ],
    "mlx-swift-lm": [
        ("XGrammar", "Libraries/MLXCXGrammar/xgrammar/LICENSE", "file", "Apache License"),
        ("XGrammar, NOTICE", "Libraries/MLXCXGrammar/xgrammar/NOTICE", "file", "XGrammar Contributors"),
        ("picojson, in XGrammar", "Libraries/MLXCXGrammar/xgrammar/3rdparty/picojson/picojson.h", "head", "Kazuho Oku"),
        ("DLPack, in XGrammar", "Libraries/MLXCXGrammar/xgrammar/3rdparty/dlpack/include/dlpack/dlpack.h", "copyright",
         "by Contributors", "DLPack (https://github.com/dmlc/dlpack) is distributed under the Apache License, Version 2.0, "
                            "whose text is above, under XGrammar."),
    ],
}

# JSON for Modern C++ (nlohmann), in mlx-swift: one MIT licence, and the header names the authors of the pieces it took
# in (Hedley, the UTF-8 decoder, Grisu2, Abseil). The text is that list and the licence.
NLOHMANN_HEADER = "Source/Cmlx/json/single_include/nlohmann/json.hpp"
NLOHMANN_LICENSE = "Source/Cmlx/json/LICENSE.MIT"

# MLX's loader of NumPy files (mlx/io/load.cpp) says it is adapted from supervised-lda, whose licence is not in the
# checkout. Its text, from https://github.com/angeloskath/supervised-lda/blob/master/LICENSE (checked 26 December 2026):
NUMPY_LOADER = ("mlx/mlx/io/load.cpp", "angeloskath/supervised-lda", """The MIT License (MIT)

Copyright (c) 2016 Angelos Katharopoulos & Despoina Paschalidou

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.""")


def stop(message):
    sys.exit(f"make-licenses: {message}")


def kind(text):
    if "Apache License" in text and "Version 2.0" in text:
        return "Apache-2.0"
    if "Permission is hereby granted, free of charge" in text:
        return "MIT"
    if "Redistribution and use in source and binary forms" in text:
        return "BSD-3-Clause" if "Neither the name" in text else "BSD-2-Clause"
    if "Permission is granted to anyone to use this software for any purpose" in text:
        return "Zlib"
    return "notice"


def read(path):
    try:
        text = path.read_text(encoding="utf-8").strip()
    except (OSError, UnicodeDecodeError) as error:
        stop(f"cannot read {path}: {error}")
    if not text:
        stop(f"{path} is empty")
    return text


def comments(source):
    """The comments of a source file in their order, without their comment marks: a /* */ block, or a run of // lines.
    The leading "*" of a block's lines is dropped only when every line of the block has one, so that a list in the
    block keeps its marks."""
    for match in re.finditer(r"/\*!?(.*?)\*/|(?:^[ \t]*//[^\n]*\n?)+", source, re.S | re.M):
        if match.group(1) is not None:
            lines = match.group(1).strip("\n").splitlines()
            starred = [line for line in lines if line.strip()]
            if starred and all(line.lstrip().startswith("*") for line in starred):
                lines = [re.sub(r"^\s*\* ?", "", line) for line in lines]
        else:
            lines = [re.sub(r"^\s*// ?", "", line) for line in match.group(0).splitlines()]
        yield "\n".join(line.rstrip() for line in lines).strip()


def head_comment(path, phrase, only_copyright=False):
    """The first comment of a source file that holds `phrase`; with `only_copyright`, its copyright lines alone."""
    for text in comments(read(path)):
        if phrase in text:
            if only_copyright:
                text = "\n".join(line.strip() for line in text.splitlines() if "opyright" in line)
            if "opyright" not in text:
                stop(f"{path}: the comment with “{phrase}” holds no copyright line")
            return text
    stop(f"{path}: no comment holds “{phrase}”")


def git(checkout, *args):
    result = subprocess.run(["git", "-C", str(checkout), *args], capture_output=True, text=True)
    if result.returncode != 0:
        stop(f"git {' '.join(args)} failed in {checkout}: {result.stderr.strip()}")
    return result.stdout


def checkouts_folder():
    if len(sys.argv) > 1:
        return pathlib.Path(sys.argv[1])
    for candidate in (".xcbuild-app", ".xcbuild-sim"):
        folder = ROOT / candidate / "SourcePackages/checkouts"
        if folder.is_dir():
            return folder
    stop("no SwiftPM checkouts found: build the app once, or name the folder")


def main():
    folder = checkouts_folder()
    pins = json.loads(RESOLVED.read_text(encoding="utf-8")).get("pins") or []
    if not pins:
        stop(f"{RESOLVED.name} pins no packages")
    names = {pin["location"].removesuffix(".git").rsplit("/", 1)[-1] for pin in pins}
    if names != set(EXPECTED):
        stop(f"the pinned packages changed (new: {sorted(names - set(EXPECTED))}, gone: {sorted(set(EXPECTED) - names)}): "
             "check their licences and update EXPECTED and EMBEDDED")
    packages = []
    for pin in sorted(pins, key=lambda p: p["identity"]):
        url = pin["location"].removesuffix(".git")
        name = url.rsplit("/", 1)[-1]
        checkout = folder / name
        if not checkout.is_dir():
            stop(f"no checkout of {name} in {folder}")
        revision = git(checkout, "rev-parse", "HEAD").strip()
        if revision != pin["state"]["revision"]:
            stop(f"{name}: the checkout is at {revision[:12]}, the pin at {pin['state']['revision'][:12]}")
        if git(checkout, "status", "--porcelain", "--ignore-submodules=none").strip():
            stop(f"{name}: the checkout has local changes")
        for line in git(checkout, "submodule", "status", "--recursive").splitlines():
            if line[:1] in "+-U":
                stop(f"{name}: a submodule is not at the revision the package records: {line.strip()}")
        found = sorted(f.name for f in checkout.iterdir()
                       if f.is_file() and f.name.upper().startswith(("LICENSE", "LICENCE", "NOTICE", "COPYING")))
        if found != EXPECTED[name]:
            stop(f"{name}: the licence files are {found}, expected {EXPECTED[name]}: check them and update EXPECTED")
        texts = []
        for file_name in found:
            text = read(checkout / file_name)
            texts.append({"title": f"{name}, {file_name}", "kind": "notice" if file_name.upper().startswith("NOTICE") else kind(text), "text": text})
        if not any(t["kind"] != "notice" for t in texts):
            stop(f"{name}: no licence among {found}")
        for title, relative, how, phrase, *note in EMBEDDED.get(name, []):
            path = checkout / relative
            text = read(path) if how == "file" else head_comment(path, phrase, only_copyright=how == "copyright")
            if phrase not in text:
                stop(f"{relative} no longer holds “{phrase}”: check its licence")
            if note:
                text += "\n\n" + note[0]
            texts.append({"title": title, "kind": "notice" if title.endswith("NOTICE") else kind(text), "text": text})
        if name == "mlx-swift":
            header = read(checkout / NLOHMANN_HEADER)
            authors = list(dict.fromkeys(re.findall(r"SPDX-FileCopyrightText: *(.+)", header)))
            if not any("Niels Lohmann" in a for a in authors):
                stop(f"{NLOHMANN_HEADER} no longer names its authors as before: check its licence")
            licence = read(checkout / NLOHMANN_LICENSE)
            texts.append({"title": "JSON for Modern C++ (nlohmann), in MLX", "kind": kind(licence),
                          "text": "\n".join(f"Copyright (c) {a.strip()}" for a in authors) + "\n\n" + licence})
            loader, upstream, licence = NUMPY_LOADER
            if upstream not in read(checkout / "Source/Cmlx" / loader):
                stop(f"{loader} no longer says it is adapted from {upstream}: check whether this notice is still needed")
            texts.append({"title": "NumpyFormat (supervised-lda), in MLX", "kind": kind(licence), "text": licence})
        packages.append({"name": name, "version": pin["state"].get("version") or revision[:12], "url": url, "texts": texts})

    OUT.parent.mkdir(parents=True, exist_ok=True)
    data = json.dumps({"packages": packages}, ensure_ascii=False, indent=1) + "\n"
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=OUT.parent, prefix=".licenses-", delete=False) as tmp:
        tmp.write(data)
    os.chmod(tmp.name, 0o644)
    os.replace(tmp.name, OUT)
    print(f"wrote {OUT.relative_to(ROOT)}: {len(packages)} packages, {sum(len(p['texts']) for p in packages)} texts")


if __name__ == "__main__":
    main()
