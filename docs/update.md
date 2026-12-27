# Update

There are three ways. Pick by how the machine was installed.

Before any of them, read the [changelog](../CHANGELOG.md) for lines marked
**Check**, and make sure a recent copy of the database exists in
`data/backups`.

## By hand, where you run it from the clone

If you followed [install.md](install.md), the stack runs from
`akroa/deploy` in your clone.

```bash
cd akroa && git pull
```

```bash
cd deploy && docker compose up -d --build
```

The server is away for the seconds it takes to restart. A recording that is
being processed at that moment starts again afterwards.

To go back, check out the commit you had and run the second command again.
The database only ever gains tables and columns, so an older server reads a
newer database. That is not checked by the code, so keep the copy from
before the update until you are sure.

## From your own computer, over SSH

For a server that keeps the stack in its own folder, such as `/opt/akroa`
with the code in `/opt/akroa/src`:

```bash
deploy/update.sh <ssh host> [folder on that machine]
```

It builds the new version, tries it beside the old one on a copy of the
database, waits until nothing is being recorded or processed, swaps, and
puts the old one back if the new one is not healthy.
[deploy/README.md](../deploy/README.md#update) has each step.

Two things to know:

- It sends what `origin/main` holds. Push first.
- It replaces every `compose*.yaml` in the server's folder with the one from
  the repository. If you edited `compose.yaml` on the server, your edits are
  gone after the update. Keep your changes in `.env` and in add-on files of
  your own, which it does not touch.

## By itself

A timer on the machine can look for new code every five minutes and run the
same careful update. Today it follows the `main` branch of one repository.
[deploy/README.md](../deploy/README.md#update-by-itself) has the setup.

Whoever can change `main` then decides what runs on your machine, as root.
Follow a fork you control.

## The apps

The apps do not update themselves. Pull, build and install again as in
[apps.md](apps.md). An older app keeps working with a newer server: the API
only adds, and [api.md](api.md) says so for each route.

## After an update

```bash
docker compose ps
```

```bash
curl -s -H "Authorization: Bearer $(grep ^AKROA_APP_TOKEN= .env | cut -d= -f2)" http://127.0.0.1:8790/api/v1/health
```

Both services `healthy`, and `{"status":"ok","api":1}`.

Each careful update leaves a `rollback-<revision>` folder and two old
images. Nothing removes them. Delete old ones when the disk needs it.
