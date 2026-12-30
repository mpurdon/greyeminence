from datetime import datetime, timezone

from sqlalchemy import event
from sqlmodel import Field, Session, SQLModel, create_engine

from .config import settings


def utcnow() -> datetime:
    return datetime.now(timezone.utc).replace(tzinfo=None)


def iso(dt: datetime | None) -> str | None:
    """SQLite drops tzinfo; everything is stored as naive UTC."""
    return dt.replace(tzinfo=timezone.utc).isoformat() if dt else None


class Meeting(SQLModel, table=True):
    id: int | None = Field(default=None, primary_key=True)
    title: str = ""
    # placeholder < summary < calendar < user: a title is only replaced by a better source
    title_source: str = "placeholder"
    source: str = "live"  # live | import
    # recording -> transcribing -> summarizing -> done   (or error)
    status: str = "recording"
    started_at: datetime = Field(default_factory=utcnow)
    ended_at: datetime | None = None
    duration_s: float = 0.0
    summary_json: str | None = None
    error: str | None = None
    app: str | None = None  # "Teams", "Zoom", … when the call app is known
    auto: bool = False  # started by the call watcher rather than by hand
    attendees_json: str | None = None  # from the Microsoft 365 calendar event


class Pref(SQLModel, table=True):
    """Settings changed from the UI (they override .env)."""

    key: str = Field(primary_key=True)
    value: str


def get_pref(key: str, default: str) -> str:
    with session() as s:
        p = s.get(Pref, key)
        return p.value if p else default


def set_pref(key: str, value: str) -> None:
    with session() as s:
        p = s.get(Pref, key) or Pref(key=key, value=value)
        p.value = value
        s.add(p)
        s.commit()


class Segment(SQLModel, table=True):
    id: int | None = Field(default=None, primary_key=True)
    meeting_id: int = Field(index=True, foreign_key="meeting.id")
    channel: str  # mic | system | file
    speaker: str
    start: float  # seconds from the start of the meeting
    end: float
    text: str


engine = create_engine(
    f"sqlite:///{settings.path(settings.db_path)}",
    connect_args={"check_same_thread": False},  # the transcription worker is a thread
)


@event.listens_for(engine, "connect")
def _sqlite_pragmas(conn, _record) -> None:
    cur = conn.cursor()
    cur.execute("PRAGMA journal_mode=WAL")
    cur.execute("PRAGMA foreign_keys=ON")
    cur.close()


def init_db() -> None:
    SQLModel.metadata.create_all(engine)
    # create_all never alters an existing table: add columns that came later.
    with engine.begin() as conn:
        for table in SQLModel.metadata.sorted_tables:
            have = {r[1] for r in conn.exec_driver_sql(f"PRAGMA table_info({table.name})")}
            for col in table.columns:
                if col.name not in have:
                    ddl = col.type.compile(dialect=engine.dialect)
                    conn.exec_driver_sql(f"ALTER TABLE {table.name} ADD COLUMN {col.name} {ddl}")


def session() -> Session:
    return Session(engine)
