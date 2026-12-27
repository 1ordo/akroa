# SPDX-License-Identifier: LicenseRef-Akroa
"""A local demo with made-up recordings, for looking at the web page.

    uv run python scripts/demo.py            # then open http://127.0.0.1:8791

Everything is generated: the sound is noise, the lines are written here, and
both models are stand-ins. Every state of a recording is there, also one the
opening check stopped as personal, one it could not tell, and a Private one
that was kept and not processed. Two made-up companies are there too, with
words that have a meaning and one meeting that covers both, so the Companies
and Words pages have something to show. Voices are there as well: three
made-up people have a remembered voice, and "Launch readiness" has one voice
named by it, one guess to confirm and one unknown speaker. A voice here is a
handful of made-up numbers, never sound.

Nothing leaves this machine and nothing is kept: the data folder is a
temporary one. The sign-in token is written to a file in that folder, and the
path is printed at start.
"""
from __future__ import annotations

import asyncio
import hashlib
import json
import os
import random
import re
import secrets
import sys
import tempfile
import uuid
from pathlib import Path

import httpx
import uvicorn

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app.config import Settings  # noqa: E402
from app.main import create_app  # noqa: E402
from app import companies, memory  # noqa: E402


def noise(frames: int, seed: int) -> bytes:
    """ADTS frames of random bytes: the right shape, no real sound."""
    rng = random.Random(seed)
    out = bytearray()
    for _ in range(frames):
        size = 7 + 20
        out += bytes([0xFF, 0xF1, 0x4C, 0x40 | (size >> 11), (size >> 3) & 0xFF, ((size & 7) << 5) | 0x1F, 0xFC])
        out += rng.randbytes(20)
    return bytes(out)


# Made up, like everything here. A point names one of them, or none.
QUILLON, LANTERN = "Quillon Labs", "Lantern Freight"

# Made-up voices. Each person is a direction of their own, and a number next
# to a name is how much a voice in a meeting sounds like them: .9 is plainly
# them, .4 is a maybe. Anybody else gets a direction nobody shares.
OMAR, LAYLA, ME = 0, 1, 2


def sounds_like(who: int | None, how_much: float = 1.0, stranger: int = 0) -> list[float]:
    v = [0.0] * 24
    if who is not None:
        v[who] = how_much
    v[4 + stranger % 20] = (1 - how_much ** 2) ** 0.5 if who is not None else 1.0
    return v

