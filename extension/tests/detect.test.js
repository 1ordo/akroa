// SPDX-License-Identifier: LicenseRef-Akroa
// Run with: node --test extension/tests
const test = require("node:test");
const assert = require("node:assert/strict");
const detect = require("../src/detect.js");

/** A stand-in for a media element. */
function media({ paused = false, muted = false, volume = 1, tracks = ["live"] } = {}) {
  return {
    paused,
    muted,
    volume,
    srcObject: tracks === null ? null : { getAudioTracks: () => tracks.map((readyState) => ({ readyState, enabled: true })) },
  };
}

/** A stand-in for a document that holds these media elements and matches these selectors. */
function page(elements = [], present = []) {
  return {
    querySelectorAll: () => elements,
    querySelector: (selector) => (present.includes(selector) ? {} : null),
  };
}

test("only the meeting sites are meeting sites", () => {
  assert.equal(detect.serviceFor("https://meet.google.com/abc-defg-hij").id, "meet");
  assert.equal(detect.serviceFor("https://teams.microsoft.com/v2/").id, "teams");
  assert.equal(detect.serviceFor("https://teams.live.com/meet/123").id, "teams");
  assert.equal(detect.serviceFor("https://teams.cloud.microsoft/").id, "teams");
  assert.equal(detect.serviceFor("https://www.youtube.com/watch?v=1"), null);
  assert.equal(detect.serviceFor("https://meet.google.com.example.org/abc"), null, "a look-alike host");
  assert.equal(detect.serviceFor("https://example.org/?next=meet.google.com"), null);
  assert.equal(detect.serviceFor("http://meet.google.com/abc"), null, "not https");
  assert.equal(detect.serviceFor("chrome://extensions"), null);
  assert.equal(detect.serviceFor("not an address"), null);
});

test("a call is on when the page plays other people's live sound", () => {
  assert.equal(detect.inCall(page([media()]), "meet"), true);
  assert.equal(detect.inCall(page([media({ muted: true }), media()]), "teams"), true);
});

test("the waiting room is not a call", () => {
  // Your own preview: live, but muted.
  assert.equal(detect.inCall(page([media({ muted: true })]), "meet"), false);
  assert.equal(detect.inCall(page([]), "meet"), false);
});

test("a video file, a paused or ended stream is not a call", () => {
  assert.equal(detect.inCall(page([media({ tracks: null })]), "meet"), false, "a file has no stream");
  assert.equal(detect.inCall(page([media({ paused: true })]), "meet"), false);
  assert.equal(detect.inCall(page([media({ volume: 0 })]), "meet"), false);
  assert.equal(detect.inCall(page([media({ tracks: ["ended"] })]), "meet"), false);
  assert.equal(detect.inCall(page([media({ tracks: [] })]), "meet"), false, "a stream with picture only");
});

test("a hang-up control also counts, for the site it belongs to", () => {
  assert.equal(detect.inCall(page([], ["#hangup-button"]), "teams"), true);
  assert.equal(detect.inCall(page([], ["#hangup-button"]), "meet"), false);
});
