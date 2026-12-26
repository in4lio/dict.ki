#!/usr/bin/env python3
"""Collects the licence texts of the Swift packages that go into the app, for its page "Licences and sources".

Reads the packages pinned in the project's Package.resolved, takes the licence and notice files from their SwiftPM
checkouts, and writes DictKI/Resources/licenses.json, which the app ships. Some packages compile code of others into the
app from their own folders (mlx-swift: MLX, mlx-c, fmt, nlohmann json, metal-cpp, PocketFFT and smaller pieces;
mlx-swift-lm: XGrammar with picojson and DLPack). Their notices are taken too, each from its own file or from the
comment at the head of the source. Code the packages adapted from projects whose licence they do not carry (PyTorch,
NumPy, mlx-vlm and others) gets the texts kept in scripts/third-party/.

The script stops rather than write an incomplete file: when a package is not at the revision whose licences were
reviewed (EXPECTED), when a checkout is not at its pin or has local changes, when the licence files of a package are not
the ones listed, when a notice is not where it was or is cut short. A dependency update therefore stops the build of the
app until the new revision is reviewed and this script updated for it.

The file is not kept in git: some notices name their authors' e-mail addresses, and the public repository takes none
(scripts/check-public.sh). It is built before every build of the app, as scripts/install-on-iphone.sh and
scripts/archive-for-app-store.sh do, from the checkouts the build uses.

    /usr/bin/python3 -I scripts/make-licenses.py [checkouts folder] [--release]

A notice of scripts/third-party/ that upstream heads with its author's e-mail address is kept here without it; the full
text lies in private/third-party/ under the same name and is used when present. --release, as the archive for the App
Store passes it, requires those full texts.

The checkouts folder defaults to .xcbuild-app/SourcePackages/checkouts, then .xcbuild-sim/SourcePackages/checkouts.
"""

import hashlib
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

# The packages whose licences were reviewed: their repository, the revision reviewed, and the licence and notice files at
# the top of the checkout. A package at another revision stops the script, since a new revision can bring in code of
# others with its own notice: review it, then update this list.
EXPECTED = {
    "EventSource": ("https://github.com/mattt/EventSource", "c3c9534a38895f13a6fd929ea18619c97f889631", ["LICENSE.md"]),
    "mlx-swift": ("https://github.com/ml-explore/mlx-swift", "4838dd67987ffb10bfa75005cdf5f8766171d3e8", ["LICENSE"]),
    "mlx-swift-lm": ("https://github.com/ml-explore/mlx-swift-lm", "ca661dc6885f8603e911746838b60d312439a368", ["LICENSE"]),
    "swift-asn1": ("https://github.com/apple/swift-asn1", "811e7af3a1829600a9bc34e03ff70d2e849c28c7", ["LICENSE.txt", "NOTICE.txt"]),
    "swift-collections": ("https://github.com/apple/swift-collections", "1fafba0208bc3daf47ecd707fc41d2f40c4337e7", ["LICENSE.txt"]),
    "swift-crypto": ("https://github.com/apple/swift-crypto", "da9d28d69ebe3894b18376c8f2395c2f37b8448f", ["LICENSE.txt", "NOTICE.txt"]),
    "swift-huggingface": ("https://github.com/huggingface/swift-huggingface", "f0a0cb43cb1b402d2bbf6fb10d8981328c449c48", ["LICENSE"]),
    "swift-jinja": ("https://github.com/huggingface/swift-jinja", "6221a38fbf4719ef1b5cfe406eedf38d035edfde", ["LICENSE"]),
    "swift-numerics": ("https://github.com/apple/swift-numerics", "0c0290ff6b24942dadb83a929ffaaa1481df04a2", ["LICENSE.txt"]),
    "swift-syntax": ("https://github.com/swiftlang/swift-syntax", "79e4b74a295b6eb74a8b585e3a39d29e70c1dbd1", ["LICENSE.txt"]),
    "swift-transformers": ("https://github.com/huggingface/swift-transformers", "402a8a1105f52038b0949d9596981fc9e32bed17", ["LICENSE"]),
    "yyjson": ("https://github.com/ibireme/yyjson", "6447536015f3d600f3d65323b10976103b337ca7", ["LICENSE"]),
}

