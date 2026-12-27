# SPDX-License-Identifier: LicenseRef-Akroa
"""The call heard a second time through the microphone. Made-up lines only."""
from app import echo


def line(start, end, track, speaker, text, failed=False):
    return (int(start * 1000), int(end * 1000), track, f"{track}:{speaker}", text, failed)


def texts(found):
    return [(f[3], f[4]) for f in found]


CALL = [
    line(10, 16, "app", "S0", "So the delivery moves to Thursday and the invoice goes out the week after."),
    line(20, 27, "app", "S0", "I spoke to the warehouse and they can hold the pallets until Friday morning."),
    line(30, 36, "app", "S0", "Can you send me the signed copy before the end of the day please."),
    line(40, 47, "app", "S0", "We should also check the price list because two of the lines changed."),
]


def test_the_call_heard_again_by_the_microphone_is_dropped_and_the_room_is_kept():
    found = sorted(CALL + [
        # The same words, a little late and a little wrong, as a quiet copy comes out.
        line(10.2, 16.1, "mic", "S1", "So the delivery moves to Thursday and the invoice goes at the week after."),
        line(20.3, 27.2, "mic", "S1", "I spoke to the warehouse and they can hold the palettes until Friday morning."),
        line(30.1, 36.3, "mic", "S1", "Can you send me the signed copy before the end of the day."),
        # Somebody in the room answers once the call is quiet.
        line(37, 39, "mic", "S0", "Yes, I will send it in an hour."),
    ])
    out = echo.tidy(found)
    assert texts(out.lines) == texts(CALL[:3]) + [("mic:S0", "Yes, I will send it in an hour.")] + texts(CALL[3:])
    assert out.dropped == 3 and out.trimmed == 0


def test_a_voice_that_is_mostly_the_call_loses_its_garbled_copies_too():
    """A quiet copy is often heard wrong. Once a microphone voice is known to
    be the call, what it says while the call talks is not kept, whatever the words."""
    found = sorted(CALL + [
        line(10.2, 16.1, "mic", "S1", "So the delivery moves to Thursday and the invoice goes out the week after."),
        line(20.3, 27.2, "mic", "S1", "I spoke to the warehouse and they can hold the pallets until Friday morning."),
        line(30.1, 36.3, "mic", "S1", "Can you send me the signed copy before the end of the day please."),
        line(40.2, 47.1, "mic", "S1", "We showed all the rice lit cause to offer wines hanged."),
        line(41, 43, "mic", "S0", "No, only one of them changed."),            # the owner talks over the call
    ])
    out = echo.tidy(found)
    assert [f[4] for f in out.lines if f[2] == "mic"] == ["No, only one of them changed."]
    assert out.dropped == 4


def test_people_in_the_room_who_talk_over_the_call_are_kept():
    found = sorted(CALL + [
        line(11, 15, "mic", "S0", "Thursday is too late for us, make it Tuesday."),
        line(21, 26, "mic", "S0", "They told me something else on the phone this morning."),
        line(31, 35, "mic", "S0", "I already sent it, check your inbox again."),
    ])
    out = echo.tidy(found)
    assert len(out.lines) == len(found) and out.dropped == 0


def test_a_short_word_is_only_dropped_when_the_call_says_it_at_that_moment():
    found = sorted([
        line(10, 11, "app", "S0", "Okay."),
        line(10.1, 11.1, "mic", "S1", "Okay."),                 # the copy
        line(30, 36, "app", "S0", "Okay then, we will talk again on Monday at nine."),
        line(50, 51, "mic", "S0", "Okay."),                     # the room, nobody on the call is talking
    ])
    out = echo.tidy(found)
    assert texts(out.lines) == [("app:S0", "Okay."), ("app:S0", "Okay then, we will talk again on Monday at nine."), ("mic:S0", "Okay.")]


def test_the_calls_words_at_the_start_of_a_real_line_are_cut_off():
    found = sorted([
        line(10, 14, "app", "S0", "Right, the green crates go on the top shelf."),
        line(10.1, 20, "mic", "S0", "Right, the green crates go on the top shelf. Then the forklift needs a new battery, I can order one."),
    ])
    out = echo.tidy(found)
    assert out.lines[1][4] == "Then the forklift needs a new battery, I can order one." and out.trimmed == 1
    assert out.lines[1][:4] == found[1][:4]         # the time and the voice stay as they were


def test_the_calls_words_at_the_end_of_a_real_line_are_cut_off():
    found = sorted([
        line(10, 16, "mic", "S0", "I think we can do that, can you send the file tonight"),
        line(13, 16, "app", "S0", "Can you send the file tonight?"),
    ])
    out = echo.tidy(found)
    assert out.lines[0][4] == "I think we can do that," and out.trimmed == 1


def test_nothing_is_touched_without_both_tracks_and_failed_lines_stay():
    room = [line(1, 5, "mic", "S0", "One two three four five six."), line(6, 9, "mic", "S1", "One two three four five six.")]
    assert echo.tidy(room).lines == room
    found = sorted(CALL[:1] + [line(10.2, 16.1, "mic", "S1", "[ERROR: this part could not be transcribed]", failed=True)])
    assert len(echo.tidy(found).lines) == 2


def test_arabic_is_compared_like_any_other_words():
    found = sorted([
        line(10, 16, "app", "S0", "هنبعت العرض النهائي يوم الاتنين بعد الاجتماع مع الفريق"),
        line(10.2, 16.2, "mic", "S1", "هنبعت العرض النهائي يوم الاتنين بعد الاجتماع مع الفريق"),
        line(18, 21, "mic", "S0", "تمام، هستنى العرض يوم الاتنين"),
    ])
    out = echo.tidy(found)
    assert [f[3] for f in out.lines] == ["app:S0", "mic:S0"]
