# API v1

The contract between the apps and the server. The Mac, iPhone and Android
apps all speak it. A change here is a change in every app.

Every claim below has a test in `server/tests/`. The test name is given in
backticks where a question was open.

## Basics

- Every route under `/api/v1/` needs `Authorization: Bearer <app token>`.
- Times are RFC 3339 with an offset, for example `2026-12-22T10:00:00+02:00`.
  A time without an offset is refused.
- The app makes the `client_id`, a UUID. Upper or lower case is the same id.
- JSON in, JSON out, UTF-8.

## Errors

Every error has the same shape, whatever the status:

```json
{"error": {"code": "not_found", "message": "No such recording"}}
```

`code` is for the app, `message` is for a person.

| Status | `code` | Meaning | What the app does |
|---|---|---|---|
| 400 | `bad_request`, `window_too_long` | The request is wrong. It will fail again the same way. | Stop, show it |
| 401 | `unauthorized` | No token, or the wrong one | Stop, ask for settings |
| 403 | `forbidden` | The read-only MCP token was used here | Stop, ask for settings |
| 404 | `not_found` | No such recording or track | See "When a recording is gone" |
| 409 | none, see `complete` | Tracks are missing | Send them, then ask again |
| 409 | `no_sound`, `not_private` | The decision cannot be carried out, see `decision` | Show it, offer Delete |
| 409 | `not_work` | A company was set, or a voice was to be remembered, on a recording that is Private, `waiting` or `unprocessed` | Show it, change nothing |
| 409 | `too_short`, `mixed_voice`, `no_guess`, `voices_off`, `changed` | A voice could not be remembered or answered, see `speakers` | Show it |
| 503 | `speech_unavailable` | The speech service did not answer while a voice was to be remembered | Show it, let the owner try again |
| 410 | `deleted` | This id was deleted and stays dead | Drop the local copy, never resend |
| 413 | `too_large` | A track is over the limit of 2 GiB | Stop, show it |
| 422 | `hash_mismatch` | The bytes are not the ones announced | Send the track again, three times at most |
| 408, 429, 5xx | | Temporary | Retry with a pause |

### When a recording is gone

An app deletes its own copy of the sound in two cases only: after
`confirmed: true`, and after 410 `deleted`. A 404 alone never deletes sound,
because a wrong server address answers 404 too.

| Where the 404 or 410 comes from | What the app does |
|---|---|
| 410 `deleted` on register | Delete the local sound and its record. Never send this id again. It is not a failure to show. |
| 404 on a track upload or on `complete` | The recording was deleted in between. Register again on the next pass. The answer is then 410. |
| 404 on `GET` or `PATCH`, for a recording the server confirmed earlier | It was deleted on the web page. Remove the local record. |
| 404 on `DELETE` | Done. That is what was asked for. |

A 401 or 403 is not the fault of any recording. The app stops the whole pass,
keeps every recording as it was, and asks for the settings.

A malformed body is always 400, never 422. 422 is kept for one thing, a hash
that does not match, so an app can retry on it without thinking.
`test_a_bad_registration_is_400_never_422`

## Routes

### `GET /api/v1/health`

```json
{"status": "ok", "api": 1}
```

It needs the token. An app calls it to test the address and the token in one
step. `test_health_needs_the_token_so_an_app_can_test_its_settings`

Docker's health check uses `GET /healthz` instead, which needs no token and
answers only `{"status": "ok"}`.

### `POST /api/v1/recordings`

Registers a recording before any sound is sent.

```json
{
  "client_id": "6f1c2e0a-5b7d-4c1e-9a3f-2d8e4b7c9a10",
  "started_at": "2026-12-22T10:00:00+02:00",
  "ended_at": "2026-12-22T10:24:00+02:00",
  "mode": "work",
  "source": "call",
  "apps": [{"bundle_id": "us.zoom.xos", "name": "Zoom"}],
  "previous_client_id": null,
  "tracks": [
    {"name": "mic", "format": "aac", "sample_rate": 48000, "channels": 1,
     "duration_ms": 1440000, "offset_ms": 0, "bytes": 5760000, "sha256": "…64 hex…"},
    {"name": "app", "format": "aac", "sample_rate": 48000, "channels": 2,
     "duration_ms": 1439800, "offset_ms": 200, "bytes": 11520000, "sha256": "…64 hex…"}
  ]
}
```

- `mode` is `work` or `private`. `source` is `call` or `room`.
- `tracks` lists one or two tracks, named `mic` and `app`. `format` is `aac`,
  which means AAC in ADTS frames.
- `offset_ms` is where the track starts, counted from `started_at`.

Answer, 201 for a new recording and 200 for one the server already knows:

```json
{"client_id": "6f1c2e0a-…", "status": "receiving", "missing_tracks": ["mic", "app"]}
```

