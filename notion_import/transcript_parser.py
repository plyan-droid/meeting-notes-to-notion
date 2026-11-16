"""Reads a Transcribe transcript export and applies the glossary's confident corrections.

Two layouts are understood.

1. Notion's own transcript (the first sample the user supplied):

    Jamie's audio:

    [16:55] "Let's start with the release status."

2. Transcribe X's Markdown export (confirmed from a real download on 16 Nov 2026):

    # Meeting title
    **Date:** 2026-11-16
    ---
    ## Transcript
    ### Speaker 1
    **[00:04]** words...

   The title, Date and Generated lines, the rule and the "## Transcript" heading are
   header material, not speech; a "###" heading names the speaker for the lines after it.

A "<name>'s audio:" line names the audio source for the lines that follow. Each
spoken line starts with a timestamp in square brackets ([MM:SS] or [HH:MM:SS]);
the surrounding double quotes are optional. Lines that fit neither pattern are
attached to the previous spoken line, or reported if there is none, so nothing
is dropped silently.

Usage:  python3 notion_import/transcript_parser.py <transcript file> [--glossary glossary.json]
"""
import json
import os
import re
import sys
import zipfile
import xml.etree.ElementTree as ET
from typing import Dict, List, Optional, Tuple

SPEAKER_LINE = re.compile(r"^(?P<name>.+?)(?:['’]s)? audio:\s*$", re.IGNORECASE)
SPOKEN_LINE = re.compile(r"^\**\[(?P<time>\d{1,2}:\d{2}(?::\d{2})?)\]\**\s*(?P<text>.*)$")
HEADING = re.compile(r"^(?P<hashes>#{1,6})\s+(?P<text>.+?)\s*#*\s*$")
META_LINE = re.compile(r"^\*\*(?P<key>[^*:]+):\*\*\s*(?P<value>.*)$")
RULE_LINE = re.compile(r"^(-{3,}|\*{3,}|_{3,})$")
QUOTES = "\"“”"


class TranscriptError(Exception):
    pass


SUPPORTED_EXTENSIONS = (".txt", ".md", ".srt", ".vtt", ".docx")
_CUE_TIME = re.compile(r"^\s*(?:(\d{1,2}):)?(\d{2}):(\d{2})[.,]\d{1,3}\s*-->")


def read_transcript_text(path: str) -> str:
    """Returns a transcript file as text in the "[mm:ss] words" layout the parser understands.

    Plain text is returned as is. Word (.docx) files give their paragraphs, one per line.
    Subtitle files (.srt, .vtt) give one "[time] words" line per cue; they carry no speaker names.
    Which of these Transcribe actually exports has not been confirmed.
    """
    ext = os.path.splitext(path)[1].lower()
    if ext not in SUPPORTED_EXTENSIONS:
        raise TranscriptError("Unsupported file type '%s'. Supported: %s." % (ext or "(none)", ", ".join(SUPPORTED_EXTENSIONS)))
    try:
        if ext == ".docx":
            with zipfile.ZipFile(path) as archive:
                root = ET.fromstring(archive.read("word/document.xml"))
            ns = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
            return "\n".join("".join(t.text or "" for t in p.iter(ns + "t")) for p in root.iter(ns + "p"))
        with open(path, encoding="utf-8-sig") as handle:
            text = handle.read()
    except (zipfile.BadZipFile, KeyError, ET.ParseError, UnicodeDecodeError) as error:
        raise TranscriptError("Could not read %s as a %s file (%s)." % (os.path.basename(path), ext, error))
    if ext in (".srt", ".vtt"):
        lines, stamp = [], None
        for raw in text.splitlines() + [""]:
            cue = _CUE_TIME.match(raw)
            if cue:
                hours, minutes, seconds = int(cue.group(1) or 0), int(cue.group(2)), int(cue.group(3))
                stamp = "%d:%02d:%02d" % (hours, minutes, seconds) if hours else "%02d:%02d" % (minutes, seconds)
                words = []
            elif stamp and raw.strip():
                words.append(raw.strip())
            elif stamp and not raw.strip() and words:
                lines.append("[%s] %s" % (stamp, " ".join(words)))
                stamp = None
        return "\n".join(lines)
    return text


