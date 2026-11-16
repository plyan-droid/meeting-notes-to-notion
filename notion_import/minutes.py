"""Finds a transcript's matching Transcribe X "minutes" export and turns it into Notion blocks.

The minutes are copied as they are (apart from the glossary's confident corrections); they are
never used to write the Summary notes, which come from the transcript.

Pairing rule: a minutes file is a file whose name has the word "minutes" as its own word and
which has a sibling in the same folder with the same name once the words "transcript" and
"minutes" and all punctuation are removed. So `2026-11-17 team sync - transcript.md` pairs
with `2026-11-17 team sync - minutes.md`. A file with "minutes" in its name but no such
sibling is treated as an ordinary transcript.

Markdown handled: headings, bullet and numbered lists (two levels), tables (as Notion tables, first
row as the header), quotes, dividers, code fences, and inline bold, italic, code and http(s)
links. Anything else becomes a plain paragraph, so nothing is dropped.

Block and rich-text shapes were checked against developers.notion.com (reference/block,
reference/rich-text) on 2026-11-16.
"""
import os
import re
from typing import Dict, List, Optional

MINUTES_EXTENSIONS = (".md", ".txt", ".docx")
MAX_TEXT = 2000
_MINUTES_WORD = re.compile(r"(?:^|[\s_\-.()\[\]])minutes(?:[\s_\-.()\[\]]|$)", re.IGNORECASE)


def _key(name: str) -> str:
    stem = os.path.splitext(name)[0].lower()
    return re.sub(r"[^a-z0-9]+", "", re.sub(r"transcript|minutes", "", stem))


def _files(folder: str) -> List[str]:
    return [n for n in sorted(os.listdir(folder))
            if os.path.isfile(os.path.join(folder, n)) and not n.startswith((".", "~$"))]


def _is_minutes_name(name: str) -> bool:
    return name.lower().endswith(MINUTES_EXTENSIONS) and bool(_MINUTES_WORD.search(os.path.splitext(name)[0]))


def find_minutes(transcript_path: str) -> Optional[str]:
    """Path of the minutes file that belongs to this transcript, if there is one."""
    folder, own = os.path.split(os.path.abspath(transcript_path))
    if _is_minutes_name(own):
        return None
    wanted = _key(own)
    for name in _files(folder):
        if _is_minutes_name(name) and _key(name) == wanted:
            return os.path.join(folder, name)
    return None


def paired_minutes_files(folder: str) -> List[str]:
    """Names of minutes files in the folder that belong to a transcript there (so they are not imports of their own)."""
    names = _files(folder)
    return [n for n in names if _is_minutes_name(n)
            and any(not _is_minutes_name(o) and _key(o) == _key(n) for o in names)]


# --- Markdown to Notion blocks ---

_INLINE = re.compile(r"(\*\*[^*\n]+\*\*|`[^`\n]+`|\[[^\]\n]+\]\(https?://[^)\s]+\)|(?<![*\w])\*[^*\s][^*\n]*\*(?![*\w]))")


def _text_object(content: str, annotations: Optional[Dict[str, bool]] = None, url: Optional[str] = None) -> List[dict]:
    pieces = [content[i:i + MAX_TEXT] for i in range(0, len(content), MAX_TEXT)]
    objects = []
    for piece in pieces:
        text: Dict[str, object] = {"content": piece}
        if url:
            text["link"] = {"url": url}
        item: Dict[str, object] = {"type": "text", "text": text}
        if annotations:
            item["annotations"] = dict(annotations)
        objects.append(item)
    return objects


def rich_text(markdown: str) -> List[dict]:
    """Inline markdown to Notion rich text objects."""
    out: List[dict] = []
    for part in _INLINE.split(markdown):
        if not part:
            continue
        if part.startswith("**") and part.endswith("**") and len(part) > 4:
            out += _text_object(part[2:-2], {"bold": True})
        elif part.startswith("`") and part.endswith("`") and len(part) > 2:
            out += _text_object(part[1:-1], {"code": True})
        elif part.startswith("[") and "](" in part and part.endswith(")"):
            label, _, url = part[1:-1].partition("](")
            out += _text_object(label, None, url)
        elif part.startswith("*") and part.endswith("*") and len(part) > 2:
            out += _text_object(part[1:-1], {"italic": True})
        else:
            out += _text_object(part)
    return out[:100] or _text_object("")


