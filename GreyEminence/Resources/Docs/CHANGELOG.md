# Changelog

All notable changes are listed here, newest first. Recent releases have
full detail; older ones are summarized. The version number tracks
`MARKETING_VERSION` in `project.yml`.

## 0.60.1 — 2026-12-30

- Meetings whose re-processing failed are searchable again. The launch
  sweep skipped them for good and hid **Index for search** in their header,
  so rebuilding the index left them out.

## 0.60.0 — 2026-12-30

**Search: Cohere Embed v4**
- Added Cohere Embed v4 as a search method. Unlike v3, it can be used from
  us-east-2, so search can run on an account in that region. Choose it in
  Settings → AI → Search embeddings. Switching rebuilds the index, because
  vectors from different models can't be compared.
- When a region doesn't offer the chosen Cohere model, the error now says
  so. Bedrock's own message only calls the model identifier invalid.

**Works with the 5.5 Claude models**
- Meeting analysis and everything else that uses Claude now works with
  Sonnet 5.5 and Opus 5.5. Both reject the way the app asked earlier models
  not to think before answering, so every request would have failed. The app
  now uses the form each model accepts. Opus 5.5 always thinks a little, so
  it runs at low effort with a higher output limit.

**AWS accounts are checked before they're offered**
- The account pickers in Settings → AI now list only accounts that can call
  the selected model. Each account is sent one tiny request when the pane
  opens or you press **Refresh accounts**. The ones that can't are named
  underneath with the reason. This covers the main AI account, screen-frame
  analysis and search embeddings.

## 0.59.0 — 2026-12-11

**Experiment: Voice Dynamics**
- A new experiment, off by default: turn on **Voice dynamics** in
  Settings → Audio → Experiments. Each finished meeting then gets a Voice
  Dynamics section with an **Analyse Voices** button. Nothing is measured
  until you click it.
- From the transcript it measures each speaker's talk share, pace (words
  per minute), turns, longest turn, and how often they cut in or were cut
  off.
- From the recorded audio it measures pitch, pitch spread and loudness for
  each line, on the speaker's own track (the microphone for you, system
  audio for everyone else). Each speaker is scored against their own norm,
  not against each other. That energy is charted over the meeting, and
  the lines that stand furthest above or below it are listed. Click one to
  go to it in the transcript.
- Energy is vocal arousal, not emotion. It can't tell excitement from
  irritation, and the call app's noise suppression flattens the far side.
- Runs on the CPU at low priority, with no Neural Engine model. It won't
  start while a recording is live, and it stops if one begins. Results are
  kept beside the meeting and outlive its audio. They are deleted with the
  meeting.

## 0.58.0 — 2026-12-09

**Refinements: a Deferred box, and specs with versions**
- Acceptance criteria have a new **Deferred** box, between Could and
  Won't, for what you want but not in this version. Won't still means
  decided against, and goes in the spec as a non-goal. Deferred criteria
  stay out of this version's criteria and get their own **Deferred to a
  Later Version** list at the end of the spec.
- A feature's spec can now have versions across meetings. When a later
  meeting refines the same feature, choose **Versions → Continue an
  Earlier Spec…** on its report, or accept the suggestion when the
  feature names match. That report becomes v2 and starts with what v1
  left behind. v1's deferred criteria arrive in To sort, so you decide
  whether they're in this version. Its unanswered questions and its
  constraints arrive too, still marked Confirmed or To verify. Anything
  this meeting already said isn't added twice. Carried items are marked
  "From v1".
- Once v2 continues it, v1 is kept exactly as it was, so the original spec
  stays readable. Its rationale and spec are shown without controls, and
  it can't be regenerated. The **v1 → v2** strip under the title switches
  between versions, and list rows show which version each report is.
  Removing the latest version from the spec makes the one before it
  editable again. Carried items you haven't touched go with it.
- **Constraints & Assumptions now come before Decisions**, in the
  rationale, the spec, exports and Jira tickets, since the decisions were
  made with the constraints in mind.

## 0.57.10 — 2026-12-09

**Bluetooth headphones no longer garble the other side of the call**
- If Bluetooth headphones were already the default output when a recording
  started, the other people in the meeting were recorded at the wrong speed
  and none of it transcribed, with no error shown. Joining without them and
  connecting them later worked. Headphones like these change their sample
  rate when an app opens their microphone, and the capture followed them.
  System audio capture now keeps time with the built-in speakers whatever
  the output device, and the log warns if the rates ever disagree.
  Contributed by Besendorfer.

## 0.57.9 — 2026-12-02

**Release build fixes**
- The 0.57.6 to 0.57.8 release builds failed on CI's older toolchain
  (Xcode 16.4, macOS 15) — a private property in the meeting header, a
  buffer handed between threads in the microphone recorder, and a test that
  assumed a macOS 26 view — so none of them shipped. Nothing user-facing
  changes; this is the first build of everything since 0.55.1 to go out.

## 0.57.6 — 2026-12-02

**Refinements: constraints are sorted by how sure you are, not by priority**
- Must / Should / Could / Won't says how much a requirement matters to
  deliver, which suits acceptance criteria but not constraints — those bound
  the design rather than ask to be built. The section is now "Constraints &
  Assumptions", and its boxes are **Confirmed** (checked, and the design has
  to respect it), **To verify** (said in the meeting, nobody has checked) and
  **Doesn't apply** (wrong or not relevant; left out of the spec), with To
  sort as before.
- The spec keeps them apart: Confirmed constraints stay under Constraints /
  Non-goals, and To verify ones move to a new **Assumptions to Verify** list
  rather than being stated as fact. It only appears when there is something
  in it. The review summary counts how many are still to verify.
- Nothing you already sorted is lost. Constraints you had put in Must or
  Should become Confirmed, Could becomes To verify, and Won't becomes
  Doesn't apply; Ignore stays left out. Acceptance criteria are unchanged.

## 0.57.5 — 2026-12-02

**Refinements opens without the stall**
- Opening Refinements froze the app for a few seconds. Each row and meeting
  header counted who spoke by reading the meeting's whole transcript on the
  main thread — profiled at 55% of the time spent opening the list. The
  speaker dots are now tallied in the background, one meeting at a time, and
  fill in as they arrive; the rows keep their height so nothing jumps.
- The list also stopped fetching every meeting in the store just to keep the
  few hundred that could be refinements.

## 0.57.4 — 2026-12-02

**Gray band over the top of the detail pane on macOS 27, gone**
- On macOS 26 and later, AppKit adds a titlebar-height background view to each
  split-view item. Our split views sit below the toolbar, so on the detail
  side that view landed on the screen header as a 52pt gray band — it smeared
  the meeting title and ID, and showed in Archive and Interviews too. It is
  now hidden for the detail column. The sidebar's glass and the list's own
  blur under its section headers are unchanged.

## 0.57.3 — 2026-11-12

**A mic that goes silent is flagged within a minute**
- When the microphone delivers pure silence while the call is audible, a
  banner now says so after about 60 seconds and clears itself when audio
  returns. On 2026-11-12 the Yeti sent exact zeros for five minutes —
  to Teams as well — until the mic was switched in Teams and back.
- The "System audio has stopped flowing" banner now clears when audio
  returns, and mic and system-audio banners no longer overwrite each other
  or other errors.

**Under the hood**
- Screen-share frame checks, the microphone recorder and the
  diagnostics snapshot were tidied; the audio thread no longer allocates
  memory for stereo microphones.

## 0.57.2 — 2026-11-11

**No more false "System audio has stopped flowing" banner**
- The system-audio watchdog compared against the previous recording's last
  buffer, so the first seconds of a new recording could show "stopped
  flowing (62046s)". The timer now starts fresh with each recording.

## 0.57.1 — 2026-11-06

**Your microphone is recorded on every mic, including webcam mics**
- When Teams used a Logitech C920 webcam's microphone, recordings got
  nothing from it — every call since late October where Teams picked the
  webcam has the other participants but not you. The recorder now
  captures the microphone directly from the device, which works at any
  sample rate (the C920 runs at 16 kHz, most mics at 48 kHz) and starts
  reliably.
- If your microphone does stop sending audio, the recorder keeps trying
  for the rest of the call instead of giving up after twenty seconds,
  and switches to your Mac's default microphone in between so you are
  still recorded. The warning clears itself when your audio is back, and
  no longer stays up after the recording ends.

**Screen share: no more empty screenshots**
- "Content sharing has ended", "Loading content…", blank pop-outs and
  Teams notifications over an empty pop-out are no longer saved as
  screenshots. They are recognised from the picture itself, so this
  holds even when on-screen text recognition fails — it failed on every
  frame from Oct 30 to Nov 5, and those placeholders were kept as
  content all week.
- The pop-out is still watched after a share ends, so the next share in
  it starts a new set of screenshots. A single blank moment mid-share
  (a slide transition) doesn't end the share.
- When text recognition is down, frames are no longer all marked
  "visual only", which had left most of them unanalysed. A run of
  failures is now logged once as an error.

## 0.57.0 — 2026-10-29

**Import a recording as a meeting**
- **File → Import Recording…** takes an audio or video file you already
  have, such as a Teams call recording, a voice memo or a downloaded
  call (m4a, mp3, wav, aac, aiff, caf, flac, mp4, mov, m4v). The sheet
  shows its length and size and lets you fix the title and date before
  importing.
- The audio is extracted (from a video, its audio track) and goes through
  the same pipeline as Re-process: on-device Whisper transcription,
  speaker separation, transcript corrections, the summary and action
  items, and search indexing. Progress shows on the meeting like any other
  re-processing job. Allow roughly 20 minutes per hour of audio.
- A recording is one mixed track, so voices come in as Speaker 1,
  Speaker 2… and nobody is "Me". Rename them in the meeting.
- A video can also bring **screenshots**: the picture is sampled at the
  screenshot interval and the frames that changed are kept, with
  on-device text recognition, in the meeting's Screen Share tab. This is
  **off by default**; turn it on in Settings → Screen Share → Imported
  Video, or per import in the sheet. Frames aren't sent to Claude on
  import. Choose Analyze in the Screen Share tab to have them described.

## 0.56.0 — 2026-10-26