Registering a known id changes nothing. The first registration stands, and
the answer tells the app which tracks are still missing.
`test_registering_again_changes_nothing`

**`previous_client_id`.** It links the parts of one long session. The server
stores it and does nothing else with it. An id the server has never seen is
accepted, because parts can arrive in any order.
`test_unknown_previous_client_id_is_accepted`
It never deletes the earlier recording. A trimmed recording is a new id, and
the app deletes the old one itself with `DELETE`.

**A deleted id.** Registering an id that was deleted answers 410 `deleted`.
`test_delete_is_204_then_404_and_the_id_stays_dead`

### `PUT /api/v1/recordings/{client_id}/tracks/{name}`

The raw bytes of one track as the body, with the header
`X-Content-SHA256: <hex>`. Upper or lower case hex.

```json
{"name": "mic", "bytes": 5760000, "sha256": "…64 hex…"}
```

**Which hashes a 422 compares.** The server hashes the bytes that arrived and
compares them with two things: the `X-Content-SHA256` header, and the `sha256`
registered for that track. The size must also equal the registered `bytes`.
Any difference is 422 `hash_mismatch`, the bytes are thrown away, and the
track still counts as missing.
`test_422_compares_the_bytes_with_the_header_and_with_the_registered_hash`

A missing or malformed header is 400. An unknown track name is 404. Sending a
track that already arrived is fine and answers 200 again.
`test_sending_a_track_twice_is_fine`

### `POST /api/v1/recordings/{client_id}/complete`

Asks the server whether it holds everything.

```json
{"confirmed": true, "status": "queued"}
```

or, with status 409:

```json
{"confirmed": false, "missing_tracks": ["app"]}
```

It can be repeated at any time. **An app deletes its own copy only after
`confirmed: true`.**

One more field can come with `confirmed: true`:

```json
{"confirmed": true, "status": "done", "gone": true}
```

`gone` means the whole recording fell inside a stretch the owner asked to
forget before it arrived. The server kept nothing and the id is dead. The app
deletes its sound as usual, and its record too, because there is no page to
open. The field is absent in every other case.
`test_a_recording_wholly_inside_a_forgotten_stretch_is_dropped_on_arrival`
`test_complete_is_409_until_every_track_is_there_and_can_be_repeated`

For a Private recording the answer is usually
`{"confirmed": true, "status": "unprocessed"}`: the server holds it and will
not process it. See "What is not processed".
`test_a_private_recording_is_kept_and_not_processed`

### `GET /api/v1/recordings`

Every recording on the server, newest first, whichever device sent it. This is how an app
shows more than the recordings it made itself. The app token is the owner's, so Private
recordings are listed too.

| Query | Meaning |
| --- | --- |
| `limit` | How many, 1 to 100. Default 50. |
| `before` | The `next` of the page before, for the page after it. |
| `mode` | `work` or `private` for only those. Left out, or `all`, for both. |

```json
{
  "recordings": [
    {
      "client_id": "0b8f6c1e-5d4a-4f0e-9f57-3a1c2b7d9e10",
      "status": "done", "reason": null, "mode": "work", "title": "Harbour rota", "error": null,
      "started_at": "2026-12-22T09:00:00+02:00", "ended_at": "2026-12-22T09:05:00+02:00",
      "length_ms": 300000, "source": "room", "apps": [],
      "speakers": 2, "points": 1, "companies": []
    }
  ],
  "next": null,
  "total": 1
}
```

A row says what a recording is and how much the server made of it. It holds none of its
words: those come from `GET /api/v1/recordings/{client_id}/result`. `status` and `reason`
mean what they mean on the route below. `next` is `null` on the last page. A recording
that is still being sent is listed with `"status": "receiving"`.

Tests: `test_the_list_holds_every_recording_newest_first`,
`test_the_list_comes_a_page_at_a_time`,
`test_two_recordings_that_start_together_are_both_listed` in `server/tests/test_listing.py`.

### `POST /api/v1/search`

Recordings by a word in the title, and lines by what was said. The words go in the body,
so they never end up in an address or in the log of a proxy in front.

```json
{ "q": "ferry bell", "mode": "work" }
```

`mode` is optional and means what it means in the list. Every word must be in a line for
the line to be found, and the last word may be the start of a longer one.

```json
{
  "recordings": [],
  "lines": [
    {
      "client_id": "0b8f6c1e-5d4a-4f0e-9f57-3a1c2b7d9e10", "n": 2, "start_ms": 6000,
      "speaker": "Speaker 2", "text": "and the ferry leaves when the bell rings twice",
      "title": "Harbour rota", "started_at": "2026-12-22T09:00:00+02:00", "mode": "work"
    }
  ],
  "from": []
}
```

