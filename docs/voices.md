# Voices: who speaks, and who it is

Two questions, answered by two different pieces.

1. **Who speaks when.** The speech service splits each track into speakers.
   It gives them numbers, not names.
2. **Who it is.** The Akroa server compares a speaker with the voices its
   owner chose to remember, and names them, asks, or leaves them as
   "Speaker 1".

The rule for the second one is the owner's, and the code holds it: a voice is
remembered only when the owner names a person and chooses to remember their
voice. Nobody else is profiled. Nothing comes from a personal or Private
recording. What is remembered stays on the owner's own machine, never reaches
the MCP or Slack, and can be deleted one voice at a time.

## How a match is decided

- The speech service makes a voice vector for a speaker from up to 90 seconds
  of the stretches where nobody else on that track talks.
- Every vector carries two numbers: how it scores against 100 public voices
  heard the same way, on a microphone or through a call. With them a score
  means the same on every sound path. The reason is measured below.
- A speaker gets a name at a score of 5.0 or more, when that is at least 1.0
  ahead of the next remembered person and the speaker has 3 seconds of speech.
- From 3.0 the owner is asked "is this Dana?". Below that the speaker stays
  unnamed.
- One remembered person is named once in a recording. A second speaker who
  matches the same person becomes a question.
- A speaker on the microphone track and one on the call track are one person
  when they talk at the same moments, or when their two vectors match.
- A speaker whose sound holds two different voices is never remembered and
  never named without asking. The splitter sometimes takes two similar voices
  at one microphone for one person, see below.
- The microphone is never assumed to be the owner once the owner's own voice
  is remembered. Before that, a lone voice on the microphone of a call is
  shown as "Me", which is a default and nothing more.

## What was measured

All sound is openly licensed: LibriSpeech (CC BY 4.0) and LibriVox recordings
in Arabic (public domain). Nobody's own recordings were used. The readers in
the public-voice set (LibriSpeech dev-clean and ten Arabic readers) are
different people from the readers the method was tested on (LibriSpeech
test-clean and nine other Arabic readers), except where a line says otherwise.

Read speech stitched into conversations is easier than a real meeting. Treat
every figure as the best case.

### Splitting a track into speakers

44 four-minute talks, 2 to 6 people. Share of speech time given to the wrong
speaker, with a quarter of a second of slack at each change of speaker.

| Talk | Older splitter | Nemotron |
|---|---|---|
| 2 people, clean | 37.8% | 0.0% |
| 3 people, clean | 19.2% | 0.0% |
| 3 people, room echo | 36.7% | 0.0% |
| 3 people, call at 16 kHz | 22.7% | 0.0% |
| 3 people, call at 8 kHz | 32.4% | 3.0% |
| 3 people, overlapping talk | 32.3% | 0.0% |
| 4 people, short replies | 23.6% | 0.1% |
| 2 similar voices | 31.2% | 0.0% |
| 6 people | 19.6% | 0.0% |
| 3 people, Arabic | 27.7% | 0.0% |
| 4 people, Arabic and English | 25.1% | 0.0% |
| All 44 | 28.1% | 0.3% |

The older splitter found the right number of people in none of the 44 talks.
It invents 4 to 9 extra speakers per talk. Nemotron found the right number in
43. Nemotron misses 5.5% of speech and the older one 4.4%. On a real
60-second meeting excerpt (AMI, four people) the older splitter gave 14.5% of
speech to the wrong speaker and Nemotron 0.2%.

### Why scores are put on one scale

With raw scores and one cut-off, a profile and a test that both come through
an 8 kHz call name a stranger in 13.5% of tries, and the closest-sounding
stranger in 58%. Raise the cut-off until that stops, and a person remembered
on a microphone is no longer recognised on a call. Measuring every vector
against public voices on its own sound path removes the difference.

### Naming, on single speakers

Three remembered people drawn at random, each from one minute of speech. Every
other voice is a stranger. Shares of tries, at the scores above.

| Remembered on, heard on | Speech heard | Named right | Asked | Stranger named |
|---|---|---|---|---|
| Microphone, microphone | 60 s | 100% | 0% | 0.74% |
| Microphone, call at 16 kHz | 60 s | 100% | 0% | 0.52% |
| Microphone, call at 8 kHz | 60 s | 82.7% | 16.0% | 0.12% |
| Call at 8 kHz, call at 8 kHz | 60 s | 94.8% | 5.2% | 0.25% |
| Microphone, microphone | 3 s | 93.6% | 5.8% | 0.34% |
| Microphone, call at 8 kHz | 3 s | 47.4% | 30.1% | 0.02% |
| Arabic, microphone, microphone | 60 s | 100% | 0% | 0% |
| Arabic, microphone, call at 8 kHz | 60 s | 73.5% | 26.5% | 0% |

A remembered person was given another remembered person's name in 0.07% of
tries at worst, on three-second pieces, and in none on longer speech.

The strangers who get named are a few pairs of people who sound alike. Of
2,070 pairs of different readers, 5 score 5.0 or more, and the closest pair
scores 9.5. The weakest match of a reader with themself is 5.4, and the
middle one 12.3. No cut-off separates them all, which is why a name can be
corrected with one click and why a correction is never overruled.

