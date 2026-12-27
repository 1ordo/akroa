# Changelog

What changed, for people who run Akroa. Newest first. Each part has its
own version, shown in the heading of a release. Dates are year, month, day.

A line marked **Check** needs something from you when you update.

## Not released yet

The first public release.

### Server and web page

- Takes recordings from the apps, sends them to the speech service, and makes
  a transcript with speakers and a summary in points.
- Work and Private. A Private recording is never read by a model. A call that
  looks personal is held and asks you first.
- Memory of people, decisions, promises, dates, roles and projects. Every
  fact names the recording and the line it came from.
- Companies kept apart, and a list of what your own words mean.
- Voices you choose to remember are named in later recordings.
- Cut parts out of a recording, or run it again.
- Notes as text or a printed page, search over every recording, a weekly page.
- A Connect page for Claude and other MCP clients, an API with its own
  tokens, and a pairing code for the phone apps.
- A copy of everything in an S3 bucket, if you link one.

### Speech service

- Cuts sound into pieces, splits speakers, makes voice vectors, and sends
  each piece to any transcription server that speaks the OpenAI API.

### Apps

- Mac 0.2.0: one click to record the microphone and the call app as separate
  tracks, echo cancelled, a floating pill, a list of every recording.
- iPhone 0.1.0: record, lock screen timer, widget, background uploads.
- Android 0.3.0: record with the screen off, widget, tile, app lock.
- Browser extension 0.1.0: record a Meet or Teams tab through the Mac app.

### Install and update

- One Compose file for the whole stack, with files to add for a machine with
  no GPU, an NVIDIA GPU, or a language model on the host.
- An update that builds, tries the new version beside the old one, swaps, and
  puts the old one back if the new one is not healthy.

### Licence

- Free to use and to change, not to sell: Apache 2.0 with the Commons
  Clause, on every part.

### Known problems

See [docs/known-issues.md](docs/known-issues.md). The one to know first: Run
again with "listen again" forgets the facts, people and words that recording
taught, including ones you approved.
