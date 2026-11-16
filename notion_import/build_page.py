"""Builds a Notion meeting page from a transcript and a summary, in the notion-meeting-import house format.

The summary is written by Claude (see the skill's format spec) and saved as JSON:

    {
      "generated_title": "Budget Briefing and Engineering Team Sync",
      "action_items": [{"text": "Engage ...", "times": ["12:13:04"]}],
      "sections": [
        {"heading": "Engineering Sync: Status Updates (Session 2)",
         "topics": [{"title": "Infrastructure and security", "times": [],
                     "points": [{"text": "MR raised ...", "times": ["12:20:11"]}]}]}
      ]
    }

Modes:
  --dry-run   (default) print the page as markdown; contacts nothing.
  --check     read the data source's property names and types from Notion; writes nothing.
  --list-new  list transcript files in TRANSCRIPTS_DIR that have not been imported yet; contacts nothing.
  --push      create the page in Notion. The meeting date comes from --date, else from a
              YYYY-MM-DD in the file name, else from the file's modified date.

Usage:
  python3 notion_import/build_page.py --transcript T.txt --summary S.json
          [--recording URL] [--date YYYY-MM-DD] [--type "Team Sync"] [--project NAME]
          [--minutes-tab | --minutes MINUTES.md] [--dry-run | --check | --list-new | --push] [--force]

By default the page has Summary / Notes / Transcript tabs. Transcribe X's "minutes" export, if saved next to the
transcript (see minutes.py), is meant to be folded into the written Summary, not pasted in. Only with
--minutes-tab (or --minutes FILE) is it also copied, as it is, into a separate Minutes tab.
"""
import argparse
import datetime
import json
import os
import re
import sys
from typing import Dict, List, Optional, Tuple

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import minutes as minutes_tools  # noqa: E402
import notion_client as notion  # noqa: E402
import transcript_parser as parser  # noqa: E402

PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load_env(path: str) -> Dict[str, str]:
    values: Dict[str, str] = {}
    if os.path.exists(path):
        with open(path, encoding="utf-8") as handle:
            for line in handle:
                line = line.strip()
                if line and not line.startswith("#") and "=" in line:
                    key, value = line.split("=", 1)
                    values[key.strip()] = value.strip().strip("\"'")
    return values


def resolve(path: str) -> str:
    return path if os.path.isabs(path) else os.path.normpath(os.path.join(PROJECT_ROOT, path))


def with_times(text: str, times: List[str]) -> str:
    return text + "".join(" [%s]" % t for t in times)


def validate_summary(summary: dict, entries: List[dict]) -> List[str]:
    """Every timestamp cited in the summary must exist in the transcript."""
    known = {e["time"] for e in entries}
    problems = []

    def check(times: List[str], where: str) -> None:
        for stamp in times:
            if stamp not in known:
                problems.append("%s cites [%s], which is not in the transcript" % (where, stamp))

    for item in summary.get("action_items", []):
        check(item.get("times", []), "Action item '%s'" % item["text"][:40])
    for section in summary.get("sections", []):
        for topic in section.get("topics", []):
            check(topic.get("times", []), "Topic '%s'" % topic["title"][:40])
            for point in topic.get("points", []):
                check(point.get("times", []), "Bullet '%s'" % point["text"][:40])
    return problems


def transcript_lines(entries: List[dict]) -> List[str]:
    """One line per spoken entry, split on sentence boundaries if longer than Notion's 2000-character limit."""
    lines: List[str] = []
    for entry in entries:
        prefix = "[%s] %s" % (entry["time"], (entry["speaker"] + ": ") if entry["speaker"] else "")
        text = entry["text"]
        limit = notion.MAX_TEXT_CHARS - len(prefix)
        while len(text) > limit:
            cut = max(text.rfind(mark, 0, limit) for mark in (". ", "? ", "! ", "。"))
            cut = cut + 1 if cut > 0 else limit
            lines.append(prefix + text[:cut].strip())
            text = text[cut:].strip()
        lines.append(prefix + text)
    return lines


# --- Markdown (dry run) ---

