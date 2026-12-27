# When something does not work

Start here:

```bash
docker compose ps
```

```bash
docker compose logs --tail 50 akroa-server speech asr
```

The logs hold counts, timings and error names. They never hold words, names
or tokens, so they are safe to paste into an issue. Check anyway.

## Starting

**`service "asr" has neither an image nor a build context`.** `ASR_IMAGE` is
empty and no add-on file replaces the model server. Choose a line from
step 3 of [install.md](install.md).

**`network ... declared as external, but could not be found`.**
`LLM_NETWORK` names a Docker network that does not exist. Use the real name
from `docker network ls`, or add `compose.ollama.yaml` or
`compose.host-llm.yaml`, which do not need it.

**`!reset` or `!override` is not understood.** Docker Compose is older than
2.24. Update Docker.

**The server restarts again and again.** Read its log. The usual causes: a
token shorter than 24 characters, the two tokens being the same, or the
`data` folder not owned by user 10001.

**`speech` never becomes healthy.** It waits for the model server. On the
first start that one is downloading its model, which can take many minutes
on a slow line. `docker compose logs -f asr` shows it.

**`speech` is healthy and says `"splitter": "pyannote"`.** The newer
speaker splitter was not built or its model is missing. Speaker turns are a
little worse. Run `fetch_models.sh` again and rebuild the speech image.

## Recording

**A recording stays on "waiting".** The server tries each recording five
times with longer pauses, then marks it failed. Look for the reason in the
server's log. When the cause is fixed, open the recording, choose **Run
again**, then **Transcript**.

**It says the recording is held, or asks "Work or personal?".** The
personal check did not hear a clear work meeting. Answer on the page.
`PERSONAL_CHECK=off` turns the check off.

**The transcript is there and the points are empty.** The language model
did not answer, or did not answer in JSON. Check `POINTS_URL` and
`POINTS_MODEL`, and that the model is pulled. A very small model sometimes
cannot keep to the format. Try a larger one.

**Everything is heard as English.** With whisper.cpp, start it with
`-l auto`. With other servers, set `LANGUAGES` to the languages you speak.

**Words in the wrong script, or a stray word in another language.** Set
`LANGUAGES`, for example `LANGUAGES=ar,en`.

**Two people are one speaker, or one person is two.** Speaker splitting is
the weakest part. Name the speakers on the recording's page. The names
carry into the points.

**It is slow.** On a CPU, a smaller Whisper model is the lever:
`ASR_MODEL=Systran/faster-whisper-small`. The language model matters too.
Its speed decides how long the points take.

## Reaching the server

**The phone app says it cannot connect.** The server listens on `127.0.0.1`
only. The phone needs an HTTPS address in front of it, and `PUBLIC_URL`
must be that address. Open the address in the phone's browser first. If
the sign-in page does not load there, the app cannot work either.

**The app says the token was refused.** The token in the app is not
`AKROA_APP_TOKEN`. Pair again from the Connect page.

**Too many wrong sign-ins.** Wrong tries are counted per address. Wait a
few minutes.

**Claude says the MCP is not there.** Run the command from the Connect page
again. It needs the MCP token, not the app token.

## A container cannot reach the model on this machine

On Linux, Ollama and LM Studio listen on `127.0.0.1` unless told otherwise,
and a container is not `127.0.0.1`. Start Ollama with
`OLLAMA_HOST=0.0.0.0`, or turn on "Serve on local network" in LM Studio,
and use `http://host.docker.internal:<port>/v1` with
`compose.host-llm.yaml`. Then close that port to other machines.

## The apps

**Mac: it asks for permissions after every build.** The build is signed ad
hoc, and macOS ties a permission to the signature. Sign with your own
identity, see [mac/README.md](../mac/README.md).

**Mac: the call app is silent in the recording.** The second permission is
missing. System Settings, Privacy & Security, Screen & System Audio
Recording, the "System Audio Recording Only" part.

**iPhone: the app stopped opening.** A free Apple ID signs for 7 days. Run
`ios/scripts/install.sh` again.

**Android: it will not take an `http://` address.** A release build accepts HTTPS only.
Use the debug build on a home network, or put HTTPS in front.

## Still stuck

Read [known issues](known-issues.md). Then open an issue with the logs
above, your setup, and what you expected. Never paste a real recording or
transcript.