def transcript_meta(text: str) -> Dict[str, str]:
    """Header details of a Transcribe X Markdown export: 'title' and any '**Key:** value' lines (keys lower-cased)."""
    meta: Dict[str, str] = {}
    for raw in text.splitlines():
        line = raw.strip()
        if SPOKEN_LINE.match(line):
            break
        heading = HEADING.match(line)
        if heading and len(heading.group("hashes")) == 1 and "title" not in meta:
            meta["title"] = heading.group("text")
        field = META_LINE.match(line)
        if field:
            meta[field.group("key").strip().lower()] = field.group("value").strip()
    return meta


def parse_transcript(text: str) -> Tuple[List[dict], List[str]]:
    """Returns (entries, unparsed_lines). Each entry: {"time", "speaker", "text"}. Order is kept as written."""
    entries: List[dict] = []
    unparsed: List[str] = []
    speaker: Optional[str] = None
    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            continue
        spoken = SPOKEN_LINE.match(line)
        if spoken:
            body = spoken.group("text").strip()
            if len(body) >= 2 and body[0] in QUOTES and body[-1] in QUOTES:
                body = body[1:-1].strip()
            entries.append({"time": spoken.group("time"), "speaker": speaker, "text": body})
            continue
        named = SPEAKER_LINE.match(line)
        if named:
            speaker = named.group("name").strip()
            continue
        heading = HEADING.match(line)
        if heading:
            if len(heading.group("hashes")) >= 3:
                speaker = heading.group("text").strip()
            continue  # "# title" and "## Transcript" are header material
        if RULE_LINE.match(line) or (not entries and META_LINE.match(line)):
            continue
        if entries:
            entries[-1]["text"] = (entries[-1]["text"] + " " + line.strip(QUOTES + " ")).strip()
        else:
            unparsed.append(line)
    return entries, unparsed


def load_glossary(path: str) -> dict:
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def apply_glossary(entries: List[dict], glossary: dict) -> Dict[str, int]:
    """Applies only the "confident" substitutions, in place. Returns {mishear: times replaced}.

    Matching is case-sensitive and on whole words, longest phrase first, so
    "GSM Carline Recovery" is handled before "Carline". The "context_dependent"
    and "confirm" lists are deliberately not applied here.
    """
    confident = {k: v for k, v in glossary.get("confident", {}).items() if not k.startswith("_")}
    counts: Dict[str, int] = {}
    for wrong in sorted(confident, key=len, reverse=True):
        pattern = re.compile(r"(?<!\w)" + re.escape(wrong) + r"(?!\w)")
        right = confident[wrong]
        for entry in entries:
            entry["text"], n = pattern.subn(lambda _m: right, entry["text"])
            if n:
                counts[wrong] = counts.get(wrong, 0) + n
    return counts


def find_unapplied_terms(entries: List[dict], glossary: dict) -> Dict[str, List[str]]:
    """Lists glossary terms present in the transcript that need a human or contextual decision."""
    found: Dict[str, List[str]] = {}
    for section in ("context_dependent", "confirm"):
        for term in glossary.get(section, {}):
            if term.startswith("_"):
                continue
            pattern = re.compile(r"(?<!\w)" + re.escape(term) + r"(?!\w)")
            times = [e["time"] for e in entries if pattern.search(e["text"])]
            if times:
                found.setdefault(section, []).append("%s at %s" % (term, ", ".join(times)))
    return found


def timestamps_out_of_order(entries: List[dict]) -> List[str]:
    def seconds(stamp: str) -> int:
        total = 0
        for part in stamp.split(":"):
            total = total * 60 + int(part)
        return total

    return [
        "[%s] comes after [%s]" % (cur["time"], prev["time"])
        for prev, cur in zip(entries, entries[1:])
        if seconds(cur["time"]) < seconds(prev["time"])
    ]


def main(argv: List[str]) -> int:
    if len(argv) < 2:
        print(__doc__)
        return 2
    glossary_path = argv[argv.index("--glossary") + 1] if "--glossary" in argv else "glossary.json"
    try:
        entries, unparsed = parse_transcript(read_transcript_text(argv[1]))
    except TranscriptError as error:
        print(str(error), file=sys.stderr)
        return 1
    if os.path.exists(glossary_path):
        glossary = load_glossary(glossary_path)
    else:
        print("No glossary found at %s; continuing without name corrections." % glossary_path, file=sys.stderr)
        glossary = {}
    counts = apply_glossary(entries, glossary)
    print(json.dumps({
        "entries": entries,
        "unparsed_lines": unparsed,
        "glossary_substitutions": counts,
        "needs_decision": find_unapplied_terms(entries, glossary),
        "timestamps_out_of_order": timestamps_out_of_order(entries),
    }, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