# Code that a package compiles into the app from its own folders, under its own licence: (title, path in the checkout,
# how the text is taken, a phrase the text must hold, and a line to add, if any). "file" takes the whole file; "head"
# takes the first comment of a source file that holds the phrase, which is where these sources keep their licence;
# "copyright" takes only the copyright lines of that comment, for a header that names its licence nowhere.
APACHE_ABOVE = "The full text of the Apache License, Version 2.0 is above, under metal-cpp."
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
        ("cexpf (Thrust), in MLX", "Source/Cmlx/mlx/mlx/backend/metal/kernels/cexpf.h", "head", "NVIDIA Corporation",
         APACHE_ABOVE),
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
# The piece from Google Abseil keeps Abseil's licence, which the header names.
NLOHMANN_ABSEIL = "which is part of Google Abseil (https://github.com/abseil/abseil-cpp), licensed under the Apache License 2.0."
NLOHMANN_ABSEIL_NOTE = ("The code JSON for Modern C++ takes from Google Abseil (absl/utility/utility.h) is under the Apache License, "
                        "Version 2.0, whose full text is above, under metal-cpp.")

# Code that a package adapted from a project whose licence is not in the package: (title, file in scripts/third-party,
# the kind of licence it must read as, [(a source in the checkout, the phrase by which it names that project)], and a
# line to add, if any). The texts were taken from the projects
# (scripts/third-party/README.md). A source that no longer names its project stops the script, so that the notice is
# looked at again.
THIRD_PARTY = ROOT / "scripts/third-party"
# The full upstream notices of the ones kept here without their e-mail address, and the address pattern they differ by.
FULL_THIRD_PARTY = ROOT / "private/third-party"
# SHA-256 of each reviewed full text: only that very text goes into the app.
WITH_ADDRESS = {"fastermath-NOTICE": "3dc874a8bb0fdecb79d69c03310e77517a637678e513090b87e8b73afbc66dd3"}
ADDRESS = re.compile(r" <[^<>@\s]+@[^<>\s]+>")
MATH = "Source/Cmlx/mlx/mlx/backend/cpu/simd/math.h"
# MLX says that fastermath and the NEON math took their algorithms and constants from Cephes.
CEPHES = ("The algorithms and constants of this code come from the Cephes Math Library by Stephen L. Moshier "
          "(https://www.netlib.org/cephes/), which its author lets anyone use freely, without support or guarantee.")