MEETINGS = [
    # Three voices on the far end: one a remembered voice names, one it only
    # half fits, one nobody knows.
    dict(title="Launch readiness", mode="work", start="2026-12-23T11:00:00+02:00", minutes=21, source="call", app="Zoom",
         voices={"app:S0": (OMAR, .9), "app:S1": (LAYLA, .4)},
         lines=[("app", "S0", "The Falcon price list is signed off, so billing can go live on the ninth."),
                ("mic", "me", "Good. Then the only open item is the Kestrel report for the first invoices."),
                ("app", "S1", "The Kestrel report is tested. I can switch it on for Quillon on Monday."),
                ("app", "S2", "From our side we need the invoice template two days before the launch."),
                ("mic", "me", "I will send the invoice template on Thursday.")],
         points=[("Falcon billing goes live on the ninth. The price list is signed off.", [1], QUILLON),
                 ("The Kestrel report is switched on for Quillon on Monday.", [3], QUILLON),
                 ("The invoice template is sent on Thursday, two days before the launch.", [4, 5], QUILLON)],
         memory={"facts": [
             {"kind": "date", "text": "Falcon billing goes live on the ninth", "line": 1, "person": None, "sensitive": "no"}],
             "people": [], "words": []}),
    dict(title="Catch-up with Omar", mode="work", start="2026-12-23T09:30:00+02:00", minutes=18, source="call", app="Google Meet",
         voices={"app:S0": (OMAR, .85)},
         lines=[("app", "S0", "Two things today: the Falcon launch date and the Lantern dock schedule."),
                ("mic", "me", "For Falcon, Quillon wants the launch on the ninth of February."),
                ("app", "S0", "Fine. I will confirm the ninth with their team by Wednesday."),
                ("app", "S0", "On the warehouse side, Lantern needs the dock schedule every Sunday night, not Monday."),
                ("mic", "me", "Okay, I will send the dock schedule on Sundays from this week."),
                ("app", "S0", "And somebody should order coffee for the office.")],
         points=[("Falcon launches on the ninth of February.", [2], QUILLON),
                 ("Omar confirms the date with the Quillon team by Wednesday.", [3], QUILLON),
                 ("The dock schedule goes to Lantern every Sunday night, starting this week.", [4, 5], LANTERN),
                 ("Coffee for the office needs ordering.", [6], None)],
         memory={"facts": [
             {"kind": "date", "text": "Falcon launches on the ninth of February", "line": 2, "person": None, "sensitive": "no"},
             {"kind": "decision", "text": "The dock schedule is sent every Sunday night", "line": 4, "person": None, "sensitive": "no"}],
             "people": [], "words": []}),
    dict(title="Falcon pricing with Sara", mode="work", start="2026-12-22T10:00:00+02:00", minutes=24, source="call", app="Zoom",
         lines=[("app", "S0", "صباح الخير يا جماعة، نبدأ بالـ pricing بتاع Falcon؟"),
                ("mic", "me", "آه، أنا شايف إننا نثبت السعر لحد آخر مارس وبعدين نراجع."),
                ("app", "S0", "تمام. أنا هبعت الـ deck يوم الخميس بعد ما أراجعه مع Omar."),
                ("app", "S1", "We also need the Kestrel numbers before we commit to a date."),
                ("mic", "me", "Okay, I will pull the Kestrel numbers tomorrow morning."),
                ("app", "S1", "وبالمناسبة، Sara هتبقى مسؤولة عن الـ launch من الشهر الجاي."),
                ("app", "S0", "معلش أنا هتأخر بكرة شوية، عندي ميعاد مع الدكتور.")],
         points=[("The Falcon price stays fixed until the end of March, then it is reviewed.", [2], QUILLON),
                 ("Sara sends the pricing deck on Thursday after checking it with Omar.", [3], QUILLON),
                 ("The Kestrel numbers are needed before a date is set. I pull them tomorrow.", [4, 5], QUILLON),
                 ("Sara owns the launch from next month.", [6], QUILLON)],
         memory={"facts": [
             {"kind": "decision", "text": "Falcon price is fixed until the end of March", "line": 2, "person": None, "sensitive": "no"},
             {"kind": "promise", "text": "Sara sends the pricing deck on Thursday", "line": 3, "person": "Sara", "sensitive": "no"},
             {"kind": "role", "text": "Sara owns the launch from next month", "line": 6, "person": "Sara", "sensitive": "no"},
             {"kind": "date", "text": "Sara is late tomorrow for a doctor visit", "line": 7, "person": "Sara", "sensitive": "no"},
             {"kind": "project", "text": "Kestrel numbers are needed before the Falcon date", "line": 4, "person": None, "sensitive": "unsure"}],
             "people": [{"name": "Sara", "role": "launch owner"}], "words": ["Falcon"]}),
    dict(title="Warehouse walk-through", mode="work", start="2026-12-22T14:30:00+02:00", minutes=11, source="room", app=None,
         lines=[("mic", "S0", "الرف التالت محتاج يتنقل ناحية الباب عشان التحميل."),
                ("mic", "S1", "ماشي، هننقله يوم السبت الصبح قبل ما العربيات تيجي."),
                ("mic", "S0", "And we count the stock in hall B again on the first of January.")],
         points=[("The third rack moves next to the door on Saturday morning.", [1, 2], LANTERN),
                 ("Stock in hall B is counted again on the first of January.", [3], LANTERN)],
         memory={"facts": [{"kind": "date", "text": "Stock count on the first of January", "line": 3, "person": None, "sensitive": "no"}],
                 "people": [], "words": []}),
    dict(title="Call with Mama", mode="private", start="2026-12-21T19:05:00+02:00", minutes=8, source="call", app="FaceTime",
         lines=[("app", "S0", "عامل إيه يا حبيبي؟ هتيجي يوم الجمعة؟"),
                ("mic", "me", "آه إن شاء الله، هاجي على الغدا.")],
         points=[("Lunch on Friday.", [2])], memory={"facts": [], "people": [], "words": []}),
    dict(title="Note to self", mode="private", start="2026-12-20T21:40:00+02:00", minutes=2, source="room", app=None,
         ask="transcribe",                              # the owner pressed "Transcribe for my eyes only"
         lines=[("mic", "S0", "Remember to renew the car licence before the tenth, and call the plumber.")],
         points=[("Renew the car licence before the tenth and call the plumber.", [1])],
         memory={"facts": [], "people": [], "words": []}),
    # Two Work recordings that the opening check stops. Nothing of them is kept
    # but the sound: they wait for an answer on the page.
    dict(title=None, mode="work", start="2026-12-22T18:20:00+02:00", minutes=14, source="call", app="FaceTime", gate="personal",
         lines=[("app", "S0", "يا عم وحشتني، هنتقابل إمتى؟"),
                ("mic", "me", "تعالى يوم الجمعة نتفرج على الماتش عندي.")],
         points=[], memory={"facts": [], "people": [], "words": []}),
    dict(title=None, mode="work", start="2026-12-22T12:15:00+02:00", minutes=1, source="room", app=None, gate="unsure",
         lines=[("mic", "S0", "Okay. One second. Is this on?")],
         points=[], memory={"facts": [], "people": [], "words": []}),
    dict(title=None, mode="work", start="2026-12-22T16:10:00+02:00", minutes=3, source="room", app=None, leave="receiving",
         lines=[], points=[], memory={"facts": [], "people": [], "words": []}),
    # The two meetings the owner remembered voices from. `remember` is what
    # the owner did on each page: named a voice and chose to remember it.
    dict(title="Budget review", mode="work", start="2026-12-18T15:00:00+02:00", minutes=32, source="call", app="Google Meet",
         first=True, voices={"app:S0": (OMAR, 1.0)},
         remember=[("app:S0", {"name": "Omar Farouk", "remember": True}), ("mic:me", {"me": True, "remember": True})],
         lines=[("app", "S0", "Lantern is four percent over on fuel, and Quillon is on budget."),
                ("mic", "me", "Then we move the fuel line up for the first quarter and leave the rest."),
                ("app", "S0", "Agreed. I will send the changed budget on Monday.")],
         points=[("Lantern is four percent over on fuel. Its fuel line goes up for the first quarter.", [1, 2], LANTERN),
                 ("Omar sends the changed budget on Monday.", [3], None)],
         memory={"facts": [], "people": [], "words": []}),
    dict(title="Launch planning", mode="work", start="2026-12-17T11:00:00+02:00", minutes=27, source="room", app=None,
         first=True, voices={"mic:S0": (LAYLA, 1.0), "mic:S1": (OMAR, .9)},
         remember=[("mic:S0", {"name": "Layla Haddad", "remember": True}), ("mic:S1", {"confirm": True})],
         lines=[("mic", "S0", "For the launch I need a test account from Quillon and a day with their support team."),
                ("mic", "S1", "The test account is paid from the launch budget, that is fine."),
                ("mic", "S0", "Then I book the support day for the second week of January.")],
         points=[("Quillon gives a test account, paid from the launch budget.", [1, 2], QUILLON),
                 ("The day with Quillon's support team is booked for the second week of January.", [3], QUILLON)],
         memory={"facts": [], "people": [], "words": []}),
]