**Share a meeting with another Grey Eminence user**
- **Export Meeting…** in a meeting's right-click menu (in the list and
  the Archive) saves it as one `.greymeeting` file holding the record:
  the transcript and speaker names, the participants, the title, date,
  length and call app, and screen-share recaps. The screenshots are on by
  default; the audio is off by default, since it is most of the file's
  size. A split meeting's audio can't go, because its file still holds
  the other part of the recording.
- The analysis stays with you. Action items are picked for one person,
  and a summary follows your prompts and model, so the summary, open
  questions, topics and action items are not in the file. The recipient's
  Grey Eminence writes its own.
- **File → Import Meeting…**, or double-clicking the file, shows what it
  holds and who shared it, then adds it as a meeting of your own,
  searchable in Ask. **Analyze with my settings after importing** (on by
  default) runs the analysis as soon as it opens. Left off, the meeting
  says it hasn't been analysed and offers an **Analyze** button.
- "Me" is relative, so it is rewritten both ways. The sender's lines go
  out under their name. Lines under your My Profile name or speaker
  aliases come in as "Me".
- The sender is always listed as a participant, even for a meeting with
  no attendees, and marked as the sender. Participants are matched to
  your contacts by email, then by name, then by speaker aliases either
  side knows them by; anyone new is added. The export sheet points out
  when your own contact has no email, since email is what matches you
  reliably on someone else's Mac.
- An imported meeting gets new IDs throughout, so importing the same file
  twice, or sending a meeting back to the person who recorded it, can't
  collide with what is already there. The import sheet points out a
  meeting you already have. Imports show an **Imported** badge in the
  meeting header and an icon in the list. They can't be re-transcribed:
  their microphone track is the sender's voice, and re-transcription
  would label it as you.
- If you keep audio for a limited time, a meeting older than that loses
  its imported audio and screenshots at the next launch, like your own
  recordings. The import sheet says so first.

## 0.54.2 — 2026-10-09