UPSTREAM = {
    "mlx-swift": [
        ("NumpyFormat (supervised-lda), in MLX", "supervised-lda-LICENSE", "MIT", [("Source/Cmlx/mlx/mlx/io/load.cpp", "angeloskath/supervised-lda")]),
        ("PyTorch, in MLX", "pytorch-LICENSE", "BSD-3-Clause", [("Source/Cmlx/mlx/mlx/backend/metal/kernels/fp8.h", "pytorch/pytorch"),
                                               ("Source/Cmlx/mlx/mlx/backend/metal/kernels/utils.h", "pytorch/pytorch"),
                                               (MATH, "pytorch/pytorch")]),
        ("NumPy, in MLX", "numpy-LICENSE.txt", "BSD-3-Clause", [("Source/Cmlx/mlx/mlx/einsum.cpp", "numpy/numpy")]),
        ("opt_einsum, in MLX", "opt_einsum-LICENSE", "MIT", [("Source/Cmlx/mlx/mlx/einsum.cpp", "opt_einsum")]),
        ("fastermath, in MLX", "fastermath-NOTICE", "BSD-3-Clause", [(MATH, "akohlmey/fastermath"), (MATH, "Cephes")], CEPHES),
        ("NEON math (Julien Pommier), in MLX", "neon_mathfun-NOTICE", "Zlib", [(MATH, "simd_utils"), (MATH, "Cephes")], CEPHES),
    ],
    "mlx-swift-lm": [
        ("mlx-vlm, in mlx-swift-lm", "mlx-vlm-LICENSE", "MIT", [("Libraries/MLXLMCommon/InterpolationUtils.swift", "Blaizzy/mlx-vlm"),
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


RELEASE = "--release" in sys.argv[1:]
ARGS = [a for a in sys.argv[1:] if a != "--release"]


def third_party_text(file_name):
    text = read(THIRD_PARTY / file_name)
    if file_name not in WITH_ADDRESS:
        return text
    full = FULL_THIRD_PARTY / file_name
    if not full.is_file():
        if RELEASE:
            stop(f"{full.relative_to(ROOT)} is missing: a release ships the notice with its author's address, as upstream has it")
        return text
    full_text = read(full)
    if (hashlib.sha256(full_text.encode()).hexdigest() != WITH_ADDRESS[file_name]
            or ADDRESS.sub("", full_text, count=1) != text):
        stop(f"{full.relative_to(ROOT)} is not the reviewed full text of scripts/third-party/{file_name}")
    return full_text


def checkouts_folder():
    if ARGS:
        return pathlib.Path(ARGS[0])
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
    if len(names) != len(pins) or len({pin["identity"] for pin in pins}) != len(pins):
        stop(f"{RESOLVED.name} pins a package twice")
    if names != set(EXPECTED):
        stop(f"the pinned packages changed (new: {sorted(names - set(EXPECTED))}, gone: {sorted(set(EXPECTED) - names)}): "
             "check their licences and update EXPECTED and EMBEDDED")
    for pin in pins:
        url = pin["location"].removesuffix(".git")
        name = url.rsplit("/", 1)[-1]
        reviewed_url, reviewed_revision, _ = EXPECTED[name]
        if pin["identity"] != name.lower():
            stop(f"{RESOLVED.name} names {url} as {pin['identity']}")
        if url != reviewed_url:
            stop(f"{name} comes from {url}, reviewed from {reviewed_url}")
        if pin["state"]["revision"] != reviewed_revision:
            stop(f"{name} is pinned at {pin['state']['revision'][:12]}, its licences were reviewed at {reviewed_revision[:12]}: "
                 "review the new revision for code of others, then update EXPECTED")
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
        if found != EXPECTED[name][2]:
            stop(f"{name}: the licence files are {found}, expected {EXPECTED[name][2]}: check them and update EXPECTED")
        texts = []
        for file_name in found:
            text = read(checkout / file_name)
            if file_name.upper().startswith("NOTICE"):
                if "opyright" not in text:
                    stop(f"{name}: {file_name} names no copyright holder")
            elif kind(text) == "notice":
                stop(f"{name}: {file_name} reads as no licence known here: check it")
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
            if kind(licence) != "MIT":
                stop(f"{NLOHMANN_LICENSE} no longer reads as the MIT licence")
            check_whole(licence, f"{name}: JSON for Modern C++")
            if NLOHMANN_ABSEIL not in header:
                stop(f"{NLOHMANN_HEADER} no longer says that its Abseil code is under Apache 2.0: check its licence")
            texts.append({"title": "JSON for Modern C++ (nlohmann), in MLX", "kind": kind(licence),
                          "text": "\n".join(f"Copyright (c) {a}" for a in authors) + "\n\n" + licence
                                  + "\n\n" + NLOHMANN_ABSEIL_NOTE})
        for title, file_name, licence_kind, sources, *note in UPSTREAM.get(name, []):
            for relative, phrase in sources:
                if phrase not in read(checkout / relative):
                    stop(f"{relative} no longer names “{phrase}”: check whether the notice {file_name} is still needed")
            text = third_party_text(file_name)
            if kind(text) != licence_kind:
                stop(f"{file_name} reads as {kind(text)}, not {licence_kind}")
            check_whole(text, f"{name}: {title}")
            texts.append({"title": title, "kind": licence_kind, "text": text + ("\n\n" + note[0] if note else "")})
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
