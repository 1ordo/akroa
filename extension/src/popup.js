// SPDX-License-Identifier: LicenseRef-Akroa
// The popup: what the toolbar button opens. It shows where things stand for
// the tab in front and carries the only Record button the extension has.
(function () {
  "use strict";

  const view = document.getElementById("view");
  const link = document.getElementById("link");
  let tab = null;
  let state = null;
  let ticking = null;
  let listening = null;

  function h(tag, attributes, ...children) {
    const element = document.createElement(tag);
    for (const [key, value] of Object.entries(attributes || {})) {
      if (key === "class") element.className = value;
      else if (key === "on") for (const [name, handler] of Object.entries(value)) element.addEventListener(name, handler);
      else if (value === true) element.setAttribute(key, "");
      else if (value !== false && value !== null && value !== undefined) element.setAttribute(key, value);
    }
    for (const child of children) {
      if (child === null || child === undefined || child === false) continue;
      element.append(child.nodeType ? child : document.createTextNode(String(child)));
    }
    return element;
  }

  function ask(message) {
    return chrome.runtime.sendMessage(message);
  }

  function clock(since) {
    const seconds = Math.max(0, Math.floor((Date.now() - since) / 1000));
    const minutes = Math.floor(seconds / 60);
    const pad = (n) => String(n).padStart(2, "0");
    return minutes >= 60
      ? Math.floor(minutes / 60) + ":" + pad(minutes % 60) + ":" + pad(seconds % 60)
      : pad(minutes) + ":" + pad(seconds % 60);
  }

  const REASONS = {
    unreachable: "Akroa isn't answering. Open the app on this Mac.",
    code: "The pairing code doesn't match the one in the app.",
    busy: "Akroa is already recording. Stop that recording first.",
    microphone: "The microphone isn't allowed yet. Press Record in Akroa once, allow it, then try again here.",
    "not-a-meeting": "This tab is not a Google Meet or Teams call.",
    off: "Akroa is off for this call.",
  };

  function modes(current, onPick) {
    const group = h("div", { class: "modes", role: "radiogroup", "aria-label": "Mode", "data-mode": current },
      h("span", { class: "thumb", "aria-hidden": "true" }));
    for (const [mode, label] of [["work", "Work"], ["private", "Private"]]) {
      group.append(h("button", {
        type: "button", role: "radio", "data-mode": mode, "aria-checked": String(mode === current),
        on: { click: () => {
          group.dataset.mode = mode;
          group.querySelectorAll("button").forEach((b) => b.setAttribute("aria-checked", String(b.dataset.mode === mode)));
          onPick(mode);
        } },
      }, label));
    }
    return group;
  }

  const MODE_NOTES = {
    work: "Work: its points can go to memory and to Claude.",
    private: "Private: kept for you, not transcribed. Nothing goes to memory or to Claude.",
  };

  // Each view is a function of the state. `problem` is a line to show in red.

  function pairView(problem) {
    const input = h("input", { type: "text", placeholder: "XXXXX-XXXXX-XXXXX-XXXXX", autocomplete: "off", spellcheck: "false", "aria-label": "Pairing code" });
    const save = async () => {
      if (!input.value.trim()) return;
      await ask({ type: "pair", code: input.value });
      refresh();
    };
    input.addEventListener("keydown", (event) => {
      if (event.key === "Enter") save();
    });
    return [
      h("h1", {}, "Pair with the Mac app"),
      h("p", {}, "In Akroa on this Mac, open Settings, then Browser. Turn the switch on and paste the pairing code here."),
      input,
      problem ? h("p", { class: "error" }, problem) : null,
      h("button", { type: "button", class: "go", on: { click: save } }, "Pair"),
      h("p", { class: "note" }, "The code stays in this browser. The link works on this Mac only."),
    ];
  }

  function appOffView() {
    return [
      h("h1", {}, "Akroa isn't answering"),
      h("p", {}, "Open Akroa on this Mac and check that Settings, Browser is switched on."),
      h("button", { type: "button", on: { click: refresh } }, "Try again"),
      h("button", { type: "button", class: "quiet", on: { click: unpair } }, "Use a different pairing code"),
    ];
  }

  function notMeetingView() {
    return [
      h("h1", {}, "Not a meeting tab"),
      h("p", {}, "Open a Google Meet or Microsoft Teams call, then press this button in that tab. Other tabs are never recorded."),
    ];
  }

  /** Said after a recording the app did not keep, so a drop is never silent. */
  function droppedNote() {
    if (!state.dropped) return null;
    const was = Math.max(1, Math.round(state.dropped.seconds));
    const least = state.dropped.minimum ? ", shorter than " + state.dropped.minimum : "";
    return h("p", { class: "note dropped" }, "Not kept: that recording was " + was + (was === 1 ? " second" : " seconds") + " long" + least + ".");
  }

  function readyView(problem) {
    let mode = state.mode === "private" ? "private" : "work";
    const note = h("p", { class: "note" }, MODE_NOTES[mode]);
    const record = h("button", { type: "button", class: "go", disabled: state.appRecording, on: { click: () => start(mode, record) } },
      h("span", { class: "shape", "aria-hidden": "true" }), "Record this call");
    return [
      h("div", { class: "row" },
        h("h1", {}, state.service.name),
        state.inCall ? h("span", { class: "tag work" }, "Call is on") : h("span", { class: "tag" }, "No call yet")),
      h("div", { class: "card" },
        h("span", { class: "label" }, "Record as"),
        modes(mode, (picked) => {
          mode = picked;
          note.textContent = MODE_NOTES[picked];
          ask({ type: "mode", mode: picked });
        }),
        note),
      state.appRecording ? h("p", { class: "error" }, REASONS.busy) : null,
      problem ? h("p", { class: "error" }, problem) : null,
      droppedNote(),
      record,
      h("p", { class: "note" }, "Records this tab's sound and your microphone. Other tabs and apps are not heard."),
      h("button", { type: "button", class: "quiet", on: { click: () => turnOff(true) } }, "Personal call: turn off for this call"),
    ];
  }

  function offView() {
    return [
      h("div", { class: "row" }, h("h1", {}, state.service.name), h("span", { class: "tag" }, "Off")),
      h("p", {}, "Off for this call. Nothing is recorded, and the button stays quiet until you leave this call."),
      droppedNote(),
      h("button", { type: "button", on: { click: () => turnOff(false) } }, "Turn back on"),
    ];
  }

  function recordingView() {
    const recording = state.recording;
    const service = serviceName(recording.service);
    const time = h("span", { class: "clock" }, clock(recording.startedAt));
    clearInterval(ticking);
    ticking = setInterval(() => {
      time.textContent = clock(recording.startedAt);
    }, 1000);
    const note = h("p", { class: "note" }, MODE_NOTES[recording.mode] || MODE_NOTES.work);
    const fill = h("span", { class: "fill" });
    const meter = h("div", { class: "meter", role: "meter", "aria-label": "Sound from the tab", "aria-valuemin": "0", "aria-valuemax": "100", "aria-valuenow": "0" }, fill);
    clearInterval(listening);
    listening = setInterval(async () => {
      const answer = await ask({ type: "level" }).catch(() => null);
      // From -60 dB, where digital sound is as good as silent, up to full level.
      const level = answer && answer.level > 0 ? Math.max(0, Math.min(1, 1 + (20 * Math.log10(answer.level)) / 60)) : 0;
      fill.style.transform = "scaleX(" + level.toFixed(3) + ")";
      meter.setAttribute("aria-valuenow", String(Math.round(level * 100)));
    }, 250);
    return [
      h("div", { class: "row" },
        h("span", { class: "live", "aria-hidden": "true" }),
        h("h1", {}, state.here ? "Recording " + service : "Recording " + service + " in another tab")),
      time,
      h("div", { class: "row" }, h("span", { class: "label" }, "Tab sound"), meter),
      h("div", { class: "card" },
        h("span", { class: "label" }, "Recorded as"),
        modes(recording.mode === "private" ? "private" : "work", (picked) => {
          note.textContent = MODE_NOTES[picked];
          ask({ type: "mode", mode: picked });
        }),
        note),
      h("button", { type: "button", class: "go stop", on: { click: stop } },
        h("span", { class: "shape", "aria-hidden": "true" }), "Stop"),
      state.here
        ? h("button", { type: "button", class: "quiet", on: { click: () => turnOff(true) } }, "Personal call: stop and keep it Private")
        : null,
    ];
  }

  function serviceName(id) {
    return id === "teams" ? "Microsoft Teams" : "Google Meet";
  }

  function render(problem) {
    clearInterval(ticking);
    clearInterval(listening);
    let parts;
    let tag = null;
    if (!state.paired) parts = pairView(problem);
    else if (state.wrongCode) parts = pairView(REASONS.code);
    else if (state.recording) parts = recordingView();
    else if (!state.reachable) parts = appOffView();
    else if (!state.service) parts = notMeetingView();
    else if (state.off) parts = offView();
    else parts = readyView(problem);

    if (state.paired && !state.wrongCode) {
      tag = state.reachable || state.recording ? ["Connected", "tag work"] : ["App is off", "tag amber"];
    }
    link.hidden = !tag;
    if (tag) {
      link.textContent = tag[0];
      link.className = tag[1];
    }
    view.replaceChildren(...parts.filter(Boolean));
  }

  async function refresh(problem) {
    state = await ask({ type: "status", tabId: tab.id, url: tab.url || null });
    render(typeof problem === "string" ? problem : null);
  }

  async function start(mode, button) {
    button.disabled = true;
    let answer;
    try {
      // The tab's sound can be asked for only here, after the toolbar button
      // was pressed on this tab.
      const streamId = await chrome.tabCapture.getMediaStreamId({ targetTabId: tab.id });
      answer = await ask({ type: "record", tabId: tab.id, streamId: streamId, service: state.service.id, mode: mode });
    } catch (error) {
      answer = { ok: false, why: String((error && error.message) || error) };
    }
    if (answer && answer.ok) return refresh();
    const why = (answer && answer.why) || "failed";
    return refresh(REASONS[why] || "The recording could not start: " + why);
  }

  async function stop() {
    await ask({ type: "stop" });
    // The recording is cleared once the app has said what became of it.
    setTimeout(refresh, 400);
    setTimeout(refresh, 1500);
  }

  async function turnOff(off) {
    await ask({ type: "off", tabId: tab.id, off: off });
    // A recording that was running is cleared once the tab's sound is let go.
    setTimeout(refresh, state.recording ? 400 : 0);
    if (state.recording) setTimeout(refresh, 1500);
  }

  async function unpair() {
    await ask({ type: "unpair" });
    refresh();
  }

  async function open() {
    const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
    tab = tabs[0];
    if (!tab) return;
    refresh();
  }

  open();
})();