def to_markdown(summary: dict, entries: List[dict], minutes_text: Optional[str] = None) -> str:
    out = ["# " + summary["generated_title"], "", "[ **Summary** tab ]", "", "### Action Items", ""]
    for item in summary.get("action_items", []):
        out.append("- [ ] " + with_times(item["text"], item.get("times", [])))
    for section in summary.get("sections", []):
        out += ["", "### " + section["heading"], ""]
        for topic in section.get("topics", []):
            out.append("- " + with_times(topic["title"], topic.get("times", [])))
            for point in topic.get("points", []):
                out.append("    - " + with_times(point["text"], point.get("times", [])))
    if minutes_text:
        out += ["", "[ **Minutes** tab: copied from Transcribe X ]", "", minutes_text.strip()]
    out += ["", "[ **Notes** tab, left empty ]", "", "[ **Transcript** tab ]", ""]
    for line in transcript_lines(entries):
        out += [line, ""]
    return "\n".join(out)


# --- Notion blocks (push) ---

def summary_blocks(summary: dict) -> List[dict]:
    # Layout follows the user's reference page (29 Oct Meeting): a heading_3 "Action Items",
    # the to-dos, then one heading_3 per section.
    blocks = [notion.block("heading_3", "Action Items")]
    blocks += [notion.block("to_do", with_times(i["text"], i.get("times", [])), checked=False)
               for i in summary.get("action_items", [])]
    for section in summary.get("sections", []):
        blocks.append(notion.block("heading_3", section["heading"]))
        for topic in section.get("topics", []):
            nested = [notion.block("bulleted_list_item", with_times(p["text"], p.get("times", [])))
                      for p in topic.get("points", [])]
            blocks.append(notion.block("bulleted_list_item",
                                       with_times(topic["title"], topic.get("times", [])), children=nested))
    return blocks


def page_properties(schema: dict, title: str, args: argparse.Namespace) -> dict:
    """Maps values onto the data source's real properties, using the types Notion reports."""
    by_name = {p["name"]: p for p in schema.get("properties", {}).values()}
    title_props = [p for p in by_name.values() if p["type"] == "title"]
    if len(title_props) != 1:
        raise notion.NotionError("Expected exactly one title property in the data source.")
    properties = {title_props[0]["name"]: notion.property_value("title", title)}
    wanted = {"Status": "Summarised", "Type": args.type, "URL": args.recording, "Project Name": args.project}
    for name, value in wanted.items():
        if not value:
            continue  # unknowable values stay empty
        if name not in by_name:
            raise notion.NotionError("The data source has no property named '%s'. It has: %s"
                                     % (name, ", ".join(sorted(by_name))))
        properties[name] = notion.property_value(by_name[name]["type"], value)
    return properties


def meeting_date(args: argparse.Namespace) -> Tuple[datetime.date, str]:
    """Returns the meeting date and where it came from."""
    if args.date:
        return datetime.date.fromisoformat(args.date), "--date"
    found = re.search(r"(\d{4})-(\d{2})-(\d{2})", os.path.basename(args.transcript))
    if found:
        try:
            return datetime.date(*map(int, found.groups())), "file name"
        except ValueError:
            pass
    try:
        header = parser.transcript_meta(parser.read_transcript_text(args.transcript)).get("date", "")
        found = re.match(r"(\d{4})-(\d{2})-(\d{2})", header)
        if found:
            return datetime.date(*map(int, found.groups())), "transcript header"
    except (parser.TranscriptError, ValueError, OSError):
        pass
    return datetime.date.fromtimestamp(os.path.getmtime(args.transcript)), "file's modified date"


