# Akroa server

Receives recordings from the Mac, iPhone and Android apps, has them transcribed on
your own machine, writes the points, and keeps a small memory you control.
Claude reads it through a read-only MCP.

It talks to two services you run yourself and to nothing else:

- a speech service, at `POST {SPEECH_URL}/asr`
- any OpenAI-compatible server, for the points and the memory

## Run it

```bash
cp .env.example .env
```

Fill in `.env`: two tokens and the two service addresses. Then:

```bash
chmod 600 .env
mkdir -p data && sudo chown 10001:10001 data
docker compose up -d --build
```

The server listens on `127.0.0.1:8790`. Put your own private network in front
of it, for example `tailscale serve`, or a reverse proxy if it must be public.
`deploy/README.md` says what the proxy must do. Set `PUBLIC_URL` to the
address your devices use.

Open that address, sign in with the app token, and go to Pair to connect a
phone.

## What it keeps and what it refuses

These rules are in code. No answer from a model changes them.

- **Private recordings stay on the page.** They never reach memory, Slack or
  the MCP. Turning a Work recording to Private removes what it added.
- **Nobody is remembered until you say yes.** A person the model noticed waits
  in Review. Until then they are absent from the MCP and from spelling hints.
- **Only five kinds of fact are kept:** project, decision, promise, date and
  role. Health, personal money, relationships, religion, politics, family and
  children are dropped. If a fact might be one of those, it waits in Review.
- **Delete and forget remove everything:** sound, words, points and facts,
  also while a recording is being worked on, and for files that arrive later.
  The database is compacted and old backups are replaced, so the text is gone
  from the disk too.
- **A voice is remembered only when you ask.** You name a person in a
  recording and choose to remember their voice. Nobody else is profiled. A
  name you only type stays a label on that one recording.
  - What is kept is a short list of numbers per person, never sound, and at
    most five samples per person for each kind of track.
  - Samples come from Work recordings only. A Private recording, or one that
    waits for your answer, is never matched and gives no sample. Turning a
    recording Private, deleting it or forgetting part of it removes the
    samples it gave.
  - The samples stay in this server's database. They never reach the MCP or
    Slack, which see names only.
  - You can remove each sample, or a person's whole voice, on the Memory
    page. The database is compacted and old backups are replaced then, as
    after a delete.
  - A voice nobody remembered stays "Speaker 1". A weak match is a question
    for you to answer, never a name. A no is kept, and that person is not
    proposed for that voice again.
  - `VOICES=off` stops all of it: no voice is measured or matched.
- **Sound is removed after 14 days** unless you keep it. The words stay.
- **Slack is off** while `SLACK_WEBHOOK_URL` is empty.
- **The transcript is data.** Text in a recording cannot give the models
  orders, and every point and fact links to the line where it was said.

One limit to know about. Code cannot tell that a word is a person's name when
the model tags nobody and the name is new. Such a fact is kept only if it has
one of the five kinds and passes the topic screen. Promises and roles with no
person always wait in Review.

## Claude and the MCP

```bash
claude mcp add --transport http --scope user akroa https://your-server.example/mcp/ --header "Authorization: Bearer <mcp token>"
```

The MCP token can only read, and only Work recordings that are done.

The web page has a Connect page with this command and the one for the Claude
desktop app, with your address filled in. It puts the token in for a minute
when you ask. The whole guide is [docs/connect.md](../docs/connect.md).

## Taking notes out

A recording's page has an Export menu: copy the notes, share them from a phone,
download them as Markdown, or open a clean page that the browser prints or saves
as a PDF. The notes are the title, the time and the points, plus the transcript
when you ask for it. Memory is never in them. The three addresses behind the
menu need the same sign-in as the page:

| Address | Gives |
| --- | --- |
| `/recordings/{id}/notes.txt` | plain text, for Copy and Share |
| `/recordings/{id}/notes.md` | a Markdown file to download |
| `/recordings/{id}/notes` | the page to print or save as a PDF |

Add `?transcript=1` to any of them for the transcript. There are no public
links: nothing leaves the server unless you take it out yourself.

## Data

Everything is under `data/`, readable by the server's account only.

| Folder | What |
|---|---|
| `data/db/` | The SQLite database |
| `data/audio/` | The sound, until it expires |
| `data/backups/` | One copy of the database a night, kept `BACKUP_DAYS` days |

To restore, stop the server and copy a backup over
`data/db/akroa.sqlite`. A backup made before a delete is replaced when the
delete happens, so a restore never brings deleted words back.

A copy outside the machine is optional: link an S3 bucket on the Connect
page and it holds the same database copies, and the sound of Work recordings
if you ask. What is removed here is removed there. The link is
`data/offsite.json`. See [docs/storage.md](../docs/storage.md).

## Settings

See `.env.example`. Tokens must be 24 characters or longer and must differ.
The server refuses to start otherwise.

## Develop

```bash
uv sync
uv run pytest
```

A demo with made-up recordings and stand-in models, for looking at the page:

```bash
uv run python scripts/demo.py
```

The API the apps use is in [docs/api.md](../docs/api.md).

## Licence

Free to use and change, not to sell: Apache 2.0 with the Commons Clause. See [LICENSE](LICENSE).