**Screen-share capture no longer grabs the Teams meeting window**
- A Teams update stopped suffixing its windows "| Microsoft Teams", so
  the meeting window — now titled with just the meeting's name — read as
  a shared-content pop-out and was captured. Teams windows now
  auto-capture only on a share title ("Shared content | …", "… is
  presenting"), which the pop-out has always carried; any other Teams
  window can still be picked by hand.

## 0.54.1 — 2026-10-06

**Screen-share capture keeps going after a share ends**
- When a presenter stops sharing — to share something else, or to hand
  over — Teams shows "Content sharing has ended" in the pop-out. That
  screen is skipped, never captured, and the window stays watched,
  checked every 3 seconds, so the next share in it is picked up within
  seconds as a new share with its own recap. Since 0.23.5 the placeholder
  shut the window out for the rest of the meeting, because Teams keeps the
  same pop-out and title, and every share after the first was lost.
- A share now starts on its first frame of content, not when a likely
  window appears, so a pop-out that only ever shows the placeholder opens
  nothing however often Teams rebuilds it.
- Teams' notification pop-ups ("Microsoft Teams (Notification Center)")
  are no longer captured as a share at the start of meetings.

## 0.54.0 — 2026-10-02

**Dark mode**
- **Appearance** — Match System, Light or Dark — in Settings → General and
  the View menu, for every window, sheet and menu. The interview character
  sheet stays on its paper, and exports stay light.

**Diagrams**
- A new **Diagrams** view lists meetings with something to draw: a
  **flow** — a sequence of events or steps the meeting walked through — or
  a **timeline** of deliverables and milestones placed in time. The final
  analysis now looks for both (analysis prompt `meeting.v8`); meetings
  analysed before this are checked in the background from their stored
  summaries, twenty at a time, the first time you open the view. Each
  meeting's analysis also lists its diagrams, with a + to add one the
  detection missed.
- **Flows** are drawn natively, top to bottom: a start, steps, decisions
  as diamonds with labelled branches, loops and retries as dashed arrows
  back up the side, and who or what does each step. An arrow that skips
  rows runs between the boxes rather than across them, the order with the
  fewest crossings is kept, and straight chains stay straight.
  A flow is one process as it runs: what the meeting said about it —
  critiques, a proposed redesign, who should own it — goes in the summary
  and open questions, not the steps. One process talked through twice is
  one flow. Nothing follows an end, and a decision has at least two ways
  out (prompt `diagrams.v3`, checked again in code).
- **Detect and Redraw**, in a meeting's Diagrams menu or on a diagram in
  the list, looks for that meeting's diagrams again from its transcript
  and draws them.
- **Timelines** put each deliverable on a real date axis — a bar from
  start to due, a dot for a due date, a diamond for a milestone — with the
  meeting and today marked and owners beside each. Relative dates ("next
  Friday", "end of Q4") are worked out from the meeting date and drawn
  lighter as estimates, with the phrase kept; items with no date are
  listed below, each with **Set Date…** to place it or **Ignore** to leave
  it off (Ignored items can be restored). A timeline is a Gantt chart —
  names and owners in a column on the left, dates across the top — on a
  page with its summary, what's undated and its risks; a deliverable's
  details open beside it. The canvas uses the same background as a
  meeting.
- A flow fills the pane and zooms and pans like a map: the mouse wheel, a
  pinch or ⌘+ / ⌘− / ⌘0 to zoom about the pointer, drag or two-finger scroll
  to move around, Fit to see it whole. It opens fitted.
- One sidebar holds the rest: an overview (summary, counts, what was left
  open) until you click a step or deliverable, then what it is, an Edit
  form with labelled fields, and the transcript it came from — a
  speaker's fragments joined into readable passages, one click from the
  meeting at that moment. Redraw asks first once you've edited.
- Export as PDF or PNG, or **Copy as Mermaid** to paste into Jira,
  Confluence or GitHub, which draw it.

**Meeting prep**
- Prep now brings in what your *other* meetings say about a meeting's
  subject. It searches their transcripts for the distinctive words in the
  title — "Cadence Eng Sync" searches for Cadence, ignoring words like
  sync, weekly, eng and prep — and sums up what they say in a few
  **Related Discussions** points, each naming the meetings it came from.
  Only passages that actually mention the subject count, from the last 90
  days; a recurring meeting's own past occurrences are left to the series
  prep above it. A one-off meeting gets the card only when something
  turns up.
- **Prepared ahead.** Shortly after launch, prep runs for each of today's
  remaining meetings, so it's ready when you open the recording screen.
  About 15 minutes before each one it runs again, so a meeting held in
  between — often one to prepare for this one — is included. Meetings
  earlier the same day come first, marked as such for the summary.
- Fixed: once recording started, prep showed the recording itself as
  "the last time you recorded this meeting", and the related search was
  cancelled.
- A moved or edited occurrence of a recurring meeting is now recognised
  as part of its series, so it gets the series' prep.

## 0.53.0 — 2026-09-26

**Refinements: review the rationale, then write the spec**
- Every part of a report's rationale can now be worked on. Acceptance
  criteria and constraints are sorted on a board: Must, Should, Could,
  Won't and Ignore are boxes with counts at the top, closed until you open
  them, and unsorted items wait below in To sort — drag each into a box
  and the workspace clears as you go. Move to… in an item's menu does the same by click.
  Reword any item, including the intent; add a note to any item; resolve
  an open question with its answer, or reopen it; ignore an item so it
  stays out of the spec; and add your own items to any section.
- The spec is no longer written in the first pass. Accept Rationale, above
  the rationale, writes it from the rationale as you reviewed it: your
  wording and priorities kept, left-out items left out, resolved questions
  folded into what they settle, your notes followed. Then check it and
  Verify Spec.
- Statuses follow the work: New → In Progress (opened or worked on) →
  Accepted (rationale accepted, spec written) → Verified → Filed in Jira.
  Changing an accepted rationale reopens it and marks the spec out of
  date. Reports from 0.52.0 carry over: Read is now In Progress, Approved
  is Verified.
- Exports and Jira tickets use the reviewed rationale and the spec written
  from it. Reports built before this keep their first-pass spec, labelled
  a draft, until you accept their rationale.
- Regenerating a report you've reviewed asks first: the review goes with
  it.
- Refinements opens faster: the check for new topics to sort only runs
  when a meeting has been analysed since the last one, reads just the
  topics, and waits until the view has drawn. Grouping by Topic shows the
  topics that span two or more meetings (up to 50) and puts the rest
  under Other Topics — instead of thousands of one-meeting sections.
- Grouping by Meeting uses the same date blocks as the Meetings list,
  newest first, and shows each meeting once — title, time, length,
  speakers — with its features listed under it.

## 0.52.0 — 2026-09-25

**One copy at a time**
- The released app and a development build no longer run on the same data
  together. Both were recording every call, which left duplicate meetings.
  A released copy that opens while a development build is running now
  steps aside and brings the development build forward. A development
  build that opens while the released app is running offers to quit it,
  but not while it's recording a call.
- A recording no longer links itself to a calendar event another meeting
  already recorded. A second call soon after a meeting was taking that
  meeting's title and attendees, because its event was still within the
  hour. If the only nearby event is already recorded, you're asked
  instead; pick it there if the call really is a continuation.

**Topics**
- Every meeting topic now has a **category**: People, Organizations,
  Projects, Services, Technology, Concepts, Places or Other. Topics are
  sorted once each across the whole library (contacts' names without the
  model, the rest on Haiku with a meeting each came up in for context),
  starting the first time you open the Topic Map or Refinements; after
  that only new topics are sorted.
- **Aliases**: other names for the same thing count as one topic, shown
  under the full name — "Carlos" under "Carlos Ayala Gonzalez", "dynamo"
  under "DynamoDB". Right-click a topic to change its category or to
  separate an alias; your choices are kept through later sorting.
- **Topic Map**: category chips over the graph show or hide each kind, and
  hidden kinds make room for other topics among the ones drawn. Each topic
  shows its category, and the detail panel lists its other names.
- **Refinements**, grouped by Topic, has the same chips, with People off
  by default (replacing the contact-name filter).

**Recording**
- A **Prep** button in the recording toolbar opens the meeting's prep
  (open tasks and questions carried over from past occurrences) in a
  popover, with a count of what's open. It appears whenever the recording
  is linked to a recurring calendar meeting.
- Prep now loads however the calendar link is made. Before, only a meeting
  picked on the idle screen got prep; a recording started from the menu
  bar or the auto-detector, or linked from the toolbar mid-call, had none.
  Unlinking the event clears it.
- The meeting being recorded no longer shows in the Meetings list until
  you stop; it's in New Recording until then.

**Refinements**
- **Group the list** by Date, Meeting, Status or Topic. Meeting puts each
  call's features under one header. Topic uses the meetings' own topics,
  the same ones the Topic Map counts, ordered by how many meetings
  mention them or by the most recent; topic sections start folded, and a
  meeting shows under each of its topics. Every section folds.
- **Review status** for each report: New, Read, Follow-up, Approved, Filed
  in Jira and Rejected. Building a report makes it New (a blue dot in the
  list), opening it makes it Read, and creating its Jira ticket makes it
  Filed; set the rest from the Status menu in the report header or by
  right-clicking a row. Rejected refinements are hidden unless you turn on
  Show Rejected in the list's filter menu. Reports built before this
  count as New, or Filed if they already have a ticket.
- A meeting is split into several features less eagerly. The approach
  discussed for building a feature — its architecture, a design pattern
  like an outbox, a queue, retry handling — now counts as part of that
  feature rather than a second one, and a second feature has to have its
  own intent and acceptance criteria. The final analysis and the
  background check share the same rules (analysis prompt `meeting.v6`).
- Meetings already listed under more than one feature are re-scored once,
  in the background, the next time you open Refinements. Reports you
  already built are kept; where two features merge into one, the one that
  remains shows its own report.
- Internal cleanup: the report view no longer rebuilds its citation index
  on every click, and long report generations ask the AI client for a
  longer timeout explicitly instead of it being guessed from the token
  budget.

## 0.51.0 — 2026-09-23

**Refinements**
- A new **Refinements** view in the sidebar lists features worked through
  in meetings. The final analysis now judges how likely a meeting is to be
  a refinement and names each feature it refined (up to four, most time
  first) — a meeting that refined three features has three rows, each with
  its own report and ticket. Meetings analysed before this are checked in
  the background the first time you open the view, from their stored
  summaries (not transcripts), twenty at a time. Each row shows the
  meeting's title, date, duration and initials for the people who actually
  spoke; select one to read the meeting's summary before building a report.
  Right-click any meeting
  to **Add to** or **Remove from Refinements**; your choice beats the
  analysis. **Open Meeting** there, in the report header, and on each
  cited passage takes you to the meeting itself.
- A **Possibly · Likely · Definitely** slider above the list filters by how
  sure the analysis was (50%, 70%, 85%); meetings you added always show.
  The list is divided by date — Today, Yesterday, This Week, then months.
- Select one and **Build Refinement Report**. It reads the transcript (plus
  any shared-screen recap, where a ticket on screen counts as the original
  requirements) and reconstructs what the meeting decided. The
  **Rationale** tab has the intent, acceptance criteria labelled EXPLICIT /
  EMERGENT / INFERRED, decision cards with reasons and alternatives,
  rejected approaches, constraints, notes for whoever implements or
  reviews it, and open questions. The **Effective Spec** tab has the concise
  spec to put in a ticket or PR. Generation carries on if you look at other
  meetings meanwhile.
- Every rationale item carries numbered citations, like Ask's. The evidence
  lives in the **Sources** panel on the right (⇧⌘I): click a number and the
  panel scrolls to the transcript lines behind it, or switch the panel to
  **Transcript** to read the whole meeting with cited lines marked.
- The report is kept; Regenerate runs it again, and the view says when the
  transcript has changed since. **Export** saves a PDF of the full report or
  just the spec, laid out as in the app, copies either as Markdown, or saves
  a `.md` file.
- **Create Jira Ticket** drafts a ticket from the spec (or the full report),
  editable before it's filed, and creates it through the Jira Cloud API.
  The ticket is linked from the report afterwards. Set up the site, email,
  API token (kept in the Keychain) and default project under
  **Settings → Jira**.
- All three prompts are editable under Settings → Developer → Edit AI
  Prompts, and the calls appear in AI Usage under Reports. The meeting
  analysis prompt version is now `meeting.v5`.
- When a meeting refined several features, each report is told to cover
  only its own feature.
- Database schemas V24 and V25 (four meeting fields, all optional or
  defaulted; lightweight migrations).

## 0.50.1 — 2026-09-19

**AI settings in tabs**
- The AI pane is split into Account, Meeting Analysis, Screen Frames and
  Search tabs instead of one long scroll. "Change in AI settings" links
  from Ask and Screen Share open the matching tab.

## 0.50.0 — 2026-09-19

**AI settings in one pane; a master account with per-feature overrides**
- Settings → AI now holds every model the app calls and whose account pays
  for it: Meeting analysis (as before), Screen-frame analysis (moved from
  Screen Share) and Search embeddings (moved from Ask). Screen Share keeps
  capture and analysis behaviour; Ask keeps index status, Reindex and
  Maintenance. Both link back to AI settings where the model is chosen.
- Each of the two secondary features has an **AWS account** picker: the
  main AI account, the same as the other feature, or a named `~/.aws`
  profile with its own region. A "Uses: profile · region" line shows what
  the choice resolves to. The embedding account you had set carries over.
- A feature pointed at a different account calls the foundation model
  directly rather than the inference-profile ARNs from
  trajector-settings.json, which belong to the main account.

## 0.49.2 — 2026-09-19

**Embedding costs show up in AI Usage**
- Cohere embedding calls were never recorded — only Titan's were, from the
  first reindex in August — so the Ask index (40,000 chunks) and every
  question's embedding were missing from the ledger. Bedrock reports the
  billed tokens in a response header, and the app now reads it: one row
  per batch of 96.
- Cohere Embed v3 ($0.10/MTok) and Titan v2 ($0.02/MTok) are priced, so
  embedding rows carry a dollar estimate instead of leaving the total
  marked partial. A full reindex of a large library is about fifty cents.
- Embeddings get their own rollup in AI Usage, "Search index", instead of
  hiding in "Everything else".

## 0.49.1 — 2026-09-19

**Ask keeps working on keywords when the embedding model is unreachable**
- An expired AWS session used to surface in Ask as "Nothing matched within
  last 7 days. Try widening the date range." — the question couldn't be
  embedded, and the whole search was abandoned. Search is hybrid (vector +
  keyword) and the keyword half needs no network, so it now runs alone in
  that case and the answer is grounded in exact-wording matches.
- The turn says so: an orange line under the question reads "Keyword
  matches only — the question couldn't be embedded (profile …, reason)".
  When keywords find nothing either, the error names the credential
  failure and says to refresh the AWS session, instead of blaming the date
  range.

## 0.49.0 — 2026-09-18

**Updates come first at launch**
- The app already checked for an update on every launch, but nothing
  waited for the answer — maintenance, recording auto-detection and the
  AI task tidy-up all started underneath, and an "Install and Relaunch"
  could land on top of a recording that had just begun. Launch now waits
  for the update check ("Checking for updates…" in the status bar) before
  any of that starts. If you choose Install, nothing else runs — the new
  version picks up after the relaunch. Skip or Remind Me Later continues
  as normal.
- Capped so a launch never stalls: 10 seconds for the check when offline
  or GitHub is slow, two minutes for an update alert left unanswered.

## 0.48.0 — 2026-09-16

**AI task tidy-up**
- New **Tidy with AI** button in the Tasks view. One pass rates every open
  task High, Medium or Low, merges duplicates into the better-worded one
  (carrying over the owner and due date), closes tasks that repeat
  something already done, and drops items that were never tasks. It
  applies straight away, but nothing is deleted: dropped and merged items
  are marked Won't Do with the reason ("Duplicate of …", "not a task") shown
  on the row, and Restore puts them back. Each one is also listed in the
  Activity Log.
- Priority shows as a badge on each task and in Task Details, and the
  Tasks view can sort by it.
- **Settings → General → Tasks** gains *Tidy tasks automatically with AI*,
  off by default. When on, the pass runs at launch once a day, and only
  when tasks the pass hasn't seen have appeared. *Tidy now* runs it on
  demand and shows the last result.
- Safety cap: a pass that wants to drop more than 60% of the list keeps
  its ratings but holds the dismissals back, and says so.
- The pass is a new line in AI Usage ("Task tidy-up") and its prompts are
  editable under Developer → Prompts.

## 0.47.3 — 2026-09-15

**Changelog fully caught up**
- Backfilled the entries for 0.33.0 through 0.44.0 — the Claude 5 move,
  call-microphone recording and segment playback, the mis-heard-word fixes,
  the far-side-audio fix, speaker-bleed handling, Prep-card task tick-off,
  and concurrent re-transcription — which had shipped without notes.

## 0.47.2 — 2026-09-14

**Changelog caught up**
- This changelog now covers the recording, screen-share, disk-space and
  pinning work from 0.45.0 through 0.47.1, which had shipped without notes.

## 0.47.1 — 2026-09-14

**Internal cleanup after the last few releases**
- No change you can see: the code behind the recent recording, screen-share
  and re-transcription work was tidied up — duplicated logic merged, a
  couple of redundant background timers removed — so the next changes to it
  are safer. Everything behaves exactly as it did in 0.47.0.

## 0.47.0 — 2026-09-14

**Pin the meetings you keep going back to, and save a line's audio**
- Right-click a meeting and choose Pin. It moves to a Pinned section at the
  top of the list and stays there however old it gets, instead of ageing
  into the archive with everything else. Pin or unpin any meeting from its
  right-click menu; the first recording you finish after this update asks
  once whether you'd like to pin it.
- Right-click a line in the transcript and choose Save Audio Clip… to write
  just that moment to an .m4a file — the same audio the play button plays,
  from the same track (the speaker's own mic, the system audio, or both).

## 0.46.0 — 2026-09-14

**Re-transcription says what it's waiting on, and warns before the disk bites**
- The first re-transcription after an update — or after macOS clears the
  app's caches to free space — has to rebuild Whisper for the Neural Engine,
  which takes ten minutes or more with nothing to show for it. The progress
  bar used to sit there looking frozen, and cancelling looked ignored. It
  now says it's preparing the model, and that the step can't be interrupted.
- A low-disk warning appears at launch and when you start recording, well
  before a write actually fails. The old threshold only spoke up at the very
  last moment — too late to stop macOS from purging the caches that make
  re-transcription slow. It now explains why low space matters.
- The internal log rotates instead of growing without limit; it had reached
  700 MB.

## 0.45.2 — 2026-09-14

**Auto-stop happens sooner after a call ends**
- A recording now stops 20 seconds after the call app releases the
  microphone, rather than a full minute. Long enough to ride out a
  reconnect, short enough that the recording ends when the call does.

## 0.45.1 — 2026-09-14

**The screen-share watcher no longer flickers when a share ends**
- When a Teams presenter stopped sharing, the app kept re-finding the
  "Content sharing has ended" placeholder, capturing it, closing the
  session, and starting over every few seconds — the capture indicator
  blinking on and off the whole time. A window that showed the placeholder
  is now left alone for a minute, even as Teams tears it down and puts it
  back, so the flicker is gone.

## 0.45.0 — 2026-09-14

**Recordings end when the call does, and follow the call's microphone**
- Every recording — whether it started on its own or you pressed record — is
  now tied to the app whose call it is, and stops on its own when that app
  hangs up. Before, only auto-started recordings stopped by themselves; a
  recording you started by hand mid-call would run until you stopped it,
  which is how a meeting once kept recording half an hour past its end.
  Another app sitting on the microphone (Discord idling in a voice channel)
  no longer keeps a finished call's recording alive.
- Teams opens the built-in microphone first and switches to your real one a
  few seconds later. The recording now follows that switch instead of
  capturing the whole call through the laptop mic, with no gap where the
  microphone changes over.

## 0.44.0 — 2026-09-13

**Faster catch-up after back-to-back meetings**
- The high-accuracy re-transcription can now run while you're recording your
  next meeting, at low priority, so a run of back-to-back calls no longer
  leaves a queue to grind through afterwards. It starts a minute and a half
  in and steps aside for the rest of a recording if the live transcript
  starts to fall behind. On by default in Settings ▸ Audio.
- A meeting is no longer occasionally re-transcribed twice, and a
  re-transcription that gets interrupted now resumes where it left off
  rather than starting over.

## 0.43.0 — 2026-09-11

**Tick off carried-over tasks from the Meeting Prep card**
- The open items on the Prep card are now the live tasks themselves: click
  the circle to mark one done, or right-click for Done / Won't Do / Pending.
  A completed item stays on the card struck through so you can see what
  you've covered mid-call, and drops off at the next occurrence.
- Prep also stops resurfacing tasks you'd marked "won't do" — it had kept
  nagging about them every time the meeting came round.

## 0.42.0 — 2026-09-11

**Telling speaker bleed from your own voice**
- When someone on the far side comes through your speakers and into your
  microphone, re-transcription now recognises it by how quiet it is against
  your own voice, and either removes the echoed line or credits it to the
  right person instead of to you. Your own lines are untouched. Reversible,
  like the other speaker fixes.

## 0.41.0 — 2026-09-10

**Stop losing the far side of long meetings, and more**
- The far side of a meeting could go missing partway through: on busy
  recordings the audio fell behind as the live transcript grew and the
  backlog was thrown away when you stopped. A survey of past meetings found
  nearly half of the affected ones had lost a chunk of the remote voice.
  That path is rebuilt — the audio keeps up now, and whatever was buffered
  is written out before the recording closes.
- The transcript can be filtered to a single speaker — from a toolbar menu,
  by clicking a speaker's badge, or from an unidentified-voice chip.
- Invitees can be marked "did not attend": they stay listed but drop out of
  the AI summary, task assignment, voice matching and exported attendee
  lists.
- Custom vocabulary terms now carry a kind (person, company, project…) and a
  weight, which the word-correction pass uses to favour the names you care
  about and set aside the ones you rarely mention.

## 0.37.1 — 2026-09-09

**Keep the good transcript instead of a near-empty re-transcription**
- The context hint added in 0.37.0 turned out to make the high-accuracy
  model cut off almost immediately, returning a handful of lines for an
  hour-long meeting. It's switched off until it can be proven safe, and
  re-transcription now keeps the original transcript (and flags the run as
  failed) whenever a new pass comes back suspiciously short, rather than
  replacing good text with a near-empty result.

## 0.37.0 — 2026-09-08

**Fixing mis-heard words**
- Re-transcription now gives the high-accuracy model the meeting's title,
  attendees, custom vocabulary and prior topics as context, so names and
  jargon come through as themselves more often, and then runs a separate AI
  pass that repairs remaining mis-hearings against that same context.
- Lines the recogniser was unsure about are marked, and a corrected line
  keeps its original text on hover (under a sparkle icon) so you can always
  see what changed. Nothing runs on your existing meetings unless you ask,
  from the new "Fix Mis-hearings" button on the transcript.

## 0.36.0 — 2026-09-08

**Record from the call's microphone, and play back any line**
- Recordings now capture from the microphone the call app is actually using.
  Until now, if a call used your Yeti while the system default was the
  built-in mic, the recording caught the built-in one and your voice sounded
  distant. There's an off switch in Settings ▸ Audio.
- Every line in a completed meeting's transcript has a play button that
  plays the recorded audio behind it — the speaker's own track by default,
  or right-click to pick microphone, system audio, or both.
- Screenshots pulled into reports are matched to the conversation around the
  moment they were captured, so the figure that lands beside a point is more
  often the relevant one.

## 0.33.0 — 2026-09-03

**Moved to the Claude 5 models**
- The AI features now use the current Claude generation (Opus 5, Sonnet 5,
  Haiku 4.5) in place of the retired Claude 4 models; your model choice in
  Settings carries over. Cost estimates use current prices, and the system
  prompt is cached between calls to cut token cost.

## 0.32.5 — 2026-09-03

**A new speaker's first words no longer go to the previous speaker**
- The diarizer decides who said each turn knowing only the voices it has
  heard so far, so the first thing a new person says landed on whoever
  they sounded most like at the time. In a team sync, Paras's opening
  sentences were filed under Carlos; his own cluster only existed from
  his second turn on.
- Once a meeting has been fully heard, every turn is now re-checked
  against the final set of voices, and moves when it clearly matches
  another voice and clearly doesn't match its own. Short interjections
  and ambiguous turns stay where they were. This applies to
  re-transcription and to "Fix speakers in older meetings".

## 0.32.4 — 2026-09-03

**Fixing over-split speakers in older meetings**
- Settings ▸ Audio ▸ "Fix speakers in older meetings" now also handles
  meetings that show more voices than were on the call — a "Speaker 2"
  with almost nothing to say, or a stray anonymous "Speaker" beside the
  one real remote voice. It listens to the audio again and keeps the
  result only if it hears fewer voices; a meeting where the numbering
  was right is left exactly as it was. Words and timings never change,
  and it can be undone like before.
- That button had been disabled since it shipped: the scan counted the
  meetings needing repair but never kept the list. It works now.

## 0.32.3 — 2026-09-02

**A two-person call no longer shows three voices**
- The diarizer was turning one-word interjections into extra people. A
  "Yeah." or "Okay." is too little audio for a stable voice signature, so
  it landed far from the speaker who said it, seeded a new cluster, and
  then collected the rest of their backchannel — in a 25-minute 1:1 that
  produced a "Speaker 2" made of nothing but "Yeah" and "Absolutely".
  Interjections the diarizer skipped entirely were left as a third,
  anonymous "Speaker".
- A voice now needs twenty seconds of speech, not three, before it counts
  as a participant. And when only one remote voice remains, speech the
  diarizer missed goes to that voice, since there is nobody else it could
  be. With several voices it still stays unlabelled rather than guessing.
- Re-transcribe an affected meeting (Reanalyze menu) to relabel it.

## 0.32.2 — 2026-08-28

**The app no longer freezes while it tidies up**
- Three jobs ran on the thread that draws the window. The daily backup
  copied the whole database inline at launch, with nothing on screen to
  say why — so the first launch of each day simply stopped responding for
  as long as the copy took. Startup maintenance did the same while
  displaying a message saying it was running, which is worse: it looked
  like the app was working when it couldn't be used. And opening
  Developer settings measured every recording on disk before drawing
  anything.
- All three now run out of the way. The status bar names what's happening
  and how far along it is — "Startup maintenance — trimming the usage
  log", with a progress bar — instead of one unchanging sentence, so a
  job that's working looks different from one that's stuck.

## 0.32.1 — 2026-08-28

**Housekeeping after the speaker release**
- Checking whether a meeting still had audio was creating an empty
  folder for every meeting that didn't. The nightly cleanup then
  reported clearing hundreds of recordings while freeing nothing at all,
  because it was only removing folders the check had just made.
- The transcript log recorded a line every time a chunk of audio took
  the slower of two decoders — thousands a day, drowning everything
  else. It's a single total per meeting now. Nothing was being lost:
  measured against every recording on disk, the fallback recovers the
  audio in full.

## 0.32.0 — 2026-08-27

**Transcripts tell speakers apart again**
- Every meeting is re-transcribed after recording for accuracy, and that
  step was labelling lines by which microphone they came from — yours, or
  everyone else's. So no matter how many people were in the call, all of
  them appeared as a single "Speaker". It affected 359 of 429 meetings,
  175 of which had three or more attendees.
- Re-transcription now listens for who is speaking as well as what is
  said, and attributes each line to the voice that holds most of it. A
  stretch that can't be told apart still reads "Speaker" — an
  unattributed line is honest, a wrongly attributed one isn't.
- Very brief fragments — a cough, a crossfade — no longer become
  speakers of their own, which used to make a two-person call look like
  a panel.

**Repairing older transcripts**
- Settings → Audio → "Identify speakers in older meetings" listens to the
  audio again and separates the voices in transcripts recorded before
  this worked. The words and timings don't change, only who each line is
  attributed to — and because it doesn't re-transcribe, it's far quicker
  than re-processing.
- It leaves alone any meeting where you've already named a speaker, so it
  can't overwrite your own work. Meetings whose audio has passed the
  retention window can't be repaired.
- It's reversible. The previous label is kept, so "Undo speaker
  separation" puts every transcript back exactly as it was — and because
  a repaired transcript no longer looks unattributed, undoing is also
  what makes it eligible to be repaired again later.
- Search snippets are re-indexed automatically afterwards, so Ask quotes
  the new attribution rather than the old one.
- Speakers are numbered per meeting: "Speaker 1" in one meeting isn't the
  same person as in another. Recognising a voice across meetings comes
  next.

## 0.31.0 — 2026-08-26

**Ask holds a conversation**
- Ask answered one question and forgot it. It now keeps threads: ask a
  follow-up and it continues where it left off, with a conversation list
  on the left and the whole exchange in the middle.
- A follow-up that leans on what came before — "what did she say about
  that?" — is rewritten into a standalone query before the search runs,
  because the search is keyword-sensitive and the nouns live in the
  earlier turns. When that happens, the rewritten query is shown under
  your question.
- Matched snippets moved to the right-hand panel, where transcripts sit
  everywhere else in the app. They are numbered to match the citations in
  the answers: tap `[3]` and the panel scrolls to snippet 3; click the
  snippet and it opens the meeting at that moment. Filter to just the
  ones an answer actually cited, or narrow to the sources behind a single
  answer.
- Citation numbers are stable for the life of a thread, so a snippet
  found in the first question can still be cited in the tenth answer —
  and evidence an earlier answer cited is carried into later questions
  rather than being lost when the search moves on.
- Your previous Ask history is converted into single-question
  conversations, so nothing is lost.

**A setup guide for search**
- Help → Setting Up Ask explains the methods and the trade-off between
  them, what AWS profiles work and which don't, inference profiles, what
  rebuilding costs, and every error message you can actually hit — each
  one named, with what causes it and what to do. It's linked from the Ask
  settings pane, from Ask's empty state, and from any failure message,
  because those are the moments you'd want it.

**Search can now use a real embedding model**
- Settings → Ask has a Method picker. On-device stays the default; the new
  option is Amazon Titan Text Embeddings V2, running over Bedrock on the
  AWS credentials the app already uses for analysis. Apple's on-device
  embedding averages word vectors, so a question that paraphrases what
  was said — "couldn't process due to costs" against "there's no way we
  can turn this on" — has little to match on. A real sentence encoder
  does.
- Meeting text stays inside the same AWS account that already runs the
  analysis. A dedicated embedding vendor scored higher in benchmarks and
  its free tier would have covered this index outright, but it would have
  meant sending transcripts to a third party, so it is deliberately not
  offered.
- Added Cohere Embed English v3 as a second Bedrock option, and it is the
  one to pick for a large library. Titan takes a single text per request —
  the API rejects an array outright — so indexing this many chunks means
  tens of thousands of round trips, which is what drew thousands of
  throttle responses on the first attempt. Cohere takes 96 per request:
  the same work in a few hundred calls. It also distinguishes stored text
  from search queries, which Titan does not.
- Throttled requests are retried with backoff instead of being dropped,
  and the number of parallel requests now adapts — halving when the
  account throttles, widening again after a clean run — rather than being
  a fixed guess.
- Search-index coverage is counted per record rather than per meeting. A
  meeting that lost part of itself to a throttled request used to count
  as fully indexed, so nothing ever repaired it; re-indexing now embeds
  only what's missing.
- The AWS profile list now only offers profiles the app can actually
  authenticate as — SSO and access-key ones. Profiles that assume a role
  or shell out to `credential_process` were listed and then failed with
  "profile not found" on the first request, which read as a bug rather
  than a property of the profile; they're now named as unselectable with
  the reason. Profiles that live only in `~/.aws/credentials` are offered
  for the first time — they always worked, they were just never listed.
- The embedding account is chosen separately from the analysis account.
  A role scoped to the Anthropic models can't invoke Titan at all, and
  the practical answer is usually a second AWS account rather than a
  policy change — so Titan gets its own profile and region, defaulting
  to whatever Settings → AI uses. A "Test connection" button embeds one
  short string and names the account it used, so a permissions problem
  turns up before a full rebuild rather than during one.
- Switching methods empties the search until the index is rebuilt —
  vectors from different models can't be compared. The picker now says so
  at the moment you switch, shows how much of the index the selected
  method has actually produced, and offers to rebuild on the spot.
- Rebuilding used to run one item at a time, which for an index this size
  meant the better part of an hour over a network. It now runs several at
  once, and embedding tokens are recorded in the AI usage ledger.

**A person's name now filters the search instead of skewing it**
- Asking "what did Stephen Smith say about X" used to return the
  passages where somebody *said* Stephen's name, not the ones where he
  discussed X — his name is a rare word, so it dominated the match, and
  speakers are labelled "Speaker 3" rather than by name, so it carried no
  attribution signal at all.
- A name recognised from your contacts now narrows the search to
  material connected to them — the meetings they attended *and*
  anywhere they are named — and is removed from the query text so the
  rest of the question drives the ranking. Both halves matter: people
  get quoted in rooms they were never in, and that relayed remark is
  often the answer. The narrowing is shown under your question.
- Full names always count. A bare first or last name counts only
  alongside an attribution cue ("what did Erin *say*", "Erin's
  *concerns*"), so "can you mark that as done" doesn't quietly restrict
  the search to a colleague named Mark. If the name matches nobody, or
  matches somebody with no meetings, the question is searched exactly as
  asked.

## 0.30.1 — 2026-08-20

**Open questions lead the report, and look like a callout**
- They used the same heading treatment as the summary, so they read as one
  more of its sections. They now sit above the summary in a bordered
  callout with its own label — what is still unresolved is what a reader
  most needs first. The contents list follows the new order.

## 0.30.0 — 2026-08-20

**Copying a summary now pastes properly into Teams**
- Copy put plain text on the clipboard, so a summary pasted into Teams
  arrived as a wall of lines where "1." was just a digit and "•" just a
  bullet character — no headings, no list, no emphasis. Copy now carries a
  formatted version alongside the plain one, so Teams, Slack, Outlook and
  Notes render numbered bold headings and real bullet lists. Anywhere that
  only takes plain text still gets the same readable text as before.
- The per-section copy button does the same for a single section.

## 0.29.3 — 2026-08-17

**Cancelled meetings no longer appear**
- A called-off meeting still showed up in "Which meeting are you
  recording?". Cancelled events are now dropped from both calendar
  sources, which also stops them being auto-linked to a recording or
  used for meeting prep.
- Detection covers both ways a cancellation arrives: the event's own
  status, and the "Canceled: …" title Exchange and Outlook substitute
  when they deliver a cancellation without changing the status the app
  can read — which is the case that was getting through.

## 0.29.2 — 2026-08-17

**Screenshots now appear while you're recording**
- The shared-screen thumbnails only ever showed on a finished meeting's
  page. During a recording you got a text list of what the AI had seen
  and no pictures. The recording view now shows the same screenshot strip
  as the meeting details page, filling in as frames are captured. The
  text list remains for the gap between a share starting and its first
  frame landing.

## 0.29.1 — 2026-08-14

**Fixed: the beachball on launch**
- Meeting auto-detection polls Core Audio to see which apps hold the
  microphone, and it was doing that on the main thread. The first poll
  after launch makes Core Audio load its plug-ins and enumerate every
  audio device, which is slow enough to freeze the window — so the app
  beachballed on startup and stuttered every five seconds afterwards.
  The poll now runs off the main thread.

**The status bar says what launch is doing**
- Checking for an interrupted recording, checking interviews and checking
  screen-share frames now name themselves in the footer the way startup
  maintenance already did. Update checks appear there too — "Checking for
  updates…", then whether one was found.

## 0.29.0 — 2026-08-14

**Choose what goes into a report**
- Export PDF now opens a sheet listing the summary's sections with a
  checkbox each, so you can leave parts out. Everything starts ticked.
- Action items, open questions, shared screens and the full transcript are
  separate switches, and only appear when the meeting actually has them.
  The transcript stays off unless you ask for it — it adds many pages.
- The template and screenshot placement pickers moved into the same sheet,
  with the template's description shown under it.

## 0.28.4 — 2026-08-13

**Fixed: the release build failed to compile**
- A test set up its scratch directory in `setUpWithError`, which is a
  nonisolated override and so cannot touch a property of a main-actor
  test case. The local toolchain allowed it; the one CI builds with did
  not, so 0.28.3 never produced a release.

## 0.28.3 — 2026-08-12

**The masthead now reaches the top of the page**
- Trajector and Matthew Purdon reports opened with a white strip above the
  coloured header band. The band now starts at the paper's edge. Pages
  after the first keep their margins, and the templates whose header is
  plain text are unaffected.

## 0.28.2 — 2026-08-12

**Fixed: the header sat in the middle of the page instead of spanning it**
- Every template's masthead was inset by exactly one page margin, so it read
  as a floating rectangle rather than a band across the top. A negative
  margin cannot escape the page's own margin — the renderer clips it — so
  the side margins now come from the page body, which leaves the masthead
  room to reach both edges. Continuation pages keep their margins.

## 0.28.1 — 2026-08-12

**Fixed: contents entries were numbered twice, and brand colours vanished**
- The contents list showed "1. 1. AI-first workflow" — an ordered list
  drawing both its own number and the styled one.
- Every background colour was being dropped on export, because printing
  omits them by default. The Trajector report was printing white text on
  white paper where its navy header should be, and every tinted panel was
  invisible.
- The Matthew Purdon template now leads with a full-bleed cream masthead
  rather than trying to tint the whole sheet, which is not something the
  PDF renderer can do.

## 0.28.0 — 2026-08-12

**The report is a summary again, and screenshots carry the story**
- Only the few screenshots that make a point in the summary are printed,
  and they sit beside the point they make. The rest are not printed at all
  — they made the report long without making it clearer, and everything
  captured is still in the app.
- Captions now say what the screenshot shows *and* what it establishes for
  that part of the summary, so a picture explains why it is on the page
  rather than restating what you can see.
- Screenshots are set inline with the summary by default. Collecting them
  at the end, cross-linked, is still available in the Export PDF menu for
  when the prose should read uninterrupted.
- Without AI configured nothing can be tied to a section, so a report keeps
  at most three screenshots spread across the meeting rather than all of
  them.

## 0.27.2 — 2026-08-12

**Fixed: captions described the meeting instead of the screenshot**
- A screenshot of a document being reviewed was captioned "Zoom call in
  progress during early discussion of the design workflow" — text taken
  from the key moment, which describes what was happening in the meeting,
  not what is in the picture. Captions now come from the screenshot's own
  description, so they name the tool, the screen and the values on it.
- The AI captioner was also only seeing the first 300 characters of each
  screenshot's description. The specifics are spread through the whole
  paragraph, so it was left describing the application window rather than
  the contents. It now sees enough to be specific, and is told outright
  that the call, the video tiles and the toolbar are chrome — caption what
  is inside them.

## 0.27.1 — 2026-08-12

**Fixed: exports were named after the AI's title, not the meeting's**
- The report title and filename used the AI-generated title in preference to
  the meeting's actual name. For a meeting linked to a calendar event that
  meant exporting under a name the app never shows, and if you had renamed a
  meeting yourself it ignored the rename entirely. Exports are now titled
  whatever the meeting is called at the moment you export it.

## 0.27.0 — 2026-08-12

**Every screenshot now says what it is and why it's there**
- Each figure gets a short caption naming what you're looking at and, where
  it relates to something the summary discusses, naming that too. Previously
  only the handful of screenshots tied to a summary section got a written
  caption; the rest carried either a bare timestamp label or the entire
  100–250 word description the vision pass had written, printed raw under
  the picture.
- The same pass that decides which screenshots belong beside which section
  now captions all of them, so this costs nothing extra.
- Without AI configured, captions fall back to the first sentence of the
  description, clipped at a word boundary, rather than the whole paragraph.

## 0.26.2 — 2026-08-12

**Fixed: improved screenshot picking didn't reach meetings you'd already exported**
- The figure-anchoring result is cached per meeting, and the only thing that
  expired it was re-running the analysis. So a meeting exported before
  today's improvements would have kept its old choices forever. Worse, the
  cached anchors named screenshots the new selection no longer picks, which
  would have quietly produced a report with no links at all.
- The cache now expires when the anchoring logic itself changes, so
  improvements land on the next export with nothing to re-run.

## 0.26.1 — 2026-08-12

**Better screenshots, and you choose where they go**
- Screenshot selection now favours actual content over the video call. It
  weighs what the frame was identified as — a slide, document, diagram,
  code, dashboard — and how much text is on it, so a gallery of faces
  loses to a slide. The AI is told the same thing explicitly: never anchor
  a frame showing only participant tiles or a speaker's camera.
- Key moments now pick the best frame *near* the moment rather than the
  nearest one, since the closest frame in time is often a cut to whoever
  was speaking.
- The Export PDF menu now lets you choose between screenshots collected at
  the end (cross-linked to the summary) and set inline with the summary.
- Sections no longer start on their own page — on real reports it left
  pages of white space and a lot of scrolling. The contents list stays.

## 0.26.0 — 2026-08-12

**Contents page, and a page per section**
- Reports now open with a linked table of contents, and each section of the
  summary starts on its own page. Contents entries are clickable in the
  exported PDF. Plain stays plain — it has neither.

**Fixed: the screenshot cross-links never appeared**
- The links between a screenshot and the part of the summary it supports
  only worked when screenshots were collected at the end, which only the
  Report template did. Every template now collects them at the end, which
  is what makes the links exist: a screenshot set inside its own section
  has nothing to link to, and the leftovers at the back had nothing to
  link back to.

## 0.25.3 — 2026-08-12

**Exports no longer overwrite each other**
- The suggested filename now carries a two-letter tag for the template it
  was made with — "Braintrust — 2026-08-12 (TJ).pdf" — so you can export
  one meeting under every theme into the same folder and compare them,
  instead of each export replacing the last. The tag is shown beside each
  template in the picker.

## 0.25.2 — 2026-08-12

**Jump between a screenshot and the part of the summary it belongs to**
- Screenshots printed in the appendix now carry a link back to the section
  they evidence, and that section links forward to them. Both work as real
  clickable links in the exported PDF, so you can read a point, jump to the
  picture, and come straight back.
- The Report template now collects every screenshot at the end and refers
  to them from the text, the way a formal report does. The other templates
  keep setting them beside the prose.

**Easier-to-read bullets**
- Summary points used an em dash as their marker, which was hard to pick
  out at a glance. Each template now uses a mark you can actually see.

## 0.25.1 — 2026-08-12

**Five report templates, and a picker**
- Export PDF is now a split button: click exports with your last-used
  template, the arrow picks a different one. Plain, Report (formal and
  numbered), Trajector, Matthew Purdon, and PurdonMoi.

**Fixed: reports exported with no screenshots at all**
- A shared screen only made it into a report if its AI session recap had
  also been generated. If that pass never ran, every screenshot from that
  share was silently dropped. Screenshots now stand on their own, and a
  share with no recap contributes a spread across its length instead.
- If a report still comes out with no figures, the activity log now says
  which reason it was.

## 0.25.0 — 2026-08-12

**Screenshots land beside the part of the summary they prove**
- Exporting a report now works out which captured screenshots are direct
  evidence for which section of the summary, and prints them there rather
  than in a lump at the end. A screenshot from roughly the same moment
  doesn't qualify — it has to actually show the thing being discussed.
- Most screenshots don't earn a place, and that's the intended outcome.
  Whatever no section claims still appears in the "Shared screens"
  appendix, so nothing you captured is thrown away.
- It costs one small text-only AI call per meeting — no images are
  uploaded, since the screenshots were already described during the
  recording. The result is cached, so switching templates or exporting
  the same meeting again is free. Re-running the analysis recomputes it.
- Shows up in AI Usage under a new "Reports" group.
- If AI isn't configured, or the call fails, the report still exports with
  its figures in the appendix.

## 0.24.3 — 2026-08-12

**Export a meeting as a PDF report**
- Meeting Intelligence has an "Export PDF" button. It turns the summary,
  action items, open questions and shared screens into a proper paginated
  document you can send to someone who doesn't run Grey Eminence — real
  pages, selectable text, and screenshots embedded in the file rather than
  linked to it.
- Screenshots are chosen rather than dumped: each share session contributes
  the frames tied to the key moments the analysis already identified, and a
  figure never gets separated from its caption across a page break.
- One "Plain" template for now. Branded templates, a template picker, and
  chatting at a template to restyle it are next.

## 0.24.1 — 2026-08-12

**Fixed: Zoom's popped-out screen share was missing from the window picker**
- Zoom pins its meeting windows above the normal window level, and the
  window list quietly skipped anything up there. The main Zoom window
  showed up, the popped-out shared content never did — the one window
  you actually wanted to capture. Elevated windows are now listed.
- Zoom also had no auto-detection rules at all, so its windows were only
  ever manually selectable. A popped-out or fullscreened share is now
  detected automatically, while the meeting window itself stays
  picker-only: when nobody is sharing it is a wall of faces, and
  screenshotting that would spend your frame budget on video thumbnails.
- Every window considered for capture is now logged with its window level
  in the activity log, so a share that goes undetected can be told apart
  from one that was never offered.

## 0.24.0 — 2026-08-07

**Discord calls**
- Grey Eminence now recognizes Discord alongside Teams, Zoom, and the rest.
  Discord is different: it holds your microphone for as long as you're
  connected to a voice channel, including sitting in one alone, so
  auto-recording it would capture a lot of nothing. It asks instead —
  once per call, from the menu bar or a bar at the bottom of the window,
  so you can answer without leaving the call.
- Streams get captured like any other shared screen, as long as they're
  popped out or fullscreened. The main Discord window stays available in
  the window picker but is never captured automatically, since it would
  frame the channel list and chat rather than the stream.
- Meetings now record which app they came from, shown on the meeting row.

**Fixed: recordings that captured everyone except you**
- When another app claimed the microphone a moment after recording
  started — which is exactly what happens on an auto-started call — the
  microphone could stop feeding the recording silently. The transcript
  came back with the far end only. Capture now notices and restarts
  itself, and tells you if it can't.

**A tidier transcript toolbar**
- The controls above a transcript were crowded into one row that
  compressed everything at once in a narrow panel. Selection actions now
  take over the bar only while you're selecting, and the developer tools
  have their own strip.

## 0.23.16 — 2026-08-03

**Fixed: a month of meetings appearing to be missing**
- The Meetings list sorted its month headings alphabetically instead of by
  date, so July sat below June and looked like it had vanished. Nothing was
  ever lost — the meetings were there the whole time, just filed under the
  wrong heading order. The same slip affected January and February, and any
  other pair of months whose names sort differently than the calendar does.
- Month sections now follow the calendar, newest first.

## 0.23.15 — 2026-07-30

**Fixed: meeting analysis producing no insights**
- 0.23.14 fixed the "data couldn't be read" error and revealed the next
  one: on long meetings the model was spending its entire output budget
  reasoning and never getting to the answer, so analysis failed with "No
  text content". That reasoning step is now switched off — it was doing
  nothing for these prompts, which ask for a fixed set of fields.
- When a response does come back empty, the error now says the model hit
  its output limit rather than just reporting nothing.

**Fixed: screen shares shown under the wrong meeting**
- Selecting a different meeting could leave the previous meeting's screen
  share on screen — its images, descriptions and frame count — whenever the
  two meetings happened to have the same number of frames. Nothing was
  mis-filed: the recordings were always stored against the right meeting,
  only the panel was slow to catch up. It now follows the selection.

**Re-open What's New whenever you like**
- Help → What's New in Grey Eminence brings the update highlights back
  after you've dismissed them.

## 0.23.14 — 2026-07-29

**Fixed: meeting analysis failing with "The data couldn't be read"**
- AI analysis stopped producing insights entirely, showing only the error
  "The data couldn't be read because it is missing." The Bedrock model
  behind the Sonnet profile now returns a reasoning block ahead of its
  answer, and the app rejected the whole response rather than reading past
  it. Analysis works again; screen-share frame analysis was unaffected.
- The raw AI response is now written to the activity log before it's
  parsed, so a future change in response shape leaves something to
  diagnose from instead of a bare error.

## 0.23.13 — 2026-07-24

**What's New after updates**
- A curated "What's New" sheet now appears once after the app updates to a
  version you haven't seen, highlighting the headline features with a "Try
  it" link straight into each one. Skipped several versions? You get the
  union of what you missed, capped to the headline set — the full history
  stays in this changelog. New installs are suppressed (you're onboarding,
  not catching up), and the sheet sequences behind first-run setup so the
  two never stack.
- Tasteful "NEW" badges mark new affordances in context (the recording
  side-panel's Prep tab, the screen-share capture chip) and clear the first
  time you use them — catching anything you dismissed on the sheet.

**Meeting Prep beside the transcript**
- While recording, the side panel now has a Transcript / Prep toggle. Flip
  to Prep to keep carried-over unresolved tasks, open questions, and prior
  topics in view during the meeting. The toggle only appears for recurring
  meetings that have prep to show; one-off meetings keep the plain
  transcript.

**Fixes & cleanup**
- Fixed a 100% CPU / beachball regression where the attendees row's
  `ViewThatFits` rebuilt every candidate's view tree on every layout pass.
  The roster arrangement is now chosen by headcount, not measurement.
- Deleting a meeting whose audio is shared with a split sibling no longer
  leaves that meeting's screen-frame JPEGs orphaned on disk.
- Removed two per-redraw costs read from view bodies (the dashboard's
  stalled-item count and the header's edited-segment count).

## 0.17.4 — 2026-05-26

**Re-processing robustness**
- AI response parsing now salvages prose-wrapped JSON by clipping to the
  outermost `{…}` pair before decoding, instead of failing with
  Foundation's opaque "data couldn't be read because it is in the wrong
  format". Granular reasons (empty response / top-level not an object /
  underlying decode error) now flow into the meeting's re-processing
  error.
- Failed re-processing pills now show an info icon with the underlying
  error message as a tooltip, so you can see why a job failed without
  digging through the activity log.

**Follow-up questions: blockers, not paraphrases**
- The analysis prompt now requires follow-ups to be questions about
  blockers, missing information, or dependencies for the listed action
  items — or genuine gaps the meeting didn't resolve. Restating an
  action item as a question (e.g. action: "Investigate X" + follow-up:
  "Why does X happen?") is explicitly forbidden. Empty array if there
  are no real blockers.

## 0.17.3 — 2026-05-21

**Add attendees while recording**
- The recording view now has an attendee strip below the toolbar showing
  the current meeting's attendees with a + button to add more via the
  same contact picker used elsewhere. Attendees can be added or removed
  mid-recording.
- Newly added attendees are pushed into the speaker-contact mapper
  immediately so their aliases participate in auto-matching diarized
  speakers for the rest of the session.

## 0.17.2 — 2026-05-20

**Transcript section tagging**
- Tagging a phase on a transcript segment now extends to the end of the
  transcript instead of stopping at the next existing boundary. Walking
  the transcript top-to-bottom and tagging at each phase transition just
  works — later tags overwrite earlier ones in their range, so stale
  boundaries can't strand themselves mid-transcript.
- "Clear Tag From Here Onward" → "Clear All Tags From Here Onward" and
  actually clears every following segment, not just the first run.

## 0.17.1 — 2026-05-20

**Tasks: Won't Do status**
- Tasks now have a "Won't Do" state separate from "Completed". Right-click
  any task → Mark as Won't Do. Strikes the row through (like completed
  but in secondary tone) and drops it out of Pending + Stalled. Restore
  from the Won't Do section's context menu.
- New bulk action in the Tasks options menu: "Mark Stalled as Won't Do
  (N)" with confirmation. Affects whichever tasks are currently visible
  under the Mine + Unassigned / All filter, so the scope matches what
  you see on screen.
- New "Show Won't Do" toggle in the same options menu, off by default
  so the dismissed pile doesn't clutter the list.
- SchemaV16 adds `ActionItem.dismissedAt`. Lightweight migration; existing
  items keep `nil` and stay Pending.

## 0.17.0 — 2026-05-19

**Recovery & safety**
- Re-processing jobs interrupted by a crash or restart are no longer
  auto-resumed on next launch — they're marked failed with an
  "interrupted — click Retry to resume" reason. Auto-resume of a
  misbehaving job had been creating crash loops.
- Interviews left stuck in `.recording` and recovered to `.scheduled`
  on launch now carry an `interruptedAt` timestamp (SchemaV15) and
  show an orange "Interrupted" badge on the list, so a recovered
  session is visually distinct from a never-started one.
- End Interview now asks for confirmation before flipping status to
  complete. The previous one-click destructive action had no undo.

**Score All Sections gating**
- Hidden when there's no transcript (status `.scheduled` or zero
  segments). Click used to error.

**Phase timer**
- Per-phase mute button next to the timer pill on the live phase
  header. The pill stays visible; the banner + sound are silenced
  for the current phase only. Resets on the next phase.
- Phase timer pill also surfaces inline on the active row in the
  Interviews list — glance at the list to see if the current phase
  is running long without opening the live view.

**Tagging the transcript**
- Tag Phase context menu now offers "Clear Tag From Here Onward"
  alongside the single-segment clear, so the cascading-clear is
  symmetric with the cascading-tag.
- ⌘1 / ⌘2 / ⌘3 … shortcuts inside the open menu select the matching
  phase. Faster than aiming with the mouse over a long phase list.

**Activity Log**
- Search field added; filters by message and detail-payload text in
  addition to the existing category + level pickers.

**Transient activity surface**
- Two new launch-time flashes: "N re-processing job(s) interrupted —
  open meeting to retry" and "Restored N interrupted interview(s) —
  click Start to resume" so silent recovery isn't silent anymore.

## 0.16.4 — 2026-05-19

**Crash fix (the actual one — sorry)**
- v0.16.1's resumable re-processing introduced a Swift exclusivity
  violation in `HighQualityTranscriber.transcribe(...)`. The
  checkpoint-emit closure captured local vars (`completedMic`,
  `accumulatedMic`, `segments`, ...) by reference, and those same vars
  were then passed `inout` to `runChunks`. When `runChunks` invoked
  the closure mid-loop, Swift's law of exclusivity tripped — two
  active accesses to the same storage — and aborted the process.
- Refactored to bundle all mutable progress into a single
  `TranscriptionProgress` struct passed once as `inout`. The
  checkpoint emission reads from the inout binding directly, no
  outer capture, no overlapping access.
- Any user with a Meeting stuck in `reProcessingState` from a prior
  session hit this on every launch, 4-9 seconds in, with no UI feedback
  — the queue auto-resumes orphaned jobs at startup, fires the
  buggy code path, dies before painting a window. v0.16.2's
  NLEmbedding lock and v0.16.3's eager Sparkle check were both
  misdiagnoses on my part; the actual race was never NLEmbedding.

## 0.16.3 — 2026-05-19

**Update reliability**
- Force a Sparkle background appcast fetch on every launch. The default
  schedule defers the first check by a few minutes and then waits 24 h
  between checks — long enough that a user who relaunches a buggy build
  several times in a row might never see the update prompt. Now the
  prompt fires the moment a fix is available, even if the previous
  check was minutes ago. Silent when there's nothing to install.

## 0.16.2 — 2026-05-19

**Crash fix**
- App could abort mid-flight when two embedding consumers ran at the
  same time — typically the post-recording indexer and the
  re-processing re-index, or Ask + re-index. Apple's
  `NLEmbedding.vector(for:)` shares a cached singleton internally and
  isn't thread-safe; concurrent calls trip Swift's exclusive-access
  check inside CoreNLP / BNNS and `abort()` the process. Serialized at
  the framework boundary with a process-wide lock.

## 0.16.1 — 2026-05-18

**Re-processing resumes after interruption**
- The high-accuracy re-transcription pass now checkpoints after every
  chunk. If a job is interrupted — a new recording starts (yield), the
  app is restarted, or the user cancels and re-enqueues — it picks up
  from the next un-done chunk instead of restarting from zero. Progress
  is persisted to a sidecar `reprocess-checkpoint.json` in the meeting's
  recording directory; gets cleaned up automatically on success, user
  cancel, or meeting deletion.

**Interview lifecycle / recovery**
- **End Interview** button on the scorecard toolbar. Previously the only
  End control lived in the live header — unreachable when status was
  stuck at `.recording` with no live recording. Routes through a new
  `markInterviewComplete(_:)` that handles both the live path and the
  zombie-row path.
- **Resume Interview** button replaces the misleading "In Progress"
  badge when status is `.recording` but the audio engine is idle (post
  app-restart or crash). Without it the live phase board was
  unreachable and there was no path forward.
- App-launch orphan cleanup reverts any Interview row stuck in
  `.recording` back to `.scheduled`, so the regular Start button comes
  back naturally.
- Resume reuses `interview.meeting` instead of creating a fresh one —
  prevents the original audio + segments from being orphaned and stops
  foreign transcripts from landing on the interview's now-empty meeting.

**Multi-phase rescore**
- "Score All Sections" now actually scores all phases. The old path
  hard-gated on `interview.rubric` (the legacy single-rubric field,
  typically nil for multi-phase interviews) and would only ever score
  one phase. Rewritten to iterate `interview.orderedPhases` and score
  each phase's sections against the segments tagged with that phase.

**UI regressions fixed**
- Rubrics / Templates / Candidates / Test tabs stay reachable during a
  live interview. The full tab picker was previously hidden the moment
  recording started, with the Interviews tab being the only one that
  swaps to the live layout.
- Settings sidebar (General, Audio, AI, Ask, Vocabulary, Organization,
  Interview, Obsidian, Developer) is now always visible. The nested
  NavigationSplitView was collapsing its inner sidebar in some layouts,
  hiding Developer behind a chevron toggle most users wouldn't think
  to click.

**Phase-alert sounds**
- Per-threshold sound pickers (First warning / Second warning /
  Overtime) in the Interview settings tab, with a preview button for
  each. Choose from the 14 macOS system sounds. Defaults unchanged
  (Tink / Hero / Funk).

## 0.16.0 — 2026-05-15

**Phase time-box alerts**
- Per-phase countdown pill in the live interview view — shows
  `MM:SS left` at the top of the active phase, tinted green → orange →
  red as you burn through the budget. Once the clock runs out, the pill
  flips to `+MM:SS over` and flashes red so it can't be missed while
  you're focused on the candidate.
- Threshold alerts fire at 5 min remaining, 1 min remaining, and at
  overtime. Each one shows an in-app banner at the top of the live view,
  plays a system sound (`Tink` / `Hero` / `Funk`), and writes an entry
  to the Activity Log. Phases without a `targetMinutes` budget (intro,
  ad-hoc discussion) stay silent — no pill, no alerts.
- New **Interview** tab in Settings: toggle each alert independently,
  customize the lead-time minutes (1–30 for the first warning, 1–10 for
  the second), and silence the sound entirely.

**Interview scheduling**
- The interview-creation modal now has a "Scheduled for" date+time picker
  in the footer next to the Schedule button — defaults to the top of the
  next hour. Backed by a new `Interview.scheduledAt` field (SchemaV14,
  lightweight additive migration).
- The Interview list now shows the planned slot (with a 📅 glyph) when
  one was picked; older / ad-hoc interviews keep showing their creation
  timestamp.

**Candidate brief**
- The brief panel is now collapsed by default everywhere it appears
  (live phase board, scorecard phase plan). The header still shows
  Copy and Export-PDF buttons even when collapsed — so you can hand the
  prompt to the candidate mid-interview without having to expand and
  scroll past it first.

**Roles UI wording**
- Department / Team pickers say "All" / "All Teams" instead of "None" for
  the nil option — matches what the value actually means (the role isn't
  scoped to a specific department / team). The Roles browser's group
  headers follow suit: "All Departments" / "All Teams".

## 0.15.1 — 2026-05-13

**Rubric editor**
- Section-weight dividers are draggable again. The handles were rendered
  with `.position`, which silently makes a view claim its parent's full
  size — every handle was secretly sized to the whole bar, fighting for
  hit-tests, and the Form's ScrollView was eating the first drag event
  anyway. Switched to `.offset`, gave the hit area a non-transparent
  fill (clear views aren't reliably hit-testable on macOS), and bumped
  to `.highPriorityGesture` so the Form can't intercept.

## 0.15.0 — 2026-05-12

**Organization settings — Roles**
- The Roles list is now a browsable hierarchy instead of a flat list:
  roles group under their Department, and within a department under their
  Team (with a "— no team —" group, and a "No department" group for
  unassigned roles). Each department is a collapsible section with a
  role-count badge.
- A filter field at the top searches role titles, levels, teams, and
  departments — matching groups auto-expand. "Expand all" / "Collapse
  all" for bulk control.
- Click a role to expand an inline detail card: change its
  department / team / level / custom title in place, and see which
  rubrics (with their strictness) and templates are linked to it. Delete
  is in there too. Newly-added roles auto-expand and select so you land
  right on them.

## 0.14.0 — 2026-05-11

**Interview scorecard**
- Overall assessment now sits at the top of the scorecard — it's the
  headline, so it leads.
- Copy buttons on the assessment, strengths, weaknesses, and red-flags
  sections (and the text is selectable). One click to drop the AI's
  write-up into your notes / ATS / email.
- "Scored …" indicator in the scorecard header shows when the AI last
  ran (relative, with the exact timestamp on hover).
- Impressions are editable from the scorecard — tap a dot on the "You"
  row to set a trait you forgot to rate during the interview.

**Interview scoring**
- AI section scoring at interview end actually produces grades now. The
  end-of-interview pass was falling through to the live analyzer's
  intro/conclusion branch, which returns an empty score set — so a short
  interview (or one where the live loop never got a turn) finished with
  every AI grade blank. The final pass now scores every section directly
  from the transcript regardless of what the live loop accumulated.
- Sections that weren't covered are graded **F**, not left blank. A phase
  that was skipped or never reached, or a section the transcript never
  touched, now shows an F with a rationale ("This phase was not conducted
  …" / "Not discussed …") instead of an empty "—". An interviewer grade
  always wins; this only fills in genuinely ungraded sections.
- "Score All Sections" is more robust to the model echoing back a wrong
  `section_id` — the single-section pass now attributes the result to the
  section it asked about instead of dropping it on the floor.
- Phases that were planned but never started no longer get scored against
  the whole transcript — they're marked incomplete instead.

## 0.12.0 — 2026-05-11

**Recording**
- Mic-silence auto-pause no longer fires while you're just listening to a
  meeting. It used to watch only the microphone, so a quiet stretch where
  the meeting audio was playing but you weren't talking would pause *both*
  streams and lose the meeting capture. It now also requires the system
  audio to have been silent — a real device fault (mic permission revoked,
  hardware mute, input volume at zero, another app holding the mic) still
  pauses and notifies; "you're listening" does not.

**Changelog viewer**
- Rebuilt as a two-pane browser. The left rail lists every release, newest
  first, with an unread dot on versions you haven't read yet and an "N new"
  badge in the header. The right pane shows the selected release's notes on
  their own — no more scrolling through one giant blob to find what changed.
- Read tracking: scroll to the bottom of a release's notes and it's marked
  read. Short releases that fit without scrolling mark themselves read.
  There's a "Mark all read" shortcut in the rail header if you want it.

## 0.11.0 — 2026-05-08

**Interview — live phase board**
- The live phase view now shows *every* rubric section of the active phase
  at once, as compact cards (it used to surface one section at a time). The
  candidate brief sits once at the top and collapses; AI-vs-interviewer
  grade disagreement is flagged; each criterion expands inline to show its
  evidence quotes, and tapping a quote jumps the transcript.

**Interview — notes panel**
- Rebuilt around the active phase. A phase banner sits up top; the composer
  is a multi-line field, auto-focused when you switch to the Notes tab.
  Keyboard-first sentiment: `↩` neutral, `⌘↩` "wow", `⇧↩` red-flag, `⇥`
  toggles "next note is a sub-note". Past phases collapse below a divider;
  the Notes tab badge counts notes for the active phase.

**Recording**
- Vocabulary booster actually works now. The per-term boost slider was
  stored but never read by the rescorer; it's now used as the term's
  context-biasing weight, and the string-similarity floor relaxes for
  high-boost terms so near-homophones (e.g. "Erin" ↔ "Aaron") can win.
- The elapsed-time timer runs in `.common` run-loop mode so it keeps
  ticking while a SwiftUI menu is open — opening a phase-icon dropdown
  used to freeze the timer and look like a recording pause.

**Internal**
- Shared `CriterionStatus` icon/colour styling; rubric-section and
  criterion-evaluation lookups moved onto the view model.

## 0.10.0 — 2026-05-07

**Interview templates (V9)**
- New `InterviewTemplate` concept: a reusable, named, role-scoped plan
  that composes rubrics into the loop you actually run. Distinct from
  rubrics (which define *what* to evaluate). Templates live under a new
  Templates hub tab.
- New interview creation modal launched from the Interviews tab (+
  button or ⌘N). Two-pane layout: template rail on the left (Recent /
  Templates / Role-linked rubrics palette), editable phase pane on the
  right. Drag a rubric from the rail onto the phases; click a template
  to adopt its phases as the spine, then add/remove/reorder freely.
- "New Interview" tab removed — creation lives in the modal.
- Default templates seeded on first run: Standard Interview, Backend
  Loop, Frontend Loop. Rubric refs resolve via fuzzy name match against
  the user's existing rubrics.
- Scorecard header shows "scheduled from template X" when applicable.
- Per-phase target minutes (soft time-box) are part of the template and
  carry through into scheduled phases.

**Interview workflow**
- Per-phase scorecard. Each phase (Intro / System Design / etc.) gets its
  own card with a composite grade and its rubric sections nested inside.
- Dual AI + human impressions. `InterviewImpression.aiValue` is a separate
  field; the AI no longer clobbers the interviewer's manual rating. The
  live strip and scorecard render solid dots for "You" and hollow for "AI".
- Phase-tagged notes. Each note inherits the active phase; the live notes
  panel groups by phase header.
- Per-phase icon picker (`InterviewPhase.iconName`, curated catalog) so
  System Design / Coding / Take-home are glance-distinguishable.
- Two-stage interview start: "Ready to interview" schedules without
  recording; "Start Interview" on the scorecard begins capture.
- Candidate brief at the rubric (phase) level, with a markdown editor
  (formatting controls + live preview), plus Copy and PDF export.
- Resume summarization + DnD-style character sheet driven by AI;
  resume↔interview contradictions surface as red flags during scoring.
- Many-to-many Rubric ↔ Role with per-link strictness metadata.
- Test tab rescores past interviews against any rubric (was meeting-based).

**Recording**
- Mic-silence auto-pause no longer trips spuriously across 30s windows —
  the check uses the just-computed window average and requires at least
  one buffer. (Further hardened in 0.12.0.)
- Configurable audio retention: auto-deletes audio files for completed
  meetings older than the configured threshold; transcripts always stay.

**Settings / misc**
- Developer Settings: database size reads the actual ModelContainer config
  URL instead of guessing; schema version is read live.
- Help menu surfaces README, CONTRIBUTING, CHANGELOG, and the MIT LICENSE
  inside the app.
- Schema migrations through V8: rubric brief moved from section to rubric;
  AI impression value; per-note phase; per-phase icon. All lightweight.

## 0.9.x

- Stable mic + system audio capture and on-device transcription.
- Activity Log surfaced in the sidebar; idempotent seeders.
- Sparkle auto-update wired with sandbox-friendly entitlements.
- Obsidian vault export.
- Initial interview / rubric / candidate flow.

## Earlier

Pre-0.9 work covered the core foundations: SwiftData store + versioned
schemas, FluidAudio diarization, WhisperKit transcription, Claude API
client and prompt scaffolding, NavigationSplitView shell with inspector
panel.