def new_transcripts(env: Dict[str, str]) -> List[str]:
    folder = resolve(env.get("TRANSCRIPTS_DIR") or "./transcripts")
    log_path = resolve(env.get("PROCESSED_LOG") or "./processed.json")
    log = json.load(open(log_path, encoding="utf-8")) if os.path.exists(log_path) else {}
    if not os.path.isdir(folder):
        raise notion.NotionError("Transcripts folder not found: %s" % folder)
    found = []
    companions = set(minutes_tools.paired_minutes_files(folder))
    for name in sorted(os.listdir(folder)):
        path = os.path.join(folder, name)
        if not os.path.isfile(path) or name.startswith((".", "~$")) or name.endswith(".summary.json"):
            continue
        if name in companions:
            continue  # minutes belonging to a transcript; they ride along with it
        if os.path.abspath(path) in log:
            continue
        if not name.lower().endswith(parser.SUPPORTED_EXTENSIONS):
            print("Skipping '%s': unsupported file type (supported: %s)"
                  % (name, ", ".join(parser.SUPPORTED_EXTENSIONS)), file=sys.stderr)
            continue
        found.append(path)
    return found


SECTION_ICONS = {"Summary": "\u2611\ufe0f", "Minutes": "\U0001f4dd", "Notes": "\u270f\ufe0f", "Transcript": "\U0001f399\ufe0f"}


def add_sections(client: "notion.NotionClient", page_id: str, summary: dict, entries: List[dict], style: str,
                 minutes_blocks: Optional[List[dict]] = None) -> None:
    """Adds Summary / (Minutes) / Notes / Transcript to a page, as tabs (like Notion's own meeting notes) or toggles.

    The Minutes section exists only when a minutes export was found for this transcript.

    Content is appended in a second step because Notion accepts only two levels of
    nesting per request, and the summary's nested bullets would exceed that.
    """
    names = ["Summary"] + (["Minutes"] if minutes_blocks else []) + ["Notes", "Transcript"]
    if style == "tabs":
        labels = [notion.block("paragraph", name, icon={"emoji": SECTION_ICONS[name]}) for name in names]
        tab = client.append_children(page_id, [{"type": "tab", "tab": {"children": labels}}])[0]
        holders = client.list_children(tab["id"])
    elif style == "toggles":
        holders = client.append_children(page_id, [notion.block("toggle", name) for name in names])
    else:
        raise notion.NotionError("PAGE_SECTIONS must be 'tabs' or 'toggles', not '%s'." % style)
    if len(holders) != len(names):
        raise notion.NotionError("Expected %d sections on the page but Notion returned %d." % (len(names), len(holders)))
    section = dict(zip(names, holders))
    client.append_children(section["Summary"]["id"], summary_blocks(summary))
    if minutes_blocks:
        client.append_children(section["Minutes"]["id"], minutes_blocks)
    client.append_children(section["Transcript"]["id"], [notion.block("paragraph", line) for line in transcript_lines(entries)])