`recordings` are rows like the list gives, at most 20, found by title. `lines` are at most
80, newest recording first. `from` holds a row, again like the list gives, for every
recording a line was found in, so an app can open one it has not listed yet. A line in a
part that was cut out is not found.

Tests: `test_search_finds_titles_and_what_was_said`,
`test_the_list_and_search_are_for_the_app_token_only` in `server/tests/test_listing.py`.

### `GET /api/v1/recordings/{client_id}`

```json
{"client_id": "6f1c2e0a-…", "status": "done", "reason": null, "mode": "work", "title": "Falcon pricing", "error": null}
```

- `status` is one of seven strings:

  | `status` | Meaning |
  |---|---|
  | `receiving` | Tracks are still missing |
  | `queued` | Waiting for the worker, or for a retry |
  | `processing` | Being worked on now. The opening check counts as this. |
  | `done` | Processed |
  | `failed` | The transcript could not be made |
  | `waiting` | Not processed. The owner has to say what it is. `reason` says why. |
  | `unprocessed` | Private, kept as sound, not processed |

  `waiting` and `unprocessed` do not change by themselves, so an app can stop
  asking once it sees one of them. The owner changes them: with a decision,
  or by switching the mode. After either, and after a decision the server
  refused, an app asks again and shows what the server holds now. An answer
  whose `mode` is not the mode the app holds is out of date and is not shown.
  An app must accept a status it does not know and show it as "waiting on the
  server".
- `reason` is null, except while `status` is `waiting`. Then it is
  `"personal"` (the opening sounds personal) or `"unsure"` (the server could
  not tell, or the check itself could not run, in which case `error` says so).
- `title` is a string, or null until the points are made.
- **`error` is a string or null.** It is a sentence for a person, not a code.
  It can be set while `status` is `done`: the transcript is there, but the
  points or the memory could not be made.
  `test_get_shape_and_error_is_a_string_or_null`

### `GET /api/v1/recordings/{client_id}/result`

What the server made of the recording, so an app can show it. The same
fields as the `GET` above, plus the lines and the points:

```json
{"client_id": "6f1c2e0a-…", "status": "done", "reason": null, "mode": "work", "title": "Falcon pricing", "error": null,
 "lines": [{"n": 1, "start_ms": 1200, "end_ms": 2600, "label": "mic:0", "speaker": "Me", "text": "Good morning.", "failed": false}],
 "points": [{"id": 41, "text": "The price stays fixed until March.", "lines": [1],
             "company_id": 2, "company": "Quillon Labs", "company_manual": false}],
 "companies": [{"id": 2, "name": "Quillon Labs"}],
 "speakers": [{"label": "mic:0", "name": "Me", "person_id": null, "me": true, "match": null,
               "guess": null, "remembered": false},
              {"label": "app:1", "name": "Speaker 1", "person_id": null, "me": false, "match": "guess",
               "guess": {"person_id": 3, "name": "Omar Farouk"}, "remembered": false}],
 "cuts": [], "points_stale": false, "language": null, "speaker_counts": {}, "length_ms": 1860000}
```

- `lines` and `points` are empty until the recording is `done`.
- A line's `label` is the voice it belongs to, the same label `speakers`
  uses. `n` stays the same when other lines are cut, so numbers can skip.
- `cuts`, `points_stale`, `language` and `speaker_counts` are described under
  "Cutting parts out" and "Running it again" below. `length_ms` is the
  length of the recording, for drawing a timeline.
- `speaker` is the name the owner gave, the name of the person a remembered
  voice fits, or "Me", "Speaker 1" and so on. A guess is never a name.
- `speakers` lists each person heard, in order of first speaking. See
  "Voices" below for its fields. It is empty until there are lines.
- A line the speech model could not transcribe has `failed` true and an empty `text`.
- A point's `lines` are the `n` of the lines it came from.
- A point's `id` is the one to use when its company is set, see below. It is
  a new number each time the points are made again, so read it from the
  latest answer.
- `company_id` and `company` are the one company the point is about, or both
  null. `company_manual` is true when the owner said so, false when the model
  proposed it.
- `companies` is the set of companies of the recording, each once, in the
  order of its points: `id` and `name`. It is empty when no point has one.
- A recording that is Private, `waiting` or `unprocessed` has no company
  anywhere: `companies` is empty and every point has nulls.
  `test_each_point_carries_one_company_from_the_list_or_none`
  `test_a_private_recording_is_not_told_about_companies_and_gets_no_tag`
- The app token is the owner's, so a Private recording is answered too. The
  MCP token gets 403 here, as on every route under `/api/v1/`.
  `test_result_gives_the_app_the_lines_and_points_of_its_own_recording`

### `PATCH /api/v1/recordings/{client_id}`