def long_call() -> dict:
    """Half an hour on a call, made up line by line: long turns, one-word
    answers, Arabic with English terms in it, a stretch of chat in the middle
    and silence at the end. For looking at how a long meeting reads, and for
    trying cuts on something that has a part worth cutting."""
    topics = [
        ("The move to hall B", LANTERN, [
            ("app", "S0", "So the racks in hall B are up, all six rows, and the floor markings are done since Tuesday."),
            ("mic", "me", "Good. And the cold units?"),
            ("app", "S0", "Two of the three are running. The third one waits for a compressor, the supplier says Thursday."),
            ("mic", "me", "Thursday this week?"),
            ("app", "S0", "Yes."),
            ("mic", "S1", "طيب، يعني نقدر ننقل الـ pallets بتاعة الألبان يوم السبت لو الـ unit التالتة اشتغلت؟"),
            ("app", "S0", "لو اشتغلت يوم الخميس، أيوه. محتاجين يوم كامل test قبل ما نحط حاجة جواها."),
            ("mic", "S1", "تمام."),
            ("mic", "me", "Then we plan the dairy move for Saturday and keep Sunday as the spare day."),
            ("app", "S0", "Okay. I will tell the night shift today so they are not surprised."),
        ]),
        ("The dock schedule", LANTERN, [
            ("mic", "me", "Next thing, the dock schedule. Last week two trucks came to door four at the same time."),
            ("app", "S1", "That was my mistake, I copied the old sheet. The new one has door four only for the morning."),
            ("mic", "S1", "ممكن نخلي الـ dock schedule يتبعت للسواقين على الواتساب كل يوم الصبح؟"),
            ("app", "S1", "ممكن. أنا هجرب ده من بكرة مع أول خمسة."),
            ("mic", "me", "Start with five drivers, and if it works we do all of them from the first of the month."),
            ("app", "S1", "Fine."),
            ("app", "S0", "One more point on that. Door two is blocked until the ramp is fixed."),
            ("mic", "me", "Who fixes the ramp?"),
            ("app", "S0", "The landlord. He promised next week, I will ask for a date in writing."),
            ("mic", "me", "Please do."),
        ]),
        ("Lunch, football and the weekend", None, [
            ("mic", "S1", "على فكرة، حد جرب المطعم الجديد اللي جنب المخزن؟"),
            ("app", "S0", "The one with the grilled fish? I went on Friday, it was full."),
            ("mic", "me", "I heard the bread is the best part."),
            ("app", "S1", "It is. And the lemon thing they bring first."),
            ("mic", "S1", "أنا رايح يوم الجمعة مع العيلة، هقولكم."),
            ("app", "S0", "Did you watch the match yesterday?"),
            ("mic", "me", "Only the second half. Two goals in five minutes, I could not believe it."),
            ("app", "S0", "My neighbour was shouting so loud I thought something happened."),
            ("mic", "S1", "هاهاها."),
            ("app", "S1", "Okay, okay. Back to work before we lose the hour."),
        ]),
        ("Billing with Falcon", QUILLON, [
            ("mic", "me", "Falcon. Sara, where are we with the first invoices?"),
            ("app", "S1", "The test run is clean. Forty invoices, no difference to the old system above one pound."),
            ("mic", "me", "And the Kestrel report?"),
            ("app", "S1", "Works on the test data. I need Omar to confirm the tax codes before we switch it on."),
            ("mic", "S1", "Omar قال إنه هيراجع الـ tax codes يوم الاتنين."),
            ("app", "S1", "Then Tuesday is the earliest day to go live."),
            ("mic", "me", "Let us say Wednesday, so there is a day to fix what he finds."),
            ("app", "S1", "Wednesday. I will write it in the plan."),
            ("mic", "me", "And the customers get a note that the invoice looks different?"),
            ("app", "S1", "Yes, the note is drafted. I will send it to you tonight."),
        ]),
        ("People and shifts", LANTERN, [
            ("app", "S0", "Last thing from me. We are two people short on the night shift from the fifteenth."),
            ("mic", "me", "Because of the move or in general?"),
            ("app", "S0", "In general. One left, and one is on leave for a month."),
            ("mic", "S1", "ممكن ناخد اتنين من الـ agency لمدة شهر؟"),
            ("app", "S0", "ممكن، بس محتاجين تدريب يومين على الـ forklift."),
            ("mic", "me", "Take two from the agency for one month. Training in the first two days, paid."),
            ("app", "S0", "Okay. I will call them tomorrow morning."),
            ("mic", "me", "Good. Anything else?"),
            ("app", "S1", "Not from me."),
            ("app", "S0", "No. Thank you."),
            ("mic", "me", "Thanks everyone. Same time next week."),
        ]),
    ]
    # The four voices, each on its own track, and what each says when it only agrees.
    fillers = {("mic", "me"): ["Right.", "Okay.", "Go on.", "Mm."], ("mic", "S1"): ["تمام.", "أيوه.", "Okay."],
               ("app", "S0"): ["Yes.", "Exactly.", "Sure."], ("app", "S1"): ["Okay.", "Yes.", "Mm."]}
    rng = random.Random(7)
    lines, at, firsts = [], 6.0, []
    for round_ in range(3):                         # each topic comes round three times, as talk does
        for title, firm, said in topics:
            if round_ and firm is None:
                continue                            # the chat happens once
            firsts.append((title, firm, len(lines) + 1))
            if round_ < 2 and title == "People and shifts":
                said = said[:-4]                    # the goodbye comes once, at the end
            for track, speaker, text in said:
                if round_:
                    text = {1: "Again on this: ", 2: "To close it: "}[round_] + text if len(text) > 40 else text
                long = max(1.2, len(text) / 15)
                lines.append((track, speaker, round(at, 1), round(at + long, 1), text))
                at += long + rng.uniform(.3, 1.6)
                if len(text) > 60 and rng.random() < .45:      # somebody answers with one word
                    other = rng.choice([w for w in fillers if w != (track, speaker)])
                    lines.append((*other, round(at, 1), round(at + .7, 1), rng.choice(fillers[other])))
                    at += 1.1
            at += rng.uniform(4, 9)
    # The talk is spread over the half hour, so the strip on the page shows a whole meeting.
    stretch = (30.4 * 60) / lines[-1][3]
    lines = [(track, speaker, round(start * stretch, 1), round(start * stretch + min((end - start) * stretch, (end - start) + 4), 1), text)
             for track, speaker, start, end, text in lines]
    where = {title: [n for t, _, n in firsts if t == title] for title, _, _ in topics}
    points = [
        ("The dairy pallets move to hall B on Saturday, with Sunday as the spare day, if the third cold unit runs by Thursday.", where["The move to hall B"][:1] + [where["The move to hall B"][0] + 8], LANTERN),
        ("The third cold unit waits for a compressor that the supplier promised for Thursday.", [where["The move to hall B"][0] + 2], LANTERN),
        ("The night shift is told about the move today.", [where["The move to hall B"][0] + 9], LANTERN),
        ("The dock schedule goes to five drivers by WhatsApp every morning from tomorrow, and to all of them from the first of the month if it works.", [where["The dock schedule"][0] + 2, where["The dock schedule"][0] + 4], LANTERN),
        ("Door two stays blocked until the landlord fixes the ramp. He is asked for a date in writing.", [where["The dock schedule"][0] + 6, where["The dock schedule"][0] + 8], LANTERN),
        ("The Falcon test run of forty invoices is clean.", [where["Billing with Falcon"][0] + 1], QUILLON),
        ("Omar checks the tax codes on Monday, and Falcon goes live on Wednesday.", [where["Billing with Falcon"][0] + 4, where["Billing with Falcon"][0] + 6], QUILLON),
        ("Sara sends the customer note about the new invoice tonight.", [where["Billing with Falcon"][0] + 9], QUILLON),
        ("Two people come from the agency for one month for the night shift, with two paid days of forklift training.", [where["People and shifts"][0] + 5], LANTERN),
    ]
    return dict(title="Weekly call: hall B, docks and Falcon", mode="work", start="2026-12-24T10:00:00+02:00", minutes=31,
                source="call", app="Google Meet", timed=True, lines=lines, points=points,
                voices={"app:S1": (LAYLA, .4)},
                memory={"facts": [{"kind": "date", "text": "Falcon goes live on Wednesday", "line": where["Billing with Falcon"][0] + 6,
                                   "person": None, "sensitive": "no", "company": QUILLON}], "people": [], "words": []})


