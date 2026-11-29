# Meeting notes to Notion

Two small tools that work together:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/flow-dark.svg">
  <img alt="Pipeline: the Mac recorder produces an mp4, Transcribe X produces a transcript, Claude plus the skill writes the summary, the Python importer checks it and creates the Notion page. The importer never writes prose itself." src="docs/flow-light.svg">
</picture>

| Part | What it does | Runs on |
|---|---|---|
| **Meeting Recorder** (`Sources/`, `build.sh`) | A Mac app that records a meeting (microphone plus everything the Mac plays, optionally the screen) and saves it as an `.mp4` in `Movies/Meeting Recorder`. | macOS 15 or later only |
| **Notion importer** (`notion_import/`) | Reads a transcript downloaded from Transcribe X, checks a summary written for it, and creates a page in your Notion Notes table (Summary, Notes and Transcript tabs). | Anything with Python 3.9 or later. No extra packages. |

The summary is written by Claude using the skill in `skill/`. The Python code does not write summaries; it checks them and sends the page to Notion.

## What is deliberately not in this repository

Nothing private is stored here. On a new computer you bring these yourself:

- **`.env`**: your Notion token and database ID. Create it from `.env.example`. Never commit it or paste the token into a chat.
- **Transcripts, minutes and summaries** (the `transcripts` folder) and **`processed.json`**: these are meeting content.
- **`glossary.json`**: your list of name corrections. Start from `glossary.example.json`, or copy your own file across using an approved method.
- **The real skill file**: `skill/notion-meeting-import/SKILL.md` is a cleaned copy with generic examples.
- **Scheduled tasks** are stored per computer. See `docs/scheduled-task-prompt.md`.

Before using any of this on a work computer, check what your agency allows: personal GitHub, installing software, creating Notion tokens, and where transcripts may be saved.

## Setting up on another computer

1. **Get the code.** With a private repository you need to be logged in to GitHub.

   ```bash
   git clone <your-repository-url> meeting-notes
   cd meeting-notes
   ```

2. **Check Python.** It should print 3.9 or higher.

   ```bash
   python3 --version
   ```

3. **Create a Notion connection.** In Notion go to Settings, then Developer tools, then New connection (API token). Name it, keep **Read content** and **Insert content** on, and copy the token. On your Meetings page open the **•••** menu, then Connections, and add the connection.

4. **Create your settings file.**

   ```bash
   cp .env.example .env
   open -e .env        # on Windows use: notepad .env
   ```

   Paste the token after `NOTION_TOKEN=`. For the database ID, see "Finding the data source ID" below.

5. **Name corrections.**

   ```bash
   cp glossary.example.json glossary.json
   ```

   Add your team's names under `roster` in `glossary.json` (names only). Claude uses it to fix misheard names, and marks a name unclear when it can't tell.

6. **Check the connection.** This only reads, and lists the table's columns (it should show Name, Type, Status, URL and Project Name).

   ```bash
   python3 notion_import/build_page.py --check
   ```

7. **Try the example.** This prints a page and sends nothing anywhere.

   ```bash
   python3 notion_import/build_page.py --transcript examples/example-transcript.md --summary examples/example.summary.json
   ```

## Everyday use

1. Upload the meeting recording to Transcribe X. Download the **transcript** as Markdown (and the **minutes**, if you want them used) into the `transcripts` folder. Name them alike, ending in `-transcript` and `-minutes`, and put the date in the name, for example `2026-11-17 team sync-transcript.md`.
2. Have Claude write the summary, using the skill: copy `skill/notion-meeting-import` into `.claude/skills/` first. It saves `<transcript name>.summary.json` next to the transcript. The format is described at the top of `notion_import/build_page.py`.
3. Preview, then create the page:

   ```bash
   python3 notion_import/build_page.py --transcript "transcripts/<name>-transcript.md" --summary "transcripts/<name>-transcript.md.summary.json"
   python3 notion_import/build_page.py --transcript "transcripts/<name>-transcript.md" --summary "transcripts/<name>-transcript.md.summary.json" --push
   ```

Useful extras: `--list-new` shows transcripts not yet imported, and `python3 notion_import/transcript_parser.py <file>` shows how a transcript was read.

## Finding the data source ID

The importer needs the ID of the table (a "data source"), not the page. Easiest way: in Notion, open the table's settings, choose **Manage data sources**, then **Copy data source ID**. Paste it after `NOTION_MEETINGS_DATA_SOURCE_ID=` in `.env`.

## The Mac recorder app

Needs macOS 15 or later and Apple's command line tools (`xcode-select --install`).

```bash
./build.sh
open "Meeting Recorder.app"
```

macOS asks for Microphone access, and for Screen & System Audio Recording when you record video. Each time the app is rebuilt macOS may ask again, because the app is not signed with a stable identity. Recordings go to `Movies/Meeting Recorder` as `.mp4` with the microphone and the Mac's sound mixed into one audio track.

## Known limits

- The summary step needs Claude (the desktop app or Claude Code). Without it, write the summary JSON by hand following `build_page.py`.
- Notion's own AI Meeting Notes block cannot be created from outside Notion, so pages use ordinary tabs that look similar.
- Pages are created only through the Notion API calls in `notion_import/notion_client.py`, which were checked against Notion's documentation (API version 2026-03-11).
