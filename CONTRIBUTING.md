# Contributing

Pull requests are welcome. So are bug reports, and reports that a step in
the docs did not work on your machine. Those are as useful as code.

## Before you start

- For a bug, open an issue with what you did, what you expected and what
  happened. Check [docs/known-issues.md](docs/known-issues.md) first.
- For a small fix, send the pull request. No issue needed.
- For anything larger, open an issue and say what you want to build before
  you build it. It saves you from writing something that does not fit.
- For a security problem, do not open an issue. See [SECURITY.md](SECURITY.md).

Never put a real recording, transcript, name, token or server address in an
issue, a test or a screenshot. Tests make their own tones and use made-up
people. The demo server (`server/scripts/demo.py`) gives you made-up
meetings for screenshots.

## Set up

Clone the repository. Each part builds and tests by itself, so you only
need the tools for the part you touch.

| Part | You need | Run the tests |
|---|---|---|
| `server/` | [uv](https://docs.astral.sh/uv/) | `cd server && uv run pytest` |
| `speech/` | Python 3.12 | `cd speech && pip install fastapi httpx numpy pytest python-multipart && python -m pytest -q tests` |
| `mac/` | macOS 14.4, Xcode 16 | `cd mac && swift test` |
| `ios/` | Xcode, xcodegen | see [ios/README.md](ios/README.md) |
| `android/` | JDK 17, Android SDK 36 | `cd android && ./gradlew :core:test` |
| `extension/` | Node.js | `cd extension && node --test tests/detect.test.js` |
| `deploy/` | Linux, root | `sudo bash deploy/tests/test_updates.sh` |

None of these needs a model, a GPU, a microphone or the network. To look at
the web page with made-up recordings:

```bash
cd server && uv run python scripts/demo.py
```

## What a good change looks like

- **One thing per pull request.** A fix and a refactor are two pull requests.
- **A test that fails without your change.** The privacy rules in
  `server/README.md` are promises to the people who use this. A change that
  touches what is kept, sent or deleted needs a test for it.
- **The API is a contract.** Four apps speak [docs/api.md](docs/api.md). A
  change to a route updates that file and keeps old apps working, or says
  why it cannot.
- **Docs in the same pull request.** If a setting, a step or a screen
  changes, the page that describes it changes too.
- **No new service the user did not choose.** Nothing in this project calls
  home, counts users or sends sound to a cloud. Keep it that way.
- **New dependencies need a reason and a licence.** Add the library to
  [THIRD_PARTY.md](THIRD_PARTY.md). GPL and AGPL code cannot go in: the
  selling ban in our licence does not fit with them.
- **Do not copy code from other projects** unless its licence allows it and
  you keep its notice. Say where it came from in the pull request.

## Style

Follow the code around your change. A few rules hold everywhere.

- Comments say why, in a full sentence.
- Words on screen and in the docs are plain. Short sentences. Say what the
  thing does. "Sound is removed after 14 days" and not "audio retention
  policies are enforced".
- Every code file has the licence line
  `SPDX-License-Identifier: LicenseRef-Akroa` at its top. That name
  means the `LICENSE` file at the root.

## Commits

[Conventional Commits](https://www.conventionalcommits.org/): `type(scope): summary`,
in the imperative, 72 characters or fewer. The scope is the part you
touched.

```
fix(server): keep approved people when a recording is heard again
feat(android): import a sound file as a Private recording
docs(install): add the steps for a machine with two GPUs
```

Types: feat, fix, docs, test, refactor, perf, build, ci, chore. Add a body
when the reason is not obvious from the summary.

## Pull requests

1. Fork, and make a branch from `main`.
2. Make the change, with its test and its docs.
3. Run the tests for the parts you touched.
4. Open the pull request and fill in the template.

The checks in `.github/workflows/ci.yml` run on every pull request. They
have no access to any secret and they deploy nothing. A maintainer reads the
change, may ask for edits, and merges it. Releases are cut from `main` by a
maintainer.

## Licence of your contribution

You keep the copyright in what you write. Your change goes in under the
project's licence, Apache 2.0 with the Commons Clause, in
[LICENSE](LICENSE).

## Conduct

Be decent to each other. The short rules are in
[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
