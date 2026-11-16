# Scheduled import prompt

This is the prompt used by the twice-daily "Import new transcripts to Notion" task in the Claude desktop app (schedule: every day at 12:30 pm and 6:30 pm). Scheduled tasks are stored on one computer and are not part of this repository, so to get the same behaviour on another computer, create a scheduled task there and paste the text below, replacing `<PROJECT FOLDER>` with the full path of this project. Copy the skill first: `skill/notion-meeting-import` goes to `<PROJECT FOLDER>/.claude/skills/notion-meeting-import`.

---

Import any new meeting transcripts into the user's Notion "Work Notes" database. Work only in the project folder `<PROJECT FOLDER>` and use absolute paths.

1. Run: `cd "<PROJECT FOLDER>" && python3 notion_import/build_page.py --list-new`
   If it prints no file paths, reply "No new transcripts." and stop. Do nothing else. (Messages on stderr about skipped files are not errors; mention them in your report.)

2. Read `<PROJECT FOLDER>/.claude/skills/notion-meeting-import/SKILL.md` in full and follow it, especially the "Format spec" and the "Running it in this project" section, which gives the exact commands. Read `<PROJECT FOLDER>/glossary.json` too.

3. For each file listed in step 1, one at a time:
   a. Run `python3 notion_import/transcript_parser.py "<file>"` and summarise from its output (the glossary-corrected lines). If it reports `unparsed_lines` or zero entries, or the file cannot be read, do not import that file; report exactly what the file looks like (first few lines) and move on.
   b. Run `python3 notion_import/minutes.py "<file>"`. If it prints a path, that is Transcribe X's minutes for the same meeting: read it as well.
   c. Write the notes as JSON next to the transcript as `<file name>.summary.json`, in the shape described in the skill. Be thorough and detailed, in the style of the user's "29 Oct Meeting" page: an action-item list, then themed sections in the order the meeting ran, with sub-topics and fuller-sentence bullets covering every substantive point, every number exactly as said, British/Singapore spelling, and anything the transcript does not resolve written as "Unclear ...". If minutes exist, fold what they add into this one Summary (typically a "Decisions" section and a "Risks and Open Items" section placed before any closing section), but the TRANSCRIPT is the source of truth: where the minutes state something the transcript does not clearly say (an owner, a decision, a name), write it as unclear and mention what the minutes say. Never invent an owner, a decision, a deadline or a timestamp. Cite only timestamps that appear in the transcript. Do not create a separate Minutes tab (never pass --minutes-tab or --minutes).
   d. Run the dry run (`--transcript` and `--summary`, no `--push`). If it prints "Cannot continue", fix the summary and retry; do not push until it is clean.
   e. Push: add `--push`. Do not pass `--type`, `--recording` or `--project`; those stay empty. Do not pass `--date`; the builder takes the date from the file name, the transcript's Date line, or the file's date. Never use `--force`.
   f. If the push fails, do not retry it and do not use `--force`, because a partly created page may already exist. Report the exact error and stop.

4. If the transcript contains a likely mishear that is not in the glossary, add it under "confirm" in glossary.json with a note of where it was heard. Do not add to "confident" yourself.

Rules:
- Never print, copy or move the NOTION_TOKEN value from `.env`.
- Do not ask the user the skill's two "before the first run" confirmations; the user has already declined them.
- Do not contact any service other than the Notion API through `notion_import/build_page.py`.
- Do not delete or edit existing Notion pages, and do not delete transcript or minutes files.

Finish with a short report: for each transcript, the page link printed by the push, the number of action items, whether minutes were folded in, the meeting date used and where it came from, anything marked unclear, any files skipped or refused, and any glossary additions.
