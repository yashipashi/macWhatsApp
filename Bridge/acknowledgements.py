#!/usr/bin/env python3
"""Collect notices for the staged Apple silicon Cargo graph, including build dependencies."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[1]
NOTICE = re.compile(r"^(?:unlicen[sc]e|licen[sc]e|copying|notice|copyright|patents)\b", re.I)
# These crates ship additional assets or native code below the package root.
EXTRA = {
    "epaint_default_fonts": ["fonts/*.txt"],
    "fastframe-fonts": ["fonts/*LICENSE*.txt"],
    "openh264-sys2": ["upstream/LICENSE"],
    "openssl-src": ["openssl/LICENSE.txt"],
    "opusic-sys": ["opus/COPYING"],
    "ring": ["third_party/fiat/LICENSE", "src/polyfill/once_cell/LICENSE-*"],
}


def source(package):
    origin = package["source"]
    if origin == "registry+https://github.com/rust-lang/crates.io-index":
        return f"https://crates.io/api/v1/crates/{package['name']}/{package['version']}/download"
    match = re.fullmatch(r"git\+(https://github.com/[\w.-]+/[\w.-]+)(?:\?[^#]*)?#([a-f0-9]{40})", origin)
    if not match:
        raise ValueError(f"Unknown source for {package['name']}")
    return f"{match[1]}/tree/{match[2]}"


def notices(package):
    folder = Path(package["manifest_path"]).parent
    roots = [folder]
    if package["source"].startswith("git+"):
        # Workspace crates often share a license at the checkout root.
        roots.append(next(d for d in [folder, *folder.parents] if (d / ".git").exists()))
    files = {p for d in roots for p in d.iterdir() if NOTICE.match(p.name) and p.is_file()}
    if package["license_file"]:
        files.add(folder / package["license_file"])
    for pattern in EXTRA.get(package["name"], []):
        files.update(folder.glob(pattern))
    return sorted({f.read_text(encoding="utf-8-sig").strip() for f in files})


def render(packages):
    dirs = {p["name"]: Path(p["manifest_path"]).parent for p in packages}
    # Some published crates declare SPDX terms without including a license
    # file. Use common terms without transferring another author's credit.
    mit = (ROOT / "Vendor/ZapFast-LICENSE").read_text().split("\n\n", 2)[2]
    terms = {
        "MIT": "MIT License\n\n" + mit,
        "Apache-2.0": (dirs["serde"] / "LICENSE-APACHE").read_text(),
        "MPL-2.0": (dirs["option-ext"] / "LICENSE.txt").read_text(),
        "BSD-3-Clause": (dirs["sonora"] / "LICENSE").read_text(),
        "BSD-2-Clause": (dirs["openh264-sys2"] / "upstream/LICENSE").read_text().split("\n\n", 1)[1],
    }
    out = ["macWhatsApp — Rust dependencies for Apple silicon", "",
           "This inventory includes build dependencies. Sources for each version,",
           "including the unmodified MPL-2.0 components, are linked below.",
           "Identical notices appear once, referenced by number.", ""]
    texts = {}
    for p in sorted(packages, key=lambda p: (p["name"], p["version"])):
        license_id = p["license"] or "See license text"
        docs = notices(p)
        if not docs:
            ids = re.split(r" OR |\s*/\s*", license_id)
            docs = [terms[i] for i in ids if i in terms]
            if not docs:
                raise ValueError(f"No license text for {p['name']}")
        refs = [texts.setdefault(t.strip(), len(texts) + 1) for t in docs]
        out.append(f"{p['name']} {p['version']}  —  {license_id}")
        authors = [re.sub(r"\s*<[^>]*>", "", a).strip() for a in p["authors"]]
        if any(authors):
            out.append("    Authors: " + ", ".join(filter(None, authors)))
        out.append("    Source: " + source(p))
        out.append("    Notices: " + ", ".join(str(i) for i in refs) + "\n")
    for body, number in texts.items():
        out.extend([f"===== Notice {number} =====", "", body, ""])
    return "\n".join(out)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    # Resolve the same compiler and package cache as the main build.
    env = os.environ.copy()
    env["PATH"] = f"{Path.home()}/.cargo/bin:/opt/homebrew/bin:/opt/homebrew/opt/rustup/bin:/usr/local/bin:/usr/local/opt/rustup/bin:" + env["PATH"]
    data = subprocess.check_output(
        ["bash", "Bridge/cargo.sh", "metadata", "--offline", "--locked",
         "--format-version", "1", "--filter-platform", "aarch64-apple-darwin"],
        cwd=ROOT, env=env)
    packages = [p for p in json.loads(data)["packages"] if p["source"]]
    text = render(packages)
    if not packages or any(s in text for s in [str(ROOT), "/Users/", "file:///", "\x00"]):
        raise ValueError("Unexpected local path or invalid dependency metadata")
    args.output.write_text(text, encoding="utf-8")
    print(f"Wrote notices for {len(packages)} packages to {args.output.name}")


if __name__ == "__main__":
    main()