def _block(kind: str, rich: List[dict], children: Optional[List[dict]] = None) -> dict:
    body: Dict[str, object] = {"rich_text": rich}
    if children:
        body["children"] = children
    return {"type": kind, kind: body}


_HEADING = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")
_BULLET = re.compile(r"^(\s*)[-*+•]\s+(.*)$")
_NUMBER = re.compile(r"^(\s*)\d+[.)]\s+(.*)$")


_TABLE_SEPARATOR_CELL = re.compile(r"^:?-{2,}:?$")


def _split_row(line: str) -> List[str]:
    return [cell.strip() for cell in line.strip().strip("|").split("|")]


def _table_blocks(lines: List[str]) -> List[dict]:
    """A run of markdown table lines as one Notion table (shape from reference/block: table, table_row)."""
    rows = [_split_row(line) for line in lines]
    has_header = len(rows) > 1 and all(_TABLE_SEPARATOR_CELL.match(c) for c in rows[1])
    if has_header:
        del rows[1]
    if not rows or len(rows) > 100:
        return [_block("paragraph", rich_text(line.strip())) for line in lines]
    width = max(len(row) for row in rows)
    children = [{"type": "table_row", "table_row": {"cells": [rich_text(cell) for cell in row + [""] * (width - len(row))]}}
                for row in rows]
    return [{"type": "table", "table": {"table_width": width, "has_column_header": has_header,
                                        "has_row_header": False, "children": children}}]


def markdown_to_blocks(text: str) -> List[dict]:
    """Converts markdown to top-level Notion blocks. List items nest one level; deeper items join that level."""
    blocks: List[dict] = []
    last_item: Optional[dict] = None
    last_item_indent = -1
    in_code = False
    code_lines: List[str] = []
    table_lines: List[str] = []

    def flush_code() -> None:
        body = "\n".join(code_lines)
        blocks.append({"type": "code", "code": {"rich_text": _text_object(body)[:100], "language": "plain text"}})

    for raw in text.splitlines() + [""]:
        line = raw.rstrip()
        if table_lines and not (line.strip().startswith("|") and not in_code):
            blocks.extend(_table_blocks(table_lines))
            table_lines = []
        if line.strip().startswith("```"):
            if in_code:
                flush_code()
                code_lines = []
            in_code = not in_code
            last_item = None
            continue
        if in_code:
            code_lines.append(raw)
            continue
        if not line.strip():
            last_item = None
            continue
        if line.strip().startswith("|"):
            last_item = None
            table_lines.append(line)
            continue

        if re.fullmatch(r"\s*([-*_])(\s*\1){2,}\s*", line):
            last_item = None
            blocks.append({"type": "divider", "divider": {}})
            continue

        item = _BULLET.match(line) or _NUMBER.match(line)
        if item:
            kind = "bulleted_list_item" if _BULLET.match(line) else "numbered_list_item"
            indent = len(item.group(1).replace("\t", "    "))
            block = _block(kind, rich_text(item.group(2)))
            if last_item is not None and indent > last_item_indent:
                last_item[last_item["type"]].setdefault("children", []).append(block)
            else:
                blocks.append(block)
                last_item, last_item_indent = block, indent
            continue

        last_item = None
        heading = _HEADING.match(line)
        if heading:
            level = len(heading.group(1))
            blocks.append(_block("heading_2" if level == 1 else "heading_3", rich_text(heading.group(2))))
        elif line.lstrip().startswith(">"):
            blocks.append(_block("quote", rich_text(line.lstrip()[1:].strip())))
        else:
            blocks.append(_block("paragraph", rich_text(line.strip())))
    if in_code and code_lines:
        flush_code()
    return blocks


if __name__ == "__main__":
    import sys
    if len(sys.argv) != 2:
        print("Usage: python3 notion_import/minutes.py <transcript file>  (prints the paired minutes file, if any)")
        sys.exit(2)
    found = find_minutes(sys.argv[1])
    if found:
        print(found)
