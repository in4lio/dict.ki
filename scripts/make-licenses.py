#!/usr/bin/env python3
"""Collects the licence texts of the Swift packages that go into the app, for its page "Licences and sources".

Reads the packages pinned in the project's Package.resolved, takes the licence and notice files from their SwiftPM
checkouts, and writes DictKI/Resources/licenses.json, which the app ships. Some packages compile code of others into the
app from their own folders (mlx-swift: MLX, mlx-c, fmt, nlohmann json, metal-cpp, PocketFFT and smaller pieces;
mlx-swift-lm: XGrammar with picojson and DLPack). Their notices are taken too, each from its own file or from the
comment at the head of the source. Code the packages adapted from projects whose licence they do not carry (PyTorch,
NumPy, mlx-vlm and others) gets the texts kept in scripts/third-party/.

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

# Code that a package adapted from a project whose licence is not in the package: (title, file in scripts/third-party,
# [(a source in the checkout, the phrase by which it names that project)]). The texts were taken from the projects
# (scripts/third-party/README.md). A source that no longer names its project stops the script, so that the notice is
# looked at again.
THIRD_PARTY = ROOT / "scripts/third-party"
MATH = "Source/Cmlx/mlx/mlx/backend/cpu/simd/math.h"
UPSTREAM = {
    "mlx-swift": [
        ("NumpyFormat (supervised-lda), in MLX", "supervised-lda-LICENSE", [("Source/Cmlx/mlx/mlx/io/load.cpp", "angeloskath/supervised-lda")]),
        ("PyTorch, in MLX", "pytorch-LICENSE", [("Source/Cmlx/mlx/mlx/backend/metal/kernels/fp8.h", "pytorch/pytorch"),
                                               ("Source/Cmlx/mlx/mlx/backend/metal/kernels/utils.h", "pytorch/pytorch"),
                                               (MATH, "pytorch/pytorch")]),
        ("NumPy, in MLX", "numpy-LICENSE.txt", [("Source/Cmlx/mlx/mlx/einsum.cpp", "numpy/numpy")]),
        ("opt_einsum, in MLX", "opt_einsum-LICENSE", [("Source/Cmlx/mlx/mlx/einsum.cpp", "opt_einsum")]),
        ("fastermath, in MLX", "fastermath-NOTICE", [(MATH, "akohlmey/fastermath")]),
        ("NEON math (Julien Pommier), in MLX", "neon_mathfun-NOTICE", [(MATH, "simd_utils")]),
        ("erf and erfinv, in MLX", "erf-NOTICE", [("Source/Cmlx/mlx/mlx/backend/metal/kernels/erf.h", "stackoverflow.com/questions/35148198"),
                                                 (MATH, "erfinv")]),
    ],
    "mlx-swift-lm": [
        ("mlx-vlm, in mlx-swift-lm", "mlx-vlm-LICENSE", [("Libraries/MLXLMCommon/InterpolationUtils.swift", "Blaizzy/mlx-vlm"),
                                                         ("Libraries/MLXLMCommon/MTPSpeculativeTokenIterator.swift", "mlx-vlm")]),
    ],
}

# The authors JSON for Modern C++ names, as checked on 26 December 2026.
NLOHMANN_AUTHORS = ["Niels Lohmann", "Evan Nemerson", "The Abseil Authors", "Björn Hoehrmann", "Florian Loitsch"]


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
    if "Attribution-ShareAlike" in text:
        return "CC-BY-SA"
    return "notice"


def check_whole(text, where):
    """Stops when a licence text lacks its last part: a notice cut short by a reformatted header would still name its
    licence and its authors."""
    ends = {"MIT": ["THE SOFTWARE IS PROVIDED", "OTHER DEALINGS IN"], "BSD-2-Clause": ["SUCH DAMAGE"],
            "BSD-3-Clause": ["SUCH DAMAGE"], "Zlib": ["may not be removed or altered"]}
    licence = kind(text)
    needed = ends.get(licence, [])
    text = " ".join(text.split())
    if licence == "Apache-2.0" and "END OF TERMS AND CONDITIONS" not in text and "limitations under the License" not in text:
        stop(f"{where}: the Apache licence text is cut short")
    for phrase in needed:
        if phrase not in text:
            stop(f"{where}: the {licence} text lacks “{phrase}”: is it cut short?")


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
    if len(names) != len(pins):
        stop(f"{RESOLVED.name} pins a package twice")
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
        top = git(checkout, "rev-parse", "--show-toplevel").strip()
        if not os.path.samefile(top, checkout):
            stop(f"{name}: {checkout} is not a checkout of its own (git finds {top})")
        revision = git(checkout, "rev-parse", "HEAD").strip()
        if revision != pin["state"]["revision"]:
            stop(f"{name}: the checkout is at {revision[:12]}, the pin at {pin['state']['revision'][:12]}")
        if git(checkout, "status", "--porcelain", "--untracked-files=all", "--ignore-submodules=none").strip():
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
            check_whole(text, f"{name}: {file_name}")
            texts.append({"title": f"{name}, {file_name}", "kind": "notice" if file_name.upper().startswith("NOTICE") else kind(text), "text": text})
        if not any(t["kind"] != "notice" for t in texts):
            stop(f"{name}: no licence among {found}")
        for title, relative, how, phrase, *note in EMBEDDED.get(name, []):
            path = checkout / relative
            text = read(path) if how == "file" else head_comment(path, phrase, only_copyright=how == "copyright")
            if phrase not in text:
                stop(f"{relative} no longer holds “{phrase}”: check its licence")
            if how != "copyright":
                if not title.endswith("NOTICE") and kind(text) == "notice":
                    stop(f"{name}: {title}: no licence terms in the text taken from {relative}: is it cut short?")
                check_whole(text, f"{name}: {title}")
            if note:
                text += "\n\n" + note[0]
            texts.append({"title": title, "kind": "notice" if title.endswith("NOTICE") else kind(text), "text": text})
        if name == "mlx-swift":
            header = read(checkout / NLOHMANN_HEADER)
            authors = list(dict.fromkeys(a.strip() for a in re.findall(r"SPDX-FileCopyrightText: *(.+)", header)))
            if len(authors) != len(NLOHMANN_AUTHORS) or not all(any(n in a for a in authors) for n in NLOHMANN_AUTHORS):
                stop(f"{NLOHMANN_HEADER} names other authors than {NLOHMANN_AUTHORS}: check its licence")
            licence = read(checkout / NLOHMANN_LICENSE)
            check_whole(licence, f"{name}: JSON for Modern C++")
            texts.append({"title": "JSON for Modern C++ (nlohmann), in MLX", "kind": kind(licence),
                          "text": "\n".join(f"Copyright (c) {a}" for a in authors) + "\n\n" + licence})
        for title, file_name, sources in UPSTREAM.get(name, []):
            for relative, phrase in sources:
                if phrase not in read(checkout / relative):
                    stop(f"{relative} no longer names “{phrase}”: check whether the notice {file_name} is still needed")
            text = read(THIRD_PARTY / file_name)
            check_whole(text, f"{name}: {title}")
            texts.append({"title": title, "kind": kind(text), "text": text})
        packages.append({"name": name, "version": pin["state"].get("version") or revision[:12], "url": url, "texts": texts})

    OUT.parent.mkdir(parents=True, exist_ok=True)
    data = json.dumps({"packages": packages}, ensure_ascii=False, indent=1) + "\n"
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=OUT.parent, prefix=".licenses-", delete=False) as tmp:
        try:
            tmp.write(data)
            tmp.close()
            os.chmod(tmp.name, 0o644)
            os.replace(tmp.name, OUT)
        finally:
            if os.path.exists(tmp.name):
                os.unlink(tmp.name)
    print(f"wrote {OUT.relative_to(ROOT)}: {len(packages)} packages, {sum(len(p['texts']) for p in packages)} texts")


if __name__ == "__main__":
    main()