def push(summary: dict, entries: List[dict], env: Dict[str, str], args: argparse.Namespace,
         minutes_blocks: Optional[List[dict]] = None) -> str:
    client = notion.NotionClient(env.get("NOTION_TOKEN", ""))
    data_source_id = env.get("NOTION_MEETINGS_DATA_SOURCE_ID", "")
    if not data_source_id:
        raise notion.NotionError("NOTION_MEETINGS_DATA_SOURCE_ID is empty. Fill it in in .env.")
    date, _source = meeting_date(args)
    title = args.title or "%d %s Meeting" % (date.day, date.strftime("%b"))
    schema = client.retrieve_data_source(data_source_id)
    page = client.create_page(data_source_id, page_properties(schema, title, args),
                              [notion.block("heading_1", summary["generated_title"])])
    add_sections(client, page["id"], summary, entries, env.get("PAGE_SECTIONS") or "tabs", minutes_blocks)
    return page.get("url", page["id"])


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--transcript")
    ap.add_argument("--summary")
    ap.add_argument("--recording", help="link to where the recording is stored (goes in the URL property)")
    ap.add_argument("--date", help="meeting date, YYYY-MM-DD (needed for the page title when pushing)")
    ap.add_argument("--title", help="page title, instead of the default 'D MMM Meeting' (used for test pages)")
    ap.add_argument("--type", help="value for the Type property, e.g. Team Sync")
    ap.add_argument("--project", help="value for Project Name; leave out unless there is a standing value")
    ap.add_argument("--minutes", help="Transcribe X minutes export to copy into a separate Minutes tab")
    ap.add_argument("--minutes-tab", action="store_true", help="copy the matching minutes file next to the transcript into a separate Minutes tab")
    ap.add_argument("--push", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--list-new", action="store_true")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--force", action="store_true", help="push even if this transcript is already in the log")
    args = ap.parse_args()
    env = load_env(os.path.join(PROJECT_ROOT, ".env"))

    try:
        if args.check:
            client = notion.NotionClient(env.get("NOTION_TOKEN", ""))
            schema = client.retrieve_data_source(env.get("NOTION_MEETINGS_DATA_SOURCE_ID", ""))
            for prop in schema.get("properties", {}).values():
                print("%-24s %s" % (prop["name"], prop["type"]))
            return 0

        if args.list_new:
            for path in new_transcripts(env):
                print(path)
            return 0

        if not args.transcript or not args.summary:
            ap.error("--transcript and --summary are required")
        entries, unparsed = parser.parse_transcript(parser.read_transcript_text(args.transcript))
        if not entries:
            print("No spoken lines were recognised in the transcript.", file=sys.stderr)
            return 1
        glossary_path = resolve(env.get("GLOSSARY") or "./glossary.json")
        if os.path.exists(glossary_path):
            glossary = parser.load_glossary(glossary_path)
        else:
            print("No glossary found at %s; continuing without name corrections (see glossary.example.json)." % glossary_path,
                  file=sys.stderr)
            glossary = {}
        substitutions = parser.apply_glossary(entries, glossary)
        minutes_text = minutes_blocks = None
        minutes_path = args.minutes or (minutes_tools.find_minutes(args.transcript) if args.minutes_tab else None)
        if minutes_path:
            if not minutes_path.lower().endswith(minutes_tools.MINUTES_EXTENSIONS):
                raise parser.TranscriptError("Minutes must be .md, .txt or .docx, not '%s'." % os.path.basename(minutes_path))
            minutes_text = parser.read_transcript_text(minutes_path)
            minutes_entries = [{"text": minutes_text}]
            minutes_subs = parser.apply_glossary(minutes_entries, glossary)
            minutes_text = minutes_entries[0]["text"]
            for term, count in minutes_subs.items():
                substitutions[term + " (minutes)"] = count
            minutes_blocks = minutes_tools.markdown_to_blocks(minutes_text)
            print("Minutes copied from: %s (%d blocks)" % (os.path.basename(minutes_path), len(minutes_blocks)), file=sys.stderr)
        with open(args.summary, encoding="utf-8") as handle:
            summary = json.load(handle)
        problems = validate_summary(summary, entries)
        if unparsed:
            problems.append("Transcript lines not understood: %r" % unparsed)
        if problems:
            print("Cannot continue:\n- " + "\n- ".join(problems), file=sys.stderr)
            return 1

        if not args.push:
            print(to_markdown(summary, entries, minutes_text))
            print("\n---\nGlossary substitutions applied: %s" % (substitutions or "none"), file=sys.stderr)
            return 0

        log_path = resolve(env.get("PROCESSED_LOG") or "./processed.json")
        log = json.load(open(log_path, encoding="utf-8")) if os.path.exists(log_path) else {}
        key = os.path.abspath(args.transcript)
        if key in log and not args.force:
            print("Already imported: %s" % log[key]["page_url"], file=sys.stderr)
            return 1
        url = push(summary, entries, env, args, minutes_blocks)
        log[key] = {"page_url": url, "imported_at": datetime.datetime.now().isoformat(timespec="seconds"),
                    "glossary_substitutions": substitutions}
        with open(log_path, "w", encoding="utf-8") as handle:
            json.dump(log, handle, ensure_ascii=False, indent=2)
        date, source = meeting_date(args)
        print("Created: %s (%d action items; meeting date %s taken from the %s)"
              % (url, len(summary.get("action_items", [])), date.isoformat(), source))
        return 0
    except (notion.NotionError, parser.TranscriptError) as error:
        print(str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
