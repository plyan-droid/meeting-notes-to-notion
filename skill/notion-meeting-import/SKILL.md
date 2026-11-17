---
name: notion-meeting-import
description: Turn a GovTech Transcribe transcript into a Notion meeting page in the house format: generated title, Action Items, themed sections, full transcript. Use for every new meeting recording.
---

# Transcribe to Notion meeting page

GovTech Transcribe does the transcription. You write the summary. Notion stores the result.

Transcribe's own summary is not good enough and Notion's AI garbles local names, so the summary is written here, from the transcript, following the format spec below. When the user has also exported Transcribe's *minutes*, fold what they add into the same Summary (a `Decisions` section, a `Risks and Open Items` section, cross-checks); the user chose one combined Summary on 16 Nov 2026, not a separate Minutes tab. The transcript stays the source of truth. That spec is not a suggestion. It is reverse-engineered from the user's existing pages and every new page must match it.

## Two facts about Transcribe worth knowing

- It **accepts video files**. Live capture in Transcribe is audio only, but pre-recorded video uploads transcribe fine. So record the meeting in Teams/Zoom/Meet as normal, keep the video, and feed the same file to Transcribe.
- Classification: it holds up to RESTRICTED and SENSITIVE (NORMAL). The video file and the raw audio stay in government storage. **Never upload the recording itself to Notion.** Put a link to it in the page's `URL` property instead.

## Config

Read from `.env`, or ask once and save.

| Name | What it is |
|---|---|
| `NOTION_TOKEN` | Internal integration token. Needs **Insert content** and **Read content**. |
| `NOTION_MEETINGS_DATA_SOURCE_ID` | Data source ID of the meetings database (`Type`, `Status`, `URL`, `Project Name`). |
| `TRANSCRIPTS_DIR` | Folder where exported Transcribe transcripts land. |
| `GLOSSARY` | `glossary.json`, the mishear correction table. Default `./glossary.json`. |
| `PROCESSED_LOG` | JSON log of transcript file to Notion page URL. Default `./processed.json`. |

Notion calls send `Notion-Version: 2026-03-11`. Page parent is a data source, not a database:
`{ "parent": { "type": "data_source_id", "data_source_id": "..." } }`

If PlatformAI audio API credentials exist (`platform.ai.gov.sg`), pull the transcript directly instead of reading an export. Otherwise work from the exported file.

## Steps

1. **Read the transcript.** Pick up unprocessed files from `TRANSCRIPTS_DIR`, skipping anything already in `PROCESSED_LOG`. Keep the timestamps; they are needed in step 3.

2. **Clean the names.** Apply `glossary.json` substitutions to the transcript before summarising. Transcribe is better than Notion at local speech but still misses names. Unlike Notion's native block, nothing links into this transcript, so correcting it breaks nothing. Correct it. When a new mishear appears, add it to `glossary.json` and say so in the report.

3. **Write the summary** following the format spec below.

4. **Create the Notion page.**
   - Title: `D MMM Meeting`, e.g. `29 Oct Meeting`.
   - Properties: `Type` (e.g. `Team Sync`, `Briefing`), `Status` = `Summarised`, `URL` = link to the stored recording, `Project Name` only if the user has a standing value. Leave anything unknowable empty. Never guess a project name from the transcript.
   - Body, in this order: the generated title as a `heading_1`, then `Summary` / `Notes` / `Transcript` as three tabs, like Notion's own meeting notes (the look the user approved). Do not pass `--minutes-tab`; the user decided against a separate Minutes tab. (The API's `tab` block was verified working in this workspace on 16 Nov 2026; `PAGE_SECTIONS=toggles` in `.env` switches back to toggles.) `Notes` stays empty for the user to type into.
   - Transcript goes inside its toggle in paragraph blocks, batched. Watch the 2000-character per rich-text limit and the 100-children-per-request limit; chunk on timestamp boundaries, never mid-sentence.

5. **Log it.** Transcript file, page URL, timestamp, and any glossary additions. Then report: page link, number of action items, and anything flagged unclear.

## Format spec

### Generated title

One `heading_1` naming what the meeting actually was. Join two halves with `and` if the meeting had two distinct parts. Model: `Budget Briefing and Engineering Team Sync`. No date, no "Meeting Notes", no colon.

### Action Items

First thing under `Summary`, before any discussion section: a `heading_3` reading `Action Items`, then a flat `to_do` checkbox list, no nesting. (Matches the 29 Oct Meeting reference page.)

- Start with an imperative verb: Engage, Prepare, Find out, Continue, Check, Send, Update, Add, Wait for.
- Weave the owner into the sentence, do not prefix it. `Work with Sam on the vendor renewal and ask the vendor to contact the team directly` — not `Sam: vendor renewal`.
- Never invent an owner. If the transcript does not say who, do not assign.
- Merge related sub-tasks into one line: `Add small labels above the QR codes, enlarge them, and have the content double-checked before the event`.
- Note existing status in parentheses: `(ticket created)`.
- End each line with its transcript timestamps in square brackets.

### Discussion sections

`heading_3` per theme (as on the 29 Oct Meeting reference page), in the order the meeting ran. Where the meeting had separate sessions, say so in the heading: `Budget and Resources Briefing (Session 1)`, `Engineering Sync: Status Updates (Session 2)`, `Demo: Alert Setup Command`. `Announcements` goes last if there are any.

Under each heading, a short sub-topic bullet (`Infrastructure and security`, `Cost analysis`, `Q&A`) with the detail nested one level below it. Two levels of nesting, no more. A short section may use plain single-level bullets with no sub-topic, as the reference page does under `Announcements`.

Bullet style:

- Terse past-tense statements of fact. `MR raised to update the login docs and approved`. Not full sentences with subjects where the subject is obvious.
- Status words lifted straight from the meeting: done, in progress, awaiting review, not started.
- **Preserve every number exactly as said**: `$2-3 million`, `300% (3x)`, `40 users`, `10-30%`, `1.2.3`, `about $500`, `5-10 minutes`. Round nothing. Convert nothing.
- Q&A uses the question-then-answer shape: a bullet `Asked whether outstanding invoices before that date are handled by the requester`, then nested `Answer: the relevant team will handle them`.
- **Keep ambiguity visible.** Where the transcript genuinely does not resolve something, write it as unclear: `Unclear which team is involved: a partner group was briefed at a very high level`. Do not smooth it into a confident claim. This is the most important rule in the spec; a wrong-but-fluent line is worse than a flagged gap.
- Singapore/British spelling: optimisation, summarise, centralised. Do not Americanise.
- Every bullet ends with its transcript timestamps in square brackets.

### What replaces Notion's citation numbers

Inline `[12:13:04]` timestamps at the end of each line, matching the transcript inside the Transcript toggle. Notion's superscript citations cannot be created through the API by anything other than its own AI, and its own AI needs the raw audio, which is not going to Notion. Timestamps are the substitute and they are plain text.

## Running it in this project

The project is the folder this repository was cloned into. `.env` must already be filled in (see README.md); never print `NOTION_TOKEN`. Run commands from the project folder.

0. Transcript files may be `.txt`, `.md`, `.docx`, `.srt` or `.vtt` (other types are skipped with a message). Which of these Transcribe really exports is unconfirmed: if a real export is not understood (zero lines, or `unparsed_lines` not empty), do not import it; tell the user what the file looks like so the reader can be adapted.
0b. Transcribe X lets the user download the transcript (Markdown, PDF, Word, SubRip, WebVTT) and the minutes (Markdown, PDF, Word). The user saves them in the transcripts folder named alike, ending `transcript` and `minutes`, e.g. `team-sync-transcript.md` and `team-sync-minutes.md`. Run `python3 notion_import/minutes.py "<transcript>"`: it prints the paired minutes file, or nothing. If there is one, read it and fold what it adds into the Summary: a `Decisions` section and a `Risks and Open Items` section when the transcript supports them, and any detail the transcript backs up. The transcript is the source of truth. Where the minutes state something the transcript does not clearly say (an owner, a decision, a name), write it as unclear and say what the minutes say. Never cite a timestamp that is not in the transcript. `--list-new` does not list a minutes file on its own. PDF is not supported.
0d. Round-robin meetings such as standups: the host names the next person, then that person gives their update. Transcribe's speaker labels are unreliable in these meetings, so attribute each update to the person the host just named, and say when no name was called. Group the notes as one sub-topic per person, in the order they spoke.
0e. Names: `glossary.json` can hold a `roster` of the people the user meets (`confirmed` names checked by the user, `to_confirm` names only heard so far). Read it before writing notes. When the transcript has a name that is not on the roster but sounds like someone on it, and the context fits (for example the host calling the next person), use the roster spelling and mention the mapping in your report. If the sound or context does not clearly fit, write it as unclear. Never add a person to a meeting because they are on the roster. If a new name appears that is plausibly real, add it to `roster.to_confirm` with where it was heard, and say so in the report. Once the user confirms a mishearing, add it to `confident` so it is fixed automatically.
0c. Be thorough. A reference page for a two-hour meeting has about 13 action items and 5 to 8 bullets per sub-topic. Cover every substantive point, decision and number; do not compress to a short summary. Keep ambiguity visible rather than smoothing it over.
1. List transcripts not yet imported: `python3 notion_import/build_page.py --list-new`. If it prints nothing, there is nothing to do.
2. For each file, see the parsed and glossary-corrected lines: `python3 notion_import/transcript_parser.py "<transcript>"`. Summarise from that output, not from the raw file.
3. Write the summary as JSON next to the transcript, named `<transcript name>.summary.json`, in the shape documented at the top of `notion_import/build_page.py`: `generated_title`, `action_items` (`text`, `times`), `sections` (`heading`, `topics` with `title`, `times`, `points`). A topic with no `points` is a plain single-level bullet. `times` are transcript timestamps exactly as they appear; the builder rejects any that are not in the transcript. The builder adds the bracketed timestamps and the `Action Items` heading itself, so do not put them in the text.
4. Check it: `python3 notion_import/build_page.py --transcript "<transcript>" --summary "<summary>"` prints the page as markdown and contacts nothing.
5. Create the page: add `--push`. The meeting date comes from `--date YYYY-MM-DD`, else a date in the file name, else the file's modified date. Add `--type` and `--recording` only when the user has given them. A successful push is logged in `processed.json`; do not use `--force` unless the user asks for a duplicate.

Reference for style: the user's own `29 Oct Meeting` page in the Work Notes database. Keep the timestamps (the user confirmed this on 16 Nov 2026).

## Before the first run, confirm with the user

Participants should know the meeting is being recorded and transcribed. These meetings may cover sensitive internal matters, so also confirm that putting the summary text into Notion is within the workspace's approved classification — the recording staying in government storage does not by itself settle that. Ask once; do not assume.

## Do not

- Do not upload the recording or the audio to Notion. Link to it.
- Do not treat Transcribe's minutes as the source of truth. They may add detail, but check every claim against the transcript and flag disagreements. Do not copy them in as a separate tab.
- Do not resolve an ambiguity by picking the likelier reading. Flag it.
- Do not reorder sections to be tidier than the meeting was.
- Do not fill an empty property with a guess.
