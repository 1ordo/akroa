# Back up and restore

## What there is to keep

Everything the server knows is in one folder, `data`, beside the settings
file.

| Folder | What | How big |
|---|---|---|
| `data/db/` | The database: transcripts, points, memory, companies, voice numbers | Small |
| `data/audio/` | The sound, until it expires after `AUDIO_DAYS` days | Grows with every recording until it expires |
| `data/backups/` | A copy of the database each night, the last `BACKUP_DAYS` of them | The database times seven |
| `data/offsite.json` | The link to a bucket, with its key, if you made one | Tiny |

The settings file `.env` holds your two tokens. Keep a copy of it somewhere
safe. A restored database works with new tokens too, and then every app must
be paired again.

## What happens by itself

- Each night the server writes `data/backups/akroa-<date>.sqlite`.
- Copies older than `BACKUP_DAYS` days are removed.
- When you delete or forget something, turn a recording Private, or remove a
  voice sample, every existing copy is replaced with a fresh one. That is on
  purpose: a restore must never bring deleted words back. It also means the
  copies are no history. After such a change, all of them show the same
  day.

## A copy away from the machine

The nightly copies sit on the same disk as the database. A dead disk takes
both. Choose one:

- Link a bucket on the web page, under **Connect**. The server then keeps
  the same copies there and removes there what you remove here.
  [storage.md](storage.md) has the details.
- Or copy `data/backups` yourself with a tool you trust. Copy the files in
  `backups`, not the live database in `db`.

## Restore

With Docker, in the folder that holds `compose.yaml`:

```bash
docker compose stop akroa-server
```

```bash
sudo rm -f data/db/akroa.sqlite-wal data/db/akroa.sqlite-shm
```

```bash
sudo cp data/backups/akroa-<date>.sqlite data/db/akroa.sqlite
```

```bash
sudo chown 10001:10001 data/db/akroa.sqlite && sudo chmod 600 data/db/akroa.sqlite
```

```bash
docker compose start akroa-server
```

The two `rm` targets matter. They are the database's own side files, and a
restored database beside old side files can come up damaged.

Sound is not in the database copy. If you kept sound in a bucket, put it
back under `data/audio/<recording id>/` with the same file names. Without
it the transcripts and points are still there, and Run again with "listen
again" is not possible for those recordings.

## Move to another machine

1. Install Akroa on the new machine and check that it runs.
2. Stop the server on both.
3. Copy the whole `data` folder and `.env` across, keeping the owner
   10001.
4. Start the new one. Change `PUBLIC_URL` if the address changed, and pair
   the apps again if it did.

## Check that a copy works

A copy you never opened is a hope. Once in a while, open the newest one:

```bash
sqlite3 data/backups/akroa-<date>.sqlite "PRAGMA integrity_check; SELECT count(*) FROM recordings;"
```

It should print `ok` and the number of recordings you expect.