Body `{"mode": "work"}` or `{"mode": "private"}`. Answers the same shape as
`GET`. Turning Work to Private removes what the recording added to memory.
With `PRIVATE_PROCESSING=off`, the default, it also removes the transcript,
the points and the title, and the answer has `status` `unprocessed`.
`test_work_turned_private_loses_what_processing_added`

Setting `work` here is the owner saying "this is work", exactly like the
decision `work` below: the opening check does not run on that recording.
`test_the_mode_switch_answers_too`

That holds for a Private recording the server kept `unprocessed` too, such as
a sound file an app brought in, which always arrives Private. Switched to
Work it answers `queued` and is processed. From then on the decision
`transcribe` is 409 `not_private`.
`test_switching_a_kept_private_recording_to_work_processes_it`

### `POST /api/v1/recordings/{client_id}/decision`

The owner's answer for a recording that is `waiting` or `unprocessed`. Body:

```json
{"decision": "work"}
```

| `decision` | What happens | Answer |
|---|---|---|
| `work` | Processed as Work. The opening check never runs on this recording again, also when its points are made again. | 200, the `GET` shape, `status` `queued` |
| `private` | Becomes Private. With `PRIVATE_PROCESSING=off` it is kept and not processed. | 200, the `GET` shape, `status` `unprocessed` |
| `transcribe` | Only for a Private recording: "Transcribe for my eyes only". It gets a transcript and points, stays Private, and never reaches memory, Slack or the MCP. | 200, the `GET` shape, `status` `queued` |
| `delete` | The same as `DELETE` | 204, no body |

- Any other body is 400. An unknown or deleted id is 404.
- 409 `no_sound`: `work` or `transcribe` was asked for a recording whose
  sound has already been removed. Nothing is left to process. `private` and
  `delete` still work.
- 409 `not_private`: `transcribe` was asked for a Work recording.
- A decision can be sent in any state, and sending the same one twice is
  harmless. `work` on a recording that is already `done` changes nothing.
- The MCP token gets 403, as on every route under `/api/v1/`.

`test_the_owner_says_work_and_the_check_never_runs_again`
`test_the_owner_says_private_and_it_stays_unprocessed`
`test_transcribe_for_my_eyes_only` `test_the_owner_says_delete`
`test_decision_rules`

### `DELETE /api/v1/recordings/{client_id}`

204. The sound, the words, the points and the facts are removed, also while
the recording is being worked on. An unknown id is 404, and so is a second
delete of the same id, so an app treats 404 as done.

### `POST /api/v1/forget`

Body `{"from": "<time>", "to": "<time>"}`. Removes that stretch from every
recording that overlaps it, and from any that arrives later.

```json
{"recordings_changed": 2}
```

A stretch may cover at most 24 hours. Longer is 400 `window_too_long`.
`test_forget_refuses_more_than_a_day`

### `PUT /api/v1/recordings/{client_id}/speakers/{label}`

One change to one voice of a recording. `label` is a `label` from `speakers`
in the result. The body is one of:

| Body | What it does |
|---|---|
| `{"name": "Nadia"}` | A name on this recording only. It adds nobody to memory. `{"name": null}` takes it off. |
| `{"name": "Omar Farouk", "remember": true}` | This voice is that person, who is added to memory if new, and their voice is remembered. |
| `{"person_id": 3, "remember": true}` | This voice is that person. `remember` false links it and keeps no sample. |
| `{"me": true, "remember": true}` | This voice is the owner. `remember` false links it and keeps no sample. |
| `{"confirm": true}` | Yes to a guess. The voice gets the person's name and one more sample of it is kept, when the sound is still there. |
| `{"confirm": false}` | No to a guess, or to a name a remembered voice gave. The person is never proposed for this voice again. On a voice the owner linked, it takes the link off and removes a sample the voice gave. |

- `remember` measures the voice now, from the stored sound, and keeps one
  sample. It works on a Work recording that nothing holds and whose sound is
  still there. A sample is numbers, never sound. At most five are kept per
  person for each kind of track, and the newest win.
- A typed name always wins. Typing over a linked voice takes the link off and
  removes a sample that voice gave.
- After a sample is kept, finished Work recordings that still have their
  sound are looked at again in the background. They stay `done` meanwhile.
  A voice the owner named is never touched.
- The answer is 200 with the full shape of `GET …/result`.

