# Connect Claude and your own scripts

The server has two doors besides its web page. Claude reads through the MCP
with a read-only token. Your own scripts and the apps use the API with the
app token. The web page has both on one page: sign in and open **Connect**.
It shows each command with the address filled in, and puts the token in for
one minute when you ask.

| | Address | Token | Can do |
|---|---|---|---|
| MCP | `https://your-server/mcp/` | `AKROA_MCP_TOKEN` | Read Work recordings that are done, and approved memory |
| API | `https://your-server/api/v1/` | `AKROA_APP_TOKEN` | Upload, read, change and delete |

Both tokens are in the `.env` file beside the compose file on the machine
that runs the stack. Each door refuses the other's token with 403.

## What Claude sees

Only Work recordings whose status is done. A Private recording, one that
waits for your answer, and one that was not processed are never there. A
person appears only after you approved them, a word only after you accepted
it. A voice is a name and nothing more. Claude cannot change or delete
anything through the MCP.

Every point and fact names the recording and the line it came from, so
Claude can check the line before it relies on it.

| Tool | What it gives |
|---|---|
| `list_recordings` | Finished Work recordings, newest first, with title, time, speakers and companies |
| `get_recording` | One recording's points, each with its company and the lines it came from |
| `get_transcript` | The lines of one recording with speaker and time, in pages |
| `search` | Words in the transcripts, the points and the titles, Arabic and English |
| `list_people` | People you approved, with role and your note |
| `get_person` | One approved person and the facts kept about them |
| `list_facts` | Facts in memory: project, decision, promise, date or role |
| `list_words` | Names and terms you taught, with what they mean |
| `list_companies` | Your companies, their other names and your notes |

## Claude Code

Run once, with your address and the MCP token:

```bash
claude mcp add --transport http --scope user akroa https://your-server/mcp/ --header "Authorization: Bearer <mcp token>"
```

`--scope user` makes it available in every project. Check it with:

```bash
claude mcp list
```

Then ask in any session, for example "what did we decide about pricing last
week?".

## Claude desktop app

The desktop app starts local programs, so a small bridge carries the
requests to the server. It needs Node.js on the computer.

Open Settings, Developer, Edit Config, and add:

```json
{
  "mcpServers": {
    "akroa": {
      "command": "npx",
      "args": ["-y", "mcp-remote", "https://your-server/mcp/", "--header", "Authorization:${AKROA_AUTH}"],
      "env": {"AKROA_AUTH": "Bearer <mcp token>"}
    }
  }
}
```

Start the app again. The token sits in `env` because some systems split an
argument at the space after `Bearer`.

## claude.ai and the phone app

A custom connector there reaches a server that signs in with OAuth or needs
no token. This server wants its token in a header, so they cannot connect
yet.

## Any other MCP client

Streamable HTTP. Send each JSON-RPC message as a `POST` to `/mcp/` with
`Authorization: Bearer <mcp token>`. The server keeps no session and sends
no stream: every answer comes in the response to its request.

```bash
curl -s https://your-server/mcp/ \
  -H "Authorization: Bearer <mcp token>" -H "Content-Type: application/json" \
  -d '{"jsonrpc": "2.0", "id": 1, "method": "tools/list"}'
```

## The API

```bash
curl -H "Authorization: Bearer <app token>" https://your-server/api/v1/companies
```

The Connect page lists every route with one line on what it does. The full
reference, with every field, every error and the rule behind each, is
[api.md](api.md).

## If a token gets out

Put a new value in `.env` and run `docker compose up -d`. The old token
stops working at once for the apps, the API and the MCP. Then pair the apps
again, or run the Claude command again with the new token.

A browser that was already signed in stays signed in for up to 30 days.
If the app token got out, sign out in every browser you used, or stop the
server and delete the rows of the `sessions` table.
