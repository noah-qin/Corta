# Copyright 2026 Noah Qin
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# SPDX-License-Identifier: Apache-2.0

"""Parse the restricted editorial Markdown and render the release channels."""

from dataclasses import dataclass
import re

FIRST_BRANDED = (1, 9, 0)
TITLE = re.compile(r"""[A-Za-z0-9 &,'"’“”‘.!?()+:/—–-]+""")
HIGHLIGHT = re.compile(r"- \*\*(.+?)\*\* — (.+)")
REPO = "https://github.com/noah-qin/Corta"


def prose(value):
    # Editorial copy is plain text. Links, code and technical Markdown
    # belong to the full changelog, which is carried verbatim.
    return (value == value.strip() and value.isprintable() and re.search("[a-zA-Z]", value)
            and not re.search(r"[*_#<>\[\]`|\\]|^(?:[-+]|\d+[.)]) ", value))


@dataclass(frozen=True)
class Copy:
    version: str
    title: str
    intro: str
    tagline: str
    highlights: tuple

    @property
    def name(self):
        return f"{self.version} — {self.title}"

    def sparkle(self):
        return self.tagline + "\n\n" + "\n".join(
            f"- {label} — {detail}" for label, detail in self.highlights[:5])

    def social(self):
        return f"Corta {self.name}\n{self.tagline}\n{REPO}/releases/tag/v{self.version}"


def read_copy(root, version, supplied=""):
    path = root / "docs/releases" / f"{version}.md"
    hint = f"Fix {path.relative_to(root)} using docs/releases/TEMPLATE.md"
    if not path.is_file() or path.is_symlink():
        raise ValueError(f"Missing regular release copy. {hint}")
    text = path.read_text(encoding="utf-8")
    if len(text) > 12000 or not text.replace("\n", "").isprintable():
        raise ValueError(f"Invalid controls or oversized copy. {hint}")
    blocks = text.removesuffix("\n").split("\n\n")
    prefix = f"# {version} — "
    if len(blocks) not in (5, 6) or not blocks[0].startswith(prefix):
        raise ValueError(f"Wrong version or missing sections. {hint}")
    heading, tagline, overview, highlights, items, *closing = blocks
    title = heading[len(prefix):]
    if (not TITLE.fullmatch(title) or not prose(title) or len(title) > 100
            or re.search(r"\d+\.\d+|^Corta\b|  ", title, re.I)):
        raise ValueError(f"Expected an English title without a version or Corta prefix. {hint}")
    if supplied and (not supplied.isprintable() or supplied.strip() != title):
        raise ValueError(f"Title mismatch. Leave the workflow title empty or match {path.name}")
    if (not re.fullmatch(r"\*\*.+\*\*", tagline) or not prose(tagline[2:-2])
            or not prose(overview) or highlights != "### Highlights"
            or (closing and not prose(closing[0]))):
        raise ValueError(f"Invalid editorial Markdown. {hint}")
    rows = []
    for line in items.split("\n"):
        match = HIGHLIGHT.fullmatch(line)
        if not match or not all(prose(part) for part in match.groups()):
            raise ValueError(f"Invalid highlight. {hint}")
        rows.append(match.groups())
    if len({label.casefold() for label, _ in rows}) != len(rows):
        raise ValueError(f"Repeated highlight. {hint}")
    for other in path.parent.glob("*.md"):
        if other == path or not re.fullmatch(r"\d+\.\d+\.\d+", other.stem):
            continue
        if other.is_symlink():
            raise ValueError("Release copy must be a regular file")
        previous = other.read_text(encoding="utf-8").split("\n\n", 2)
        if (previous[0].casefold() == f"# {other.stem} — {title}".casefold()
                or (len(previous) > 1 and previous[1].casefold() == tagline.casefold())):
            raise ValueError(f"Title or tagline repeated from {other.name}. {hint}")
    return Copy(version, title, "\n\n".join(blocks[1:]), tagline[2:-2], tuple(rows))


def render_notes(version, changes, copy, minimum, architectures, digest, toolchain, *, preview=False):
    if not changes:
        raise ValueError(f"Missing CHANGELOG section for {version}")
    if not preview and not (re.fullmatch("[a-f0-9]{64}", digest)
                            and re.fullmatch(r"\d+(?:\.\d+){1,2}", minimum)
                            and re.fullmatch(r"\w+(?: \w+)*", architectures)
                            and toolchain.startswith("Xcode ") and toolchain.isprintable()):
        raise ValueError("Missing or invalid build evidence")
    hardware = "a Mac with Apple silicon" if architectures == "arm64" else f"a Mac supporting {architectures}"
    opening = copy.intro + "\n\n## Full Changelog" if copy else f"## Corta v{version}"
    return f"""{opening}

{changes}

See [CHANGELOG.md]({REPO}/blob/v{version}/CHANGELOG.md) for the full history.

Requires macOS {minimum} or later on {hardware}.

## Install

Download `Corta-{version}.dmg` and its `.sha256` file.
```sh
shasum -a 256 -c Corta-{version}.dmg.sha256
```
Open the disk image, drag Corta into Applications, then eject the disk image.

```
SHA-256  {digest}
Built with {toolchain}
```"""