| Status | `code` | When |
|---|---|---|
| 400 | `bad_request` | The body is none of the above, a name is longer than 60 characters or is not a name |
| 404 | `not_found` | No such recording, no such `label` in it, or no such person |
| 409 | `not_work` | `remember` on a recording that is Private, `waiting` or `unprocessed` |
| 409 | `no_sound` | `remember` after the sound was removed. Nothing is changed. |
| 409 | `too_short` | There is too little of this voice on its own. The voice keeps the link and no sample. |
| 409 | `mixed_voice` | The voice sounds like more than one person. The voice keeps the link and no sample. |
| 409 | `no_guess` | `confirm` on a voice that has no guess and no link to answer |
| 409 | `voices_off` | `remember` while the server runs with `VOICES=off` |
| 409 | `changed` | The recording changed while the voice was measured. Ask again. |
| 503 | `speech_unavailable` | The speech service did not answer. The voice keeps the link and no sample. |

`test_the_speaker_route_checks_who_asks_and_what_is_sent`
`test_remember_needs_sound_and_enough_of_the_voice`
`test_yes_to_a_guess_names_the_voice_and_keeps_a_sample`
`test_no_to_a_guess_is_remembered_and_the_pair_is_never_proposed_again`

### `GET /api/v1/people`

The people the owner approved, for the list an app offers when a voice is
named:

```json
{"people": [{"id": 3, "name": "Omar Farouk", "me": false, "voice_samples": 2}]}
```

`me` is true for the one person who is the owner. `voice_samples` is how many
samples of their voice are remembered. The samples themselves are never sent.
`test_the_people_route_lists_approved_people_and_how_many_samples`

### `GET /api/v1/companies`

The owner's companies, by name, for a list to pick from:

```json
{"companies": [{"id": 2, "name": "Quillon Labs", "aliases": ["Quillon"],
                "note": "Makes Falcon and Kestrel.", "recordings": 2, "words": 1}]}
```

- `aliases` are the other names it goes by. `note` is what the owner typed
  about it, an empty string when there is none.
- `recordings` counts the Work recordings that cover it, `words` the taught
  words that belong to it.
- An empty list means the owner has no companies. Then no point carries one
  and an app shows nothing about companies.
- Companies are added, changed and removed on the web page only.
  `test_the_apps_can_list_the_companies`

### `PUT /api/v1/recordings/{client_id}/company`

All of a recording belongs to one company, or to none. Body:

```json
{"company_id": 2}
```

`company_id` is an `id` from the list above, or `null` for "no company". The
key must be there. Every point and every fact of the recording gets that
company, and it stays when the points are made again.

### `PUT /api/v1/recordings/{client_id}/points/{point_id}/company`

One point is about another company than the model thought. Same body. The
choice is kept on the lines the point came from, so it also stays when the
points are made again and worded differently. A point set by hand wins over
the choice for the whole recording.

Both calls answer 200 with the full shape of `GET …/result`, so the app can
redraw from the answer.

| Status | `code` | When |
|---|---|---|
| 400 | `bad_request` | `company_id` is missing, not a number or null, or not one of the owner's companies |
| 404 | `not_found` | No such recording, or no such point in that recording |
| 409 | `not_work` | The recording is Private, `waiting` or `unprocessed` |

`test_a_corrected_point_keeps_its_company_when_the_points_are_made_again`
`test_the_whole_recording_can_be_given_to_one_company`
`test_setting_a_company_is_checked`

### `POST /api/v1/recordings/{client_id}/cuts`

Cuts a stretch out of a recording. The body is a time range from the start
of the recording, or a range of line numbers:

```json
{"start_ms": 754000, "end_ms": 905000}
{"from_line": 41, "to_line": 58}
```

A cut hides, it does not delete. The lines whose middle lies in the range
leave the result, the notes that are exported, search, and everything the
MCP gives. Points that came from a cut line are removed at once, and facts in
memory that came from one are hidden with it. The sound file is not touched:
it stays whole until the owner deletes the recording or its retention ends.

- No model runs because of a cut. The title and the points that are left
  were written before it, so `points_stale` turns true and stays true until
  the points are made again.
- Cuts that touch or overlap become one. A recording holds at most 200.
- A time range is clipped to the length of the recording and must be at
  least 200 ms long.
- The answer is 200 with the full shape of `GET …/result`. Its `cuts` lists
  each cut: `{"id": 7, "start_ms": 754000, "end_ms": 905000, "lines": 18}`.

| Status | `code` | When |
|---|---|---|
| 400 | `bad_request` | The body is neither shape, the range is empty or too short, or there are 200 cuts already |
| 404 | `not_found` | No such recording |
| 409 | `busy` | The recording is not `done` or `failed` |

`test_a_cut_takes_the_part_out_of_everything_that_reads_the_recording`
`test_cuts_are_given_in_time_too_and_join_when_they_touch`

### `DELETE /api/v1/recordings/{client_id}/cuts/{cut_id}`

Puts a cut part back. Its lines and the facts from them show again. A point
that was removed with the cut does not come back by itself: `points_stale`
is true, and making the points again writes them from the whole transcript.
The answer is 200 with the full shape of `GET …/result`.

