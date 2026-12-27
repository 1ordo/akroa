# Security

Akroa holds recordings of people talking. A hole in it can expose what
someone said in private, so reports are taken seriously and handled fast.

## Report a problem

Do not open a public issue. Use GitHub's private form: on the repository
page open **Security**, then **Report a vulnerability**. Only the maintainers
see it.

Say what you found, how to reproduce it, and which version or commit you
looked at. A short script or a list of requests helps. Use made-up data.
Never send a real recording or a real token.

## What happens next

- You get an answer within 7 days that says the report arrived and whether
  the maintainers can reproduce it.
- A fix for a confirmed problem is the first priority. You are told when it
  is released.
- The fix ships as a new release with a note in the changelog. You are
  credited by name if you want that.
- Please give the maintainers 90 days, or until the fix is released if that
  is sooner, before you publish details.

This is a project run by volunteers. There is no bounty.

## Which versions get fixes

The latest release and `main`. Older releases do not get fixes. Update to
the latest one.

## What counts

Anything that lets someone read, change or delete data they should not, or
run code on the server or in an app. For example:

- reading a recording, a transcript or memory without the right token
- a Private recording reaching memory, Slack, the MCP or a bucket
- the MCP token doing anything but reading finished Work recordings
- a deleted or forgotten part still on disk, in a backup or in a bucket
- text inside a recording steering the model into breaking a rule above
- a way past the sign-in on the web page
- an app sending sound anywhere but the server its owner set

## What does not count

- Problems that need the app token. Whoever has it owns the server.
- A server someone published without the proxy that
  [deploy/README.md](deploy/README.md) asks for.
- Missing limits that [docs/known-issues.md](docs/known-issues.md) already
  lists, such as one token for every device. Ideas for those are welcome as
  ordinary issues.
- Bugs in a model server, a proxy or another program you run beside
  Akroa. Report those to their own projects.

## How the server is meant to be run

The security notes for a public address are in
[deploy/README.md](deploy/README.md), under "Reach it from your devices". The
short version: keep the server on `127.0.0.1`, put a private network or an
HTTPS proxy in front, make the two tokens on the machine itself, and never
publish port 8790.
