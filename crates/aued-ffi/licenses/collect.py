#!/usr/bin/env python3
"""Writes third-party.txt: the license of every crate built into
libaued_ffi, on every platform aued is built for, for the app's license
page (aued_licenses in src/lib.rs).

Run it from anywhere after a dependency changes:

    python3 crates/aued-ffi/licenses/collect.py

It reads `cargo metadata` and the license files the crates ship in
~/.cargo/registry. Procedural macros only run while building, so they and
what only they use are left out. Where a crate offers MIT, the MIT text
(with its copyright line) is used; otherwise the crate's own file; a
crate that ships no file and offers Apache-2.0 points to apache-2.0.txt,
and an MIT-only one without a file gets the standard MIT text with the
authors from its Cargo.toml.
It stops with an error for a crate it can't place, rather than guess.
"""

import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PLATFORMS = [
    "x86_64-unknown-linux-gnu",
    "aarch64-linux-android",
    "armv7-linux-androideabi",
    "x86_64-linux-android",
    "x86_64-pc-windows-msvc",
    "aarch64-apple-darwin",
    "x86_64-apple-darwin",
    "aarch64-apple-ios",
]

MIT_FILES = ["LICENSE-MIT", "LICENSE-MIT.md", "LICENSE-MIT.txt", "license-mit"]
OWN_FILES = ["LICENSE", "LICENSE.md", "LICENSE.txt", "COPYING"]
EXTRA_FILES = {"Unicode-3.0": ["LICENSE-UNICODE"]}

MIT_TEXT = """Copyright (c) {authors}

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE."""


def linked_crates():
    """(name, version) -> package, for every registry crate linked in."""
    found = {}
    for platform in PLATFORMS:
        meta = json.loads(
            subprocess.check_output(
                ["cargo", "metadata", "--format-version", "1", "--filter-platform", platform],
                cwd=HERE,
            )
        )
        nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
        packages = {p["id"]: p for p in meta["packages"]}
        root = next(p["id"] for p in meta["packages"] if p["name"] == "aued-ffi")
        stack, seen = [root], set()
        while stack:
            pid = stack.pop()
            if pid in seen:
                continue
            seen.add(pid)
            package = packages[pid]
            if any("proc-macro" in t["kind"] for t in package["targets"]):
                continue
            if package["source"] is not None:
                found[(package["name"], package["version"])] = package
            for dep in nodes[pid]["deps"]:
                if any(k["kind"] is None for k in dep["dep_kinds"]):
                    stack.append(dep["pkg"])
    return found


def read(folder, names):
    for name in names:
        path = os.path.join(folder, name)
        if os.path.isfile(path):
            with open(path, encoding="utf-8") as f:
                return f.read().strip()
    return None


def license_of(package):
    """(license used, text); text "=apache" means apache-2.0.txt."""
    folder = os.path.dirname(package["manifest_path"])
    expression = package["license"] or ""
    options = set(re.findall(r"[A-Za-z0-9.\-]+", expression)) - {"OR", "AND"}
    parts = []
    if "MIT" in options:
        text = read(folder, MIT_FILES)
        if text is None and options <= {"MIT"}:
            text = read(folder, OWN_FILES)
        if text is not None:
            parts.append(("MIT", text))
    if not parts and not options & {"MIT", "Apache-2.0"}:
        text = read(folder, OWN_FILES)
        if text is not None:
            parts.append((expression, text))
    if not parts and "Apache-2.0" in options:
        parts.append(("Apache-2.0", "=apache"))
    if not parts and options == {"MIT"} and package["authors"]:
        authors = ", ".join(re.sub(r"\s*<[^>]*>", "", a) for a in package["authors"])
        parts.append(("MIT", MIT_TEXT.format(authors=authors)))
    if not parts:
        sys.exit(f"no license text for {package['name']} {package['version']} ({expression})")
    for option, names in EXTRA_FILES.items():
        if f"AND {option}" in expression:
            text = read(folder, names)
            if text is None:
                sys.exit(f"no {option} text for {package['name']}")
            parts.append((option, text))
    used = " AND ".join(p[0] for p in parts)
    return used, "\n\n".join(p[1] for p in parts)


def main():
    crates = linked_crates()
    out = [
        "# The licenses of the crates built into libaued_ffi, written by",
        "# collect.py; don't edit by hand. Each starts with a line",
        "# '@@ name version: license'; '=apache' stands for apache-2.0.txt.",
    ]
    for (name, version), package in sorted(crates.items()):
        used, text = license_of(package)
        out.append(f"@@ {name} {version}: {used}")
        out.append(text)
    with open(os.path.join(HERE, "third-party.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")
    # The Apache License's own text, as one of the crates ships it.
    for package in crates.values():
        folder = os.path.dirname(package["manifest_path"])
        text = read(folder, ["LICENSE-APACHE"])
        if text and text.lstrip().startswith("Apache License") and "January 2004" in text:
            with open(os.path.join(HERE, "apache-2.0.txt"), "w", encoding="utf-8") as f:
                f.write(text + "\n")
            break
    else:
        sys.exit("no Apache-2.0 text found")
    print(f"{len(crates)} crates")


if __name__ == "__main__":
    main()
