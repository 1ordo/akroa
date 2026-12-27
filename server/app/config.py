# SPDX-License-Identifier: LicenseRef-Akroa
"""Settings, all from the environment. Nothing here is read from a request."""
from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

MIN_TOKEN_LENGTH = 24


class ConfigError(Exception):
    pass


@dataclass(frozen=True)
class Settings:
    data_dir: Path
    # One token for the apps and the web page, another, read-only, for the MCP.
    app_token: str
    mcp_token: str
    # Speech: POST {speech_url}/asr
    speech_url: str = ""
    speech_model: str = ""
    # Points: any OpenAI-compatible server, {points_url}/chat/completions
    points_url: str = ""
    points_model: str = ""
    points_api_key: str = ""
    # Empty means nothing is ever posted.
    slack_webhook_url: str = ""
    # The address your devices use, shown in the pairing code.
    public_url: str = ""
    audio_days: int = 14
    backup_days: int = 7
    max_track_bytes: int = 2 * 1024**3
    max_body_bytes: int = 1024**2  # every request except a track's sound
    max_attempts: int = 5
    # "off": a Private recording is stored and not processed until its owner
    # asks. "full": it gets a transcript and points for the owner's eyes only.
    private_processing: str = "off"
    # Before a Work recording is processed, its opening is checked: work or personal.
    personal_check: bool = True
    opening_seconds: int = 90
    # Voices. "on": a voice the owner chose to remember is looked for in Work
    # recordings. "off": no voice is ever measured or matched.
    voices: bool = True
    # A match at or above the name score names the speaker. From the ask
    # score up it is a guess the owner confirms. The lead is how far the
    # best person must be ahead of the second. The defaults were measured
    # with the speech service's own set of public voices: a remembered voice
    # scored 5.4 at the lowest, and 5 of 2,070 pairs of different people
    # reached 5.0.
    voice_name_score: float = 5.0
    voice_ask_score: float = 3.0
    voice_lead: float = 1.0
    # "auto": on a call the microphone is split by speaker too, when the
    # speech service can do that well. "off": the microphone is one person.
    mic_split: str = "auto"
    # The languages the owner's meetings are held in, as codes ("ar", "en").
    # The speech service still hears the language of every piece by itself.
    # It uses this list for one thing: a short piece heard in a language
    # outside it is heard again in the main one, because a stray "okay"
    # written in another script is a mistake and not a guest. Empty: the
    # languages are taken from what most of the recording is in.
    languages: tuple[str, ...] = ()

    @property
    def db_path(self) -> Path:
        return self.data_dir / "db" / "akroa.sqlite"

    @property
    def audio_dir(self) -> Path:
        return self.data_dir / "audio"

    @property
    def backup_dir(self) -> Path:
        return self.data_dir / "backups"

    @property
    def offsite_file(self) -> Path:
        """The link to a bucket, when the owner made one. Beside the data and
        outside the database, so no backup carries the bucket's key."""
        return self.data_dir / "offsite.json"

    def validate(self) -> None:
        for name, token in (("AKROA_APP_TOKEN", self.app_token), ("AKROA_MCP_TOKEN", self.mcp_token)):
            if len(token) < MIN_TOKEN_LENGTH:
                raise ConfigError(f"{name} must be at least {MIN_TOKEN_LENGTH} characters")
        if self.app_token == self.mcp_token:
            raise ConfigError("AKROA_APP_TOKEN and AKROA_MCP_TOKEN must differ")
        if self.private_processing not in ("off", "full"):
            raise ConfigError("PRIVATE_PROCESSING must be off or full")
        if not 10 <= self.opening_seconds <= 600:
            raise ConfigError("OPENING_SECONDS must be between 10 and 600")
        if self.mic_split not in ("auto", "off"):
            raise ConfigError("MIC_SPLIT must be auto or off")
        if len(self.languages) > 8 or not all(2 <= len(x) <= 3 and x.isascii() and x.isalpha() for x in self.languages):
            raise ConfigError("LANGUAGES must be up to 8 language codes with commas between, like ar,en")
        if self.voice_ask_score > self.voice_name_score:
            raise ConfigError("VOICE_ASK_SCORE must not be above VOICE_NAME_SCORE")
        if self.voice_lead < 0:
            raise ConfigError("VOICE_LEAD must not be negative")


def _switch(name: str, value: str, default: bool) -> bool:
    value = value.strip().lower()
    if not value:
        return default
    if value in ("on", "true", "1", "yes"):
        return True
    if value in ("off", "false", "0", "no"):
        return False
    raise ConfigError(f"{name} must be on or off")


def _number(name: str, value: str, default: float) -> float:
    try:
        return float(value) if value.strip() else default
    except ValueError:
        raise ConfigError(f"{name} must be a number") from None


def from_env(env: dict[str, str] | None = None) -> Settings:
    e = os.environ if env is None else env
    settings = Settings(
        data_dir=Path(e.get("AKROA_DATA_DIR", "/data")),
        app_token=e.get("AKROA_APP_TOKEN", ""),
        mcp_token=e.get("AKROA_MCP_TOKEN", ""),
        speech_url=e.get("SPEECH_URL", "").rstrip("/"),
        speech_model=e.get("SPEECH_MODEL", ""),
        points_url=e.get("POINTS_URL", "").rstrip("/"),
        points_model=e.get("POINTS_MODEL", ""),
        points_api_key=e.get("POINTS_API_KEY", ""),
        slack_webhook_url=e.get("SLACK_WEBHOOK_URL", "").strip(),
        public_url=e.get("PUBLIC_URL", "").rstrip("/"),
        audio_days=int(e.get("AUDIO_DAYS", "14")),
        backup_days=int(e.get("BACKUP_DAYS", "7")),
        private_processing=e.get("PRIVATE_PROCESSING", "off").strip().lower() or "off",
        personal_check=_switch("PERSONAL_CHECK", e.get("PERSONAL_CHECK", ""), True),
        opening_seconds=int(e.get("OPENING_SECONDS", "90")),
        voices=_switch("VOICES", e.get("VOICES", ""), True),
        voice_name_score=_number("VOICE_NAME_SCORE", e.get("VOICE_NAME_SCORE", ""), 5.0),
        voice_ask_score=_number("VOICE_ASK_SCORE", e.get("VOICE_ASK_SCORE", ""), 3.0),
        voice_lead=_number("VOICE_LEAD", e.get("VOICE_LEAD", ""), 1.0),
        mic_split=e.get("MIC_SPLIT", "auto").strip().lower() or "auto",
        languages=tuple(x.strip().lower() for x in e.get("LANGUAGES", "").split(",") if x.strip()),
    )
    settings.validate()
    return settings
