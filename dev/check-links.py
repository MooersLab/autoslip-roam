#!/usr/bin/env python3
# Copyright (C) 2026 Blaine Mooers
# SPDX-License-Identifier: GPL-3.0-or-later
"""Check the links in Markdown and Texinfo files.

Usage: check-links.py FILE...

Three kinds of targets are checked:

- web addresses, which must answer a request,
- file names, such as an image, which must exist,
- anchors in the same Markdown file, which must match a heading.

makeinfo checks the cross-references in a Texinfo file.  A server that gives
no answer is reported as a warning, because it does not show that the
link is broken.  The exit status is 1 when a link is broken.
"""

import re
import sys
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

TIMEOUT_SECONDS = 20
WEB_ADDRESS = re.compile(r"https?://[^\s\"'<>`{}\[\]\\|]+")
MARKDOWN_TARGET = re.compile(r"\]\(([^)\s]+)\)")
HTML_TARGET = re.compile(r"(?:src|href)=\"([^\"]+)\"")
TEXINFO_IMAGE = re.compile(r"@image\{([^,}]+),[^}]*,([a-z]+)\}")


def without_code(markdown):
    """Return the text without fenced code blocks and inline code."""
    text = re.sub(r"^```.*?^```", "", markdown, flags=re.M | re.S)
    return re.sub(r"`[^`\n]*`", "", text)


def heading_anchors(markdown):
    """Return the anchors that GitHub gives to the headings."""
    anchors = set()
    text = re.sub(r"^```.*?^```", "", markdown, flags=re.M | re.S)
    for heading in re.findall(r"^#+ +(.+?)\s*$", text, flags=re.M):
        anchor = re.sub(r"[^\w\- ]", "", heading.lower()).replace(" ", "-")
        candidate, number = anchor, 0
        while candidate in anchors:
            number += 1
            candidate = f"{anchor}-{number}"
        anchors.add(candidate)
    return anchors


def web_addresses(text):
    """Return the web addresses in the text without trailing punctuation."""
    found = set()
    for address in WEB_ADDRESS.findall(text.replace("@@", "@")):
        address = address.rstrip(".,;:!")
        while address.endswith(")") and address.count(")") > address.count("("):
            address = address[:-1].rstrip(".,;:!")
        found.add(address)
    return found


def local_problems(path):
    """Return a list of the broken file names and anchors in the file."""
    text = path.read_text(encoding="utf-8")
    if path.suffix == ".texi":
        targets = [f"{name}.{suffix}" for name, suffix in TEXINFO_IMAGE.findall(text)]
        anchors = set()
    else:
        prose = without_code(text)
        targets = MARKDOWN_TARGET.findall(prose) + HTML_TARGET.findall(prose)
        anchors = heading_anchors(text)
    problems = []
    for target in targets:
        if re.match(r"[a-z]+:", target):
            continue
        name, _, anchor = target.partition("#")
        if name and not (path.parent / name).exists():
            problems.append(f"{path}: no such file: {name}")
        if not name and anchor not in anchors:
            problems.append(f"{path}: no such heading: #{anchor}")
    return problems


def request_status(address):
    """Return the HTTP status of the address, or None without an answer."""
    request = urllib.request.Request(address, headers={"User-Agent": "check-links"})
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT_SECONDS) as answer:
            return answer.status
    except urllib.error.HTTPError as error:
        return error.code
    except OSError:
        return None


def main(names):
    """Check the files and return the exit status."""
    paths = [Path(name) for name in names]
    broken = [problem for path in paths for problem in local_problems(path)]
    addresses = sorted(
        set().union(*(web_addresses(path.read_text(encoding="utf-8")) for path in paths))
    )
    with ThreadPoolExecutor(max_workers=8) as pool:
        statuses = list(pool.map(request_status, addresses))
    for address, status in zip(addresses, statuses):
        if status is None:
            print(f"warning: no answer: {address}")
        elif status >= 400:
            broken.append(f"{status}: {address}")
    for problem in broken:
        print(f"broken: {problem}")
    print(f"{len(addresses)} web addresses checked, {len(broken)} broken links.")
    return 1 if broken else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