The Arabic rows rest on six readers.

### Naming, in whole two-track meetings

64 three-minute meetings: a microphone track and a call track, speakers found
by Nemotron, people remembered from one clean 20-second sample each. Shares
of talk time.

| Case | People listed, real | Named right | Named wrong | Asked, right person | Left unnamed |
|---|---|---|---|---|---|
| Two at the microphone, one on the call | 3.0, 3 | 96.6% | 0% | 3.4% | 0% |
| Same, the call leaks into the microphone | 3.0, 3 | 100% | 0% | 0% | 0% |
| Same, in Arabic | 3.0, 3 | 93.8% | 0% | 6.2% | 0% |
| Three on one microphone, one not remembered | 3.1, 3 | 71.5% | 0% | 0% | 28.5%, the stranger |
| Same, in Arabic | 3.0, 3 | 60.1% | 0% | 3.6% | 36.3%, the stranger |
| A stranger at the laptop, the owner away | 3.0, 3 | 64.4% | 0% | 0% | 35.6%, the stranger |
| The owner heard on both tracks | 2.0, 2 | 100% | 0% | 0% | 0% |
| Three on an 8 kHz call, two not remembered | 3.8, 4 | 61.3% | 0% | 0% | 38.6% |

No meeting had a wrong name, and nobody was asked about the wrong person. The
stranger at the laptop was never taken for the owner. In the last case 6.1%
of talk time belongs to a remembered person who was left unnamed.

Some Arabic readers in these meetings are also in the public-voice set. For
those the reader's own two vectors were left out of the set when scoring.

These meetings were scored from the splitter's own frame-level output. The
server works from the transcript's lines, which are coarser. The next table
measures that path.

### Through the whole stack

The real Akroa server and its worker, the real speech service over HTTP,
and stand-ins for the two language models. Each case is six pairs of
meetings. The first meeting is uploaded as an app would, and the test then
does what the owner does: it names each voice and chooses to remember it.
A later three-minute meeting with other speech from the same people is
uploaded, and what the server shows by itself is scored. Shares of talk time,
with a quarter of a second left out around each change of speaker.

| Case | People listed, real | Named right | Named wrong | Asked, right person | Asked, wrong person | Remembered, left unnamed | Stranger, left unnamed | No line |
|---|---|---|---|---|---|---|---|---|
| Two at the microphone, one on the call | 3.0, 3 | 90.7% | 0% | 4.8% | 0% | 0% | 0% | 4.5% |
| Same, the call leaks into the microphone | 3.0, 3 | 97.3% | 0% | 0% | 0% | 0% | 0% | 2.7% |
| Same, many short replies | 3.0, 3 | 95.4% | 0% | 0% | 0% | 0% | 0% | 4.6% |
| Same, in Arabic | 3.0, 3 | 96.6% | 0% | 0% | 0% | 0% | 0% | 3.4% |
| A room, three at one microphone, one a stranger | 3.0, 3 | 42.5% | 0% | 1.6% | 5.1% | 22.1% | 26.3% | 2.4% |
| A stranger at the laptop, the owner away | 3.2, 3 | 56.2% | 0% | 3.2% | 0% | 0% | 35.8% | 4.8% |
| An 8 kHz call, two of four remembered | 4.2, 4 | 35.6% | 0% | 5.3% | 0% | 0.9% | 51.5% | 6.7% |

None of the 42 meetings showed a wrong name. "No line" is speech the
transcript has no line for. In the room case two of the six first meetings
had two women at one microphone heard as one voice. The server refused to
remember that voice, so those two people stayed unnamed later, which is the
22.1%. The 5.1% is one stranger who sounds like a remembered person: the
server asked, and did not name.

### Two people heard as one

The splitter took two people for one in 3 of 36 built room talks with one
person near the microphone and one further away, all three with two voices
of the same sex. On a call's microphone track with the same two people it
did not happen in 24 meetings.

A voice remembered from such a speaker would be half someone else. So the
speech service cuts each speaker's sound into three-second pieces, sorts
them into the two groups that differ most, and scores the groups against
each other. Under 4.0 the server treats the speaker as two people.

| What was measured | Under 4.0 |
|---|---|
| One person, 57 voices, near and further away | 1 |
| Two people given as one, 30 pairs, 21 of the same sex | 30 |
| Speakers the splitter merged by itself, 4 | 4 |

With ten-second pieces the same check missed all four speakers the splitter
had merged, because one piece often holds both people.

### Not measured

- Real meetings with the owner's colleagues. No such sound was used.
- One person mixing Arabic and English. No open recording of that was found.
- More than one remembered sample per person. More samples raise both the
  share named right and the chance that a stranger is named.
- Whole AMI meetings. The download mirror was down. One 60-second excerpt was
  used.
- Full meeting length. The talks are three and four minutes long.
- Splitting a speaker that holds two people. The server only refuses to
  remember or name it. Its lines stay under one speaker.

## Cost

On a recent laptop with four threads, splitting takes 25 seconds per hour of
sound with Nemotron and 221 seconds with the older splitter. A voice vector
takes under a second per speaker.