`test_a_cut_can_be_taken_back`
`test_memory_from_a_cut_part_is_out_and_comes_back_with_it`

### `POST /api/v1/recordings/{client_id}/again`

Runs one part of the work again. `what` says which:

```json
{"what": "points"}
{"what": "points", "company": 2}
{"what": "speakers"}
{"what": "speakers", "speakers": {"mic": 2, "app": 1}}
{"what": "transcript", "language": "ar", "speakers": {"mic": 2}}
```

| `what` | What happens | The sound is heard again |
|---|---|---|
| `points` | The title and the points are written again from the transcript as it stands, without the cut parts. `company` first gives the whole recording to one company, by id, or to none with `"none"`. | No |
| `speakers`, no number | The voices are compared with the remembered ones again. | No |
| `speakers` with `speakers` | That many people are told apart on each named track. | Yes |
| `transcript` | New lines are written. `language` is a two or three letter code for one language, or `"auto"` for whatever each piece is in. `speakers` may be given too. | Yes |

- Hearing the sound again replaces the lines. Fixes typed into lines are
  lost. A name typed for a voice stays where the same voice is found again.
  What this recording added to memory is removed and made again. Cuts stay
  and are applied to the new lines.
- `language` and `speakers` are kept with the recording and used each time
  it is heard, until they are changed. The result shows them as `language`
  and `speaker_counts`. A track's number is taken away with `null`.
- A number of speakers is 1 to 8.
- The answer is 200 with the shape of `GET /api/v1/recordings/{client_id}`.
  The status is `queued` when a model has work to do.

| Status | `code` | When |
|---|---|---|
| 400 | `bad_request` | `what`, `language` or `speakers` is not as above |
| 404 | `not_found` | No such recording |
| 409 | `busy` | The recording is not `done` or `failed` |
| 409 | `held` | The recording waits for the owner's answer on work or personal |
| 409 | `no_sound` | The sound was removed, so it cannot be heard again |
| 409 | `not_work` | `speakers` on a recording that is Private, `waiting` or `unprocessed` |

`test_points_made_again_do_not_see_the_cut_part`
`test_hearing_again_takes_the_language_and_the_number_of_people`
`test_speakers_again_without_a_number_hears_nothing_again`
`test_again_says_no_to_what_it_cannot_do`

## Companies and teaching

The owner keeps a list of companies and can say what a word, a company or a
person means. All of it is the owner's own data, typed on the web page. No
company name is in the code.

**Who gets a company.** Only a Work recording that is not held. Each point
and each fact carries one company or none, and a recording shows the set of
its points' companies. Private, `waiting` and `unprocessed` recordings carry
none, and a Work recording that turns Private loses its companies.
`test_work_turned_private_loses_its_tags`
`test_a_waiting_recording_cannot_be_tagged_and_is_not_counted`

**Who decides.** In this order:

1. The owner's choice for a point, kept on its lines.
2. The owner's choice for the whole recording, also when it is "no company".
3. The model's proposal, accepted only when it is exactly a name or another
   name from the owner's list, whatever the case. Anything else is no company.
   `test_anything_that_is_not_exactly_a_name_from_the_list_is_no_company`

A fact follows the point made from its line. Without such a point it keeps
the model's proposal, checked the same way.
`test_a_fact_takes_the_company_of_the_point_made_from_its_line`

**What a model is told.** One question writes the points and proposes their
companies. It gets:

- the list of companies with their other names and notes, because it has to
  choose from that list;
- the taught words that belong to all companies, and the words of a company
  only when that company is recognised in the recording: its name, another
  name or one of its words was said, or the owner gave the recording or a
  line to it;
- the note on a person only when that person was named and has been approved.

It never gets a fact, of any company. The question that proposes facts gets
the company names and other names only, no note and no meaning, so nothing
the owner typed can come back as a fact. A Private recording that is
transcribed for the owner's eyes gets none of this.
`test_points_are_written_with_the_notes_of_the_companies_in_the_recording_only`
`test_the_memory_question_sees_names_but_no_note_and_no_meaning`
`test_no_fact_is_ever_part_of_a_context`

**Meanings.** A word holds a meaning and belongs to one company or to all. A
company and a person each hold a note. Only the owner writes these. A model
may propose that a name is unknown, as before, and never writes a meaning.
The rules for remembered facts are unchanged: sensitive topics are dropped
or wait for review, whatever a note says.
`test_a_model_never_writes_a_meaning`
`test_the_sensitive_filter_is_the_same_with_companies`

**Spelling help.** The speech model's hot words are the approved people, the
taught words, and now the company names and their other names.
`test_spelling_help_includes_companies_and_their_other_names`

