"""Meeting summary, action items and Q&A over a transcript.

The prompt is a trimmed copy of the macOS app's meeting-analysis prompt
(GreyEminence/Services/AI/AIPromptTemplates.swift), so both produce the same shape.
"""

import json
from dataclasses import dataclass

from sqlmodel import select

from .config import settings
from .db import Meeting, Segment, get_pref, session
from .llm import get_client, parse_json

SYSTEM = """\
You are a meeting intelligence assistant. Your job is to analyze a meeting transcript \
and produce structured insights.

The transcript labels the person using this tool as "{me}". Other participants are \
"{them}" (everyone heard through the computer's audio). In an imported or in-room \
recording every line is "Speaker", the user included. Use real names when the \
conversation makes them clear.

You MUST respond with ONLY valid JSON matching this exact schema:

{{
  "title": "Short descriptive meeting title (5-8 words)",
  "summary": [
    {{
      "title": "Section title (2-5 words, sentence case, no period)",
      "points": [
        {{ "label": "Subject (1-4 words)", "detail": "1-3 sentence explanation of this point." }}
      ]
    }}
  ],
  "decisions": ["a decision the group actually made"],
  "action_items": [{{"text": "description of action", "assignee": "person or null", "source_quote": "verbatim phrase from the transcript"}}],
  "follow_ups": ["question that should be followed up on"],
  "topics": ["Theme Topic", "specific-tool", "ACRONYM"]
}}

Rules:
- "summary" is an array of 2-5 sections with 2-6 points each, one theme per section. \
Return [] if there is not enough substantive content. Never write filler or \
meta-observations about the meeting itself.
- Each point's "detail" is specific and concrete: what was discussed, decided or proposed.
- "decisions": only things actually agreed, not options that were floated. [] if none.
- "action_items" are for the tool user ("{me}"): tasks they committed to or were asked \
to take on, plus tasks nobody clearly owns. In a 1:1 meeting include the other \
person's commitments too, with their name as assignee. Set "assignee" to "{me}", a \
name, or null. Only concrete, deliberate commitments; 3-6 is typical for 30 minutes, \
more than 8 means you are over-extracting. "source_quote" is one verbatim sentence \
(5-25 words) from the transcript.
- "follow_ups" are blind spots: 2-5 sharp questions about things NOT discussed that \
matter to the meeting's purpose (risks, missing stakeholders, unexamined alternatives). \
Never restate an action item or summary point as a question. [] if nothing qualifies.
- "topics": broad themes plus every specific named tool, system, product, acronym or \
project mentioned, in canonical form, ordered by prominence.
"""

ASK_SYSTEM = """\
You answer questions about a meeting using its transcript. "{me}" is the person \
asking. Quote or cite timestamps [mm:ss] when useful. If the transcript does not \
contain the answer, say so plainly instead of guessing. Answer in concise markdown.\
"""


def _ts(sec: float) -> str:
    sec = int(sec)
    h, m, s = sec // 3600, sec % 3600 // 60, sec % 60
    return f"{h}:{m:02}:{s:02}" if h else f"{m:02}:{s:02}"


def transcript_text(meeting_id: int) -> str:
    """Consecutive segments from the same speaker are merged into one turn."""
    with session() as s:
        segs = s.exec(
            select(Segment).where(Segment.meeting_id == meeting_id).order_by(Segment.start)
        ).all()
    lines: list[str] = []
    cur_speaker, cur_start, cur_text = None, 0.0, []
    for g in segs:
        if g.speaker != cur_speaker and cur_text:
            lines.append(f"[{_ts(cur_start)}] {cur_speaker}: {' '.join(cur_text)}")
            cur_text = []
        if not cur_text:
            cur_speaker, cur_start = g.speaker, g.start
        cur_text.append(g.text)
    if cur_text:
        lines.append(f"[{_ts(cur_start)}] {cur_speaker}: {' '.join(cur_text)}")
    return "\n".join(lines)


@dataclass
class Summary:
    title: str | None
    json: str


def context_header(meeting_id: int) -> str:
    """Who "Me" is and who was invited, when the calendar told us."""
    lines = []
    me = get_pref("me_name", "")
    if me:
        lines.append(f'"{settings.me_label}" in the transcript is {me}.')
    with session() as s:
        m = s.get(Meeting, meeting_id)
    if m and m.attendees_json:
        people = [p.get("name") or p.get("email") for p in json.loads(m.attendees_json)]
        people = [p for p in people if p and p != me]
        if people:
            lines.append(
                "Invited (from the calendar; not everyone necessarily attended or spoke): "
                + ", ".join(people)
                + f'. Use these names when the conversation makes clear who a "{settings.them_label}" speaker is.'
            )
    if m and m.title_source in ("calendar", "user"):
        lines.append(f"Meeting title: {m.title}")
    return ("\n".join(lines) + "\n\n") if lines else ""


def summarize(meeting_id: int) -> Summary:
    text = transcript_text(meeting_id)
    if not text:
        raise ValueError("The transcript is empty")
    system = SYSTEM.format(me=settings.me_label, them=settings.them_label)
    raw = get_client().generate(system, f"{context_header(meeting_id)}TRANSCRIPT:\n{text}", json_mode=True)
    data = parse_json(raw)
    for key in ("summary", "decisions", "action_items", "follow_ups", "topics"):
        if not isinstance(data.get(key), list):
            data[key] = []
    title = data.get("title") if isinstance(data.get("title"), str) else None
    return Summary(title=title, json=json.dumps(data))


def ask(meeting_id: int, question: str) -> str:
    text = transcript_text(meeting_id)
    if not text:
        return "There is no transcript for this meeting yet."
    system = ASK_SYSTEM.format(me=settings.me_label)
    return get_client().generate(system, f"{context_header(meeting_id)}TRANSCRIPT:\n{text}\n\nQUESTION: {question}")