MEETINGS.append(long_call())


def main() -> None:
    port = int(os.environ.get("PORT", "8791"))
    data = Path(tempfile.mkdtemp(prefix="akroa-demo-"))
    token = secrets.token_urlsafe(24)
    audio: list[tuple[bytes, dict, str]] = []          # which made-up meeting a sound file belongs to

    async def speech(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/health":
            return httpx.Response(200, json={"status": "ok", "splitter": "nemotron"})
        body = await request.aread()
        meeting, track = next(((m, name) for sound, m, name in audio if sound in body), ({"lines": []}, "mic"))
        if request.url.path == "/voices":
            # What a voice "sounds like" is written next to each meeting. The
            # microphone's one voice is the owner. Everybody else is a stranger.
            asked = json.loads(re.search(rb'name="speakers"\r\n\r\n(.*?)\r\n--', body, re.S).group(1))
            known = meeting.get("voices", {})
            out = {}
            for n, label in enumerate(asked):
                who = known.get(label) or ((ME, .9) if label == "mic:me" else None)
                vector = sounds_like(*who) if who else sounds_like(None, stranger=MEETINGS.index(meeting) * 3 + n)
                out[label] = {"vector": vector, "seconds": 38.0 + 7 * n, "mean": 0.0, "std": 0.1}
            return httpx.Response(200, json={"model": "demo-voices-1", "voices": out})
        await asyncio.sleep(1.0)
        if meeting.get("timed"):
            out = [{"speaker": speaker, "start": start, "end": end, "text": text}
                   for line_track, speaker, start, end, text in meeting["lines"] if line_track == track]
        else:
            out = [{"speaker": speaker, "start": 4.0 * i + 1, "end": 4.0 * i + 4.5, "text": text}
                   for i, (line_track, speaker, text) in enumerate(meeting["lines"]) if line_track == track]
        return httpx.Response(200, json={"segments": out})

    async def points(request: httpx.Request) -> httpx.Response:
        messages = json.loads(await request.aread())["messages"]
        asked = json.dumps(messages, ensure_ascii=False)
        # One-word lines are in every meeting, so only the longer ones say which meeting this is.
        meeting = max(MEETINGS, key=lambda m: sum(len(line[-1]) > 20 and line[-1] in asked for line in m["lines"]))
        await asyncio.sleep(1.5)
        if "work or personal" in messages[0]["content"]:
            answer = {"call": meeting.get("gate", "work")}           # the opening check
        elif "worth remembering" in messages[0]["content"]:
            answer = meeting["memory"]
        else:
            answer = {"title": meeting["title"], "points": [
                {"text": p[0], "lines": p[1], "company": p[2] if len(p) > 2 else None} for p in meeting["points"]]}
        return httpx.Response(200, json={"choices": [{"message": {"content": json.dumps(answer)}}]})

    settings = Settings(data_dir=data, app_token=token, mcp_token=secrets.token_urlsafe(24), speech_url="http://speech.demo",
                        speech_model="demo", points_url="http://points.demo/v1", points_model="demo")
    # The worker starts with the server below. While seeding, each recording is worked on by hand.
    app = create_app(settings, speech_transport=httpx.MockTransport(speech), points_transport=httpx.MockTransport(points))
    state = app.state

    from fastapi.testclient import TestClient
    client = TestClient(app)
    auth = {"Authorization": f"Bearer {token}"}
    # The owner's own list comes first, so the recordings below are tagged from it.
    with state.db.tx() as t:
        quillon = companies.add(t, QUILLON, ["Quillon"], "Makes Falcon, the billing product, and Kestrel, its reporting add-on. Sara leads the launch.")
        lantern = companies.add(t, LANTERN, ["Lantern"], "Cold storage and trucks. The warehouse, the racks and the dock schedule belong here.")
        memory.add_word(t, "Kestrel", "The reporting add-on that ships with Falcon.", quillon)
        memory.add_word(t, "dock schedule", "Which truck unloads at which door. Made new every week.", lantern)
        memory.add_person(t, "Omar Farouk", "finance", "Signs off every price change, for both companies.")
    # The meetings a voice was remembered from come first, as they did in time.
    for n, m in sorted(enumerate(MEETINGS), key=lambda pair: not pair[1].get("first")):
        names = ["mic", "app"] if m["source"] == "call" else ["mic"]
        tracks = {name: noise(200, n * 10 + i) for i, name in enumerate(names)}
        audio.extend((sound, m, name) for name, sound in tracks.items())
        cid = str(uuid.uuid4())
        hh, mm = int(m["start"][11:13]), int(m["start"][14:16]) + m["minutes"]
        end = f"{m['start'][:11]}{hh + mm // 60:02d}:{mm % 60:02d}{m['start'][16:]}"
        client.post("/api/v1/recordings", headers=auth, json={
            "client_id": cid, "started_at": m["start"], "ended_at": end, "mode": m["mode"], "source": m["source"],
            "apps": [{"bundle_id": "demo", "name": m["app"]}] if m["app"] else [], "previous_client_id": None,
            "tracks": [{"name": k, "format": "aac", "sample_rate": 48000, "channels": 1, "duration_ms": 4266, "offset_ms": 0,
                        "bytes": len(v), "sha256": hashlib.sha256(v).hexdigest()} for k, v in tracks.items()]})
        if m.get("leave") == "receiving":
            continue                                    # the app has not sent the sound yet
        for k, v in tracks.items():
            client.put(f"/api/v1/recordings/{cid}/tracks/{k}", headers={**auth, "X-Content-SHA256": hashlib.sha256(v).hexdigest()}, content=v)
        client.post(f"/api/v1/recordings/{cid}/complete", headers=auth)
        if m.get("ask"):
            client.post(f"/api/v1/recordings/{cid}/decision", headers=auth, json={"decision": m["ask"]})
        asyncio.run(state.worker.run_once())
        for label, change in m.get("remember", []):
            r = client.put(f"/api/v1/recordings/{cid}/speakers/{label}", headers=auth, json=change)
            assert r.status_code == 200, r.text
    with state.db.tx() as t:
        memory.add_person(t, "Layla Haddad", "launch lead")
        memory.add_word(t, "NorthPine", "The firm that audits both companies.", None)
        memory.add_word(t, "Halden")
        # Taught after the walk-through was processed: its page offers to make the points again.
        memory.add_word(t, "hall B", "The cold hall at the back, racks one to six.", lantern)

    token_file = data / "demo-token"
    token_file.write_text(token + "\n")
    token_file.chmod(0o600)
    print(f"\n  Demo page:      http://127.0.0.1:{port}\n  Sign-in token:  cat {token_file}\n", flush=True)
    uvicorn.run(app, host="127.0.0.1", port=port, log_level="warning")


if __name__ == "__main__":
    main()