**After teaching.** Old points are never changed silently. A recording whose
transcript holds something taught after its points were made says so on its
page and offers "Make points again".
`test_after_teaching_the_page_offers_to_make_the_points_again`

**Removing a company** takes its tags off points, facts and recordings. Its
words become words for all companies or are removed too, as the owner
chooses. Recordings are not touched. Delete and forget remove everything as
before, the owner's choices on lines included.
`test_removing_a_company_removes_its_tags_and_never_a_recording`
`test_delete_and_forget_still_remove_everything`

## Voices

The rule, kept in code: a voice is remembered only when the owner names a
person and chooses to remember their voice. Nobody else is profiled. Nothing
comes from a Private recording or one that waits for an answer. What is
remembered stays in the server's database, never reaches the MCP or Slack,
and each sample can be removed. How a match is decided and what was measured
is in [voices.md](voices.md).

Each entry of `speakers` in the result:

| Field | Meaning |
|---|---|
| `label` | The voice's id inside this recording, for the `PUT` above. One person heard on both tracks of a call is one entry. |
| `name` | What to show. The same text as `speaker` on that person's lines. |
| `person_id` | The person this voice is linked to, or null. Null too when the owner typed a name over it. |
| `me` | True when this voice is the owner: linked to them, or the one voice on the microphone of a call while the owner's voice is not remembered. |
| `match` | `owner`: the owner said who it is. `voice`: a remembered voice named it. `guess`: a weak match waits for an answer. `no`: the owner said no. null: nothing is known. |
| `guess` | `{"person_id", "name"}` while `match` is `guess`, else null. `name` is "you" when the guess is the owner. Show it as a question, never as the name. |
| `remembered` | True when this voice gave a sample that is still kept. |

What an app shows:

| State | Show | Offer |
|---|---|---|
| `match` null | `name`, editable | "This is me" when no entry has `me`, and after a name is typed, "Remember voice" |
| `match` `guess` | `name` and "Sounds like {guess.name}?" | Yes (`confirm` true), No (`confirm` false) |
| `match` `voice` | `name`, marked as found by voice | "Not them" (`confirm` false) |
| `match` `owner` | `name`, and "voice remembered" when `remembered` | "Remember voice" when not `remembered` |

Wherever a voice can be remembered, show this line: "Only remember a voice
when that person agrees."

A recording that is Private, `waiting` or `unprocessed` has plain names only:
`person_id` and `guess` are null and `remembered` is false.
`test_a_private_recording_is_never_matched_and_gives_no_sample`

## What is not processed

Two settings of the server decide this. An app cannot change them. It sees
their effect in `status`.

**`PRIVATE_PROCESSING`**, `off` by default, or `full`.
With `off`, a recording that arrives as Private, or is turned Private, is
stored and nothing else: no transcript, no points, no memory, nothing in the
MCP or Slack. Its `status` is `unprocessed`. The owner can ask for a
transcript of one recording with the decision `transcribe`, or delete it.
With `full`, a Private recording gets a transcript and points for the owner
only, as before this setting existed. A Private recording that a server has
already processed keeps what it has when the setting changes.
`test_an_older_database_keeps_its_private_transcripts`

**`PERSONAL_CHECK`**, `on` by default, or `off`.
Before a Work recording is processed, the server transcribes only its
opening (the first 90 seconds of each track, `OPENING_SECONDS`) and asks the
language model one question: work, personal, or can't tell.

- Work: the recording is processed as usual.
- Personal, or can't tell: nothing from the opening is kept. The recording
  gets `status` `waiting` with `reason` `personal` or `unsure`, and waits for
  a decision.
- The check fails (the speech service or the model is down): it is retried
  like any other step, and after the last try the recording is `waiting`
  with `reason` `unsure` and an `error`. It is never processed unchecked and
  never dropped.
- Only an answer that is exactly "work" passes. Anything else the model says
  counts as can't tell.

The check runs once. After it passed, or after the owner said `work`, the
recording is never checked again.

A recording that waits loses its sound after `AUDIO_DAYS` like any other,
unless the owner keeps it. Delete and forget work in every one of these
states, also while the opening is being checked.

`test_a_personal_opening_stops_before_anything_is_kept`
`test_anything_but_a_clear_work_waits`
`test_a_failing_check_is_retried_and_then_waits_for_an_answer`
`test_delete_while_the_opening_is_being_heard`
`test_the_sound_of_a_recording_that_waits_goes_like_any_other`

### What an app shows

| `status` | `reason` | One line for the person | Buttons |
|---|---|---|---|
| `waiting` | `personal` | This sounds personal, so it was not processed. | Process as Work (`work`), Keep as Private (`private`), Delete (`delete`) |
| `waiting` | `unsure` | Couldn't tell if this is work. | the same three |
| `unprocessed` | null | This is Private, so it was not processed. | Transcribe for my eyes only (`transcribe`), Delete (`delete`) |

Under an `unprocessed` recording an app also says where the other answer
goes: the Work and Private switch. Switched to Work, the recording is
processed. That switch is the only control for it, so there is no "Process
as Work" button on this card.

## The web page

- A recording's page is `{server}/recordings/{client_id}`. The Android app
  opens that address. It asks for a sign-in with the app token the first
  time, then goes on to the recording that was asked for.
  `test_a_link_to_a_recording_survives_signing_in`
- The pairing code is shown at `{server}/pair`, only after a button press.
- A recording's page lists its voices. A name can be typed, a guess answered
  and a voice remembered there. The Memory page, `{server}/people`, lists each
  remembered sample under its person with the recording it came from, its
  track and its length, with Remove for one sample and "Forget this voice"
  for all of them. Removing the last sample takes the names that voice gave
  off other recordings.
  `test_the_people_page_lists_each_sample_and_removes_them`
- Companies are kept at `{server}/companies`. Words with their meaning and
  company are at `{server}/words`, people with their note at
  `{server}/people`. The list of recordings, the search, Memory and Words
  each take `?company=<id>` and then show that company only. On a recording's
  page, selecting a word in the transcript offers "Teach this" in place.
  `test_the_list_and_search_can_show_one_company`

### Pairing

The QR code holds this JSON, with no spaces:

```json
{"url":"https://your-server.example","token":"<app token>"}
```

The same page offers a link for a phone that is showing the page itself:

```
akroa://pair?url=https%3A%2F%2Fyour-server.example&token=<app token>
```

A tapped link opens the Android app with the address and the token filled
in. The app never saves them by itself: the person reads the address and
presses Save. A link is something any web page can show, so it must not be
able to point a phone at another server on its own.

`url` is the address the devices should use. The server takes it from the
`PUBLIC_URL` setting, or from the address the page was opened with.
`test_the_pairing_code_holds_the_address_and_the_token_in_the_shape_android_reads`

## The MCP

`POST {server}/mcp/` with `Authorization: Bearer <mcp token>`, JSON-RPC as in
the Model Context Protocol, streamable HTTP without sessions. The token can
only read, and only Work recordings that are done. A recording that is
`waiting` or `unprocessed` does not exist for it.
`test_the_mcp_never_sees_a_waiting_or_unprocessed_recording`

Tools: `list_recordings`, `get_recording`, `get_transcript`, `search`,
`list_people`, `get_person`, `list_facts`, `list_words`, `list_companies`.

How to link Claude Code, the Claude desktop app or another client is in
[connect.md](connect.md). The web page's Connect page shows the same commands
with the address filled in. It carries no token until the owner asks, and
the part for Claude never carries the app token.
`test_the_connect_page_shows_the_commands_and_never_a_token`
`test_the_commands_come_with_their_token_only_when_asked`
`test_every_route_of_the_api_has_its_line_on_the_connect_page`

Companies in the MCP:

- `list_companies` answers `{"companies": [{"name", "also_called", "note",
  "recordings", "words"}]}`. `recordings` counts only what this token may read.
- `list_recordings`, `search`, `list_people`, `list_facts` and `list_words`
  take an optional `company`: a name or another name from that list. An
  unknown one is a tool error that points to `list_companies`.
  `list_people` with a company lists the people who have a kept fact of it.
- A recording carries `companies`, a list of names. Each point of
  `get_recording` and each fact carries `company`, a name or null.
- `list_people` and `get_person` carry the owner's `note` on the person. `get_person`
  answers `{"person": {"name", "role", "note"}, "facts": [...]}`. At the top of every
  answer `note` is the warning that the text is recorded speech, and nothing a tool
  returns takes its place.
  `test_the_warning_is_at_the_top_of_every_answer`
- `search` answers `{"matched", "hits", "points", "recordings"}`. `hits` are transcript
  lines, `points` are summary points and `recordings` are titles that hold every word.
  When no line holds every word, `hits` are the lines that hold the most of them, best
  first, and `matched` is `"some words"` where it is `"every word"` otherwise.
  `test_a_question_no_line_holds_whole_still_finds_its_lines`
  `test_search_reads_the_points_and_the_titles_too`
- `list_words` answers objects, `{"word", "meaning", "company"}`, where it
  answered plain strings before. `meaning` and `company` are null when the
  owner gave none.

`test_the_mcp_lists_companies_and_filters_by_them`

Voices in the MCP: a speaker is a name and nothing more. A guess is not
shown, and no tool says how a name was found or that a voice is remembered.
`test_a_weak_match_is_a_guess_and_never_a_name`

The app token is refused here with 403, and the MCP token is refused by the
API with 403.
