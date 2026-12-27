// SPDX-License-Identifier: LicenseRef-Akroa
// The extension's service worker. It remembers which meeting tabs have a call
// on and which one is being recorded, paints the badge, and passes the
// popup's buttons on. It never starts a recording by itself: the only way in
// is the "record" message, which the popup sends when Record is pressed.
//
// What it remembers lives in chrome.storage.session: memory only, gone when
// the browser closes, and holding no address or meeting name.
importScripts("detect.js", "link.js");

const ACCENT = "#d2381c";
const RED = "#c8412b";

async function load() {
  const saved = await chrome.storage.session.get(["tabs", "recording", "off", "dropped"]);
  // `off` holds the tabs where the owner said "not this call". `dropped` is the
  // last recording the app did not keep for being too short: tab and lengths.
  return { tabs: saved.tabs || {}, recording: saved.recording || null, off: saved.off || {}, dropped: saved.dropped || null };
}

async function paint(tabId, state) {
  let text = "";
  let color = ACCENT;
  if (state.recording && state.recording.tabId === tabId) {
    text = "REC";
    color = RED;
  } else if (state.tabs[tabId] && state.tabs[tabId].inCall && !state.off[tabId]) {
    text = "•";
  }
  try {
    await chrome.action.setBadgeBackgroundColor({ tabId: tabId, color: color });
    await chrome.action.setBadgeTextColor({ tabId: tabId, color: "#ffffff" });
    await chrome.action.setBadgeText({ tabId: tabId, text: text });
    await chrome.action.setTitle({
      tabId: tabId,
      title: text === "REC" ? "Akroa is recording this tab"
        : text ? "Akroa: a call is on. Press to record it."
        : state.off[tabId] ? "Akroa is off for this call" : "Akroa",
    });
  } catch (error) {
    // The tab is gone.
  }
}

async function hasOffscreen() {
  const contexts = await chrome.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] });
  return contexts.length > 0;
}

async function closeOffscreen() {
  if (await hasOffscreen()) await chrome.offscreen.closeDocument().catch(() => {});
}

async function forgetRecording(state) {
  const tabId = state.recording && state.recording.tabId;
  state.recording = null;
  await chrome.storage.session.set({ recording: null });
  if (tabId !== null && tabId !== undefined) await paint(tabId, state);
}

async function handle(message, sender) {
  const state = await load();

  switch (message.type) {
    // From the content script on a meeting site.
    case "call": {
      const service = AkroaDetect.serviceById(message.service);
      if (!sender.tab || !service) return { ok: false };
      state.tabs[sender.tab.id] = { service: service.id, inCall: message.inCall === true };
      // Leaving the page ends "not this call": the next call starts fresh.
      if (message.left === true && state.off[sender.tab.id]) {
        delete state.off[sender.tab.id];
        await chrome.storage.session.set({ off: state.off });
      }
      if (message.left === true && state.dropped && state.dropped.tabId === sender.tab.id) {
        await chrome.storage.session.set({ dropped: null });
      }
      await chrome.storage.session.set({ tabs: state.tabs });
      await paint(sender.tab.id, state);
      return { ok: true };
    }

    // From the popup.
    case "status": {
      if (state.recording && !(await hasOffscreen())) await forgetRecording(state);
      const known = state.tabs[message.tabId];
      const service = (message.url && AkroaDetect.serviceFor(message.url)) || (known && AkroaDetect.serviceById(known.service)) || null;
      const app = await AkroaLink.probe();
      const saved = await AkroaLink.settings();
      return {
        paired: app.paired,
        reachable: app.reachable === true,
        wrongCode: app.wrongCode === true,
        appRecording: app.recording === true,
        service: service ? { id: service.id, name: service.name } : null,
        inCall: Boolean(known && known.inCall),
        recording: state.recording,
        here: Boolean(state.recording && state.recording.tabId === message.tabId),
        off: Boolean(state.off[message.tabId]),
        dropped: state.dropped && state.dropped.tabId === message.tabId ? state.dropped : null,
        mode: saved.mode,
      };
    }

    case "pair": {
      await chrome.storage.local.set({ code: String(message.code || "").trim() });
      return { ok: true };
    }

    case "unpair": {
      await chrome.storage.local.remove("code");
      return { ok: true };
    }

    // "Not this call": no dot and no Record button for this tab until the
    // page is left or the owner turns it back on. If this tab is being
    // recorded, the recording becomes Private and ends.
    case "off": {
      const tabId = message.tabId;
      if (message.off === true) {
        state.off[tabId] = true;
        if (state.recording && state.recording.tabId === tabId && (await hasOffscreen())) {
          await chrome.storage.local.set({ mode: "private" });
          await chrome.runtime.sendMessage({ target: "offscreen", type: "mode", mode: "private" }).catch(() => {});
          await chrome.runtime.sendMessage({ target: "offscreen", type: "end" }).catch(() => {});
        }
      } else {
        delete state.off[tabId];
      }
      await chrome.storage.session.set({ off: state.off });
      await paint(tabId, state);
      return { ok: true };
    }

    case "record": {
      if (state.recording) return { ok: false, why: "busy" };
      if (state.off[message.tabId]) return { ok: false, why: "off" };
      if (state.dropped) await chrome.storage.session.set({ dropped: null });
      const service = AkroaDetect.serviceById(message.service);
      if (!service) return { ok: false, why: "not-a-meeting" };
      const saved = await AkroaLink.settings();
      if (!(await hasOffscreen())) {
        await chrome.offscreen.createDocument({
          url: "src/offscreen.html",
          reasons: ["USER_MEDIA"],
          justification: "Holds the sound of the meeting tab while a recording runs.",
        });
      }
      const answer = await chrome.runtime.sendMessage({
        target: "offscreen",
        type: "begin",
        streamId: message.streamId,
        code: saved.code,
        port: saved.port,
        service: service.id,
        mode: message.mode === "private" ? "private" : "work",
      });
      if (!answer || !answer.ok) {
        await closeOffscreen();
        return { ok: false, why: (answer && answer.why) || "failed" };
      }
      state.recording = { tabId: message.tabId, service: service.id, mode: answer.mode, startedAt: Date.now() };
      await chrome.storage.session.set({ recording: state.recording });
      await chrome.storage.local.set({ mode: answer.mode });
      await paint(message.tabId, state);
      return { ok: true, recording: state.recording };
    }

    case "stop": {
      if (await hasOffscreen()) await chrome.runtime.sendMessage({ target: "offscreen", type: "end" }).catch(() => {});
      else await forgetRecording(state);
      return { ok: true };
    }

    case "mode": {
      const mode = message.mode === "private" ? "private" : "work";
      await chrome.storage.local.set({ mode: mode });
      if (state.recording) {
        state.recording.mode = mode;
        await chrome.storage.session.set({ recording: state.recording });
        await chrome.runtime.sendMessage({ target: "offscreen", type: "mode", mode: mode }).catch(() => {});
      }
      return { ok: true };
    }

    case "level": {
      if (!state.recording || !(await hasOffscreen())) return { level: 0 };
      return (await chrome.runtime.sendMessage({ target: "offscreen", type: "level" }).catch(() => null)) || { level: 0 };
    }

    // From the offscreen document.
    case "ended": {
      const result = message.result;
      if (state.recording && result && result.kept === false) {
        await chrome.storage.session.set({
          dropped: { tabId: state.recording.tabId, seconds: Number(result.seconds) || 0, minimum: Number(result.minimum) || 0 },
        });
      }
      await forgetRecording(state);
      await closeOffscreen();
      return { ok: true };
    }

    case "mode-changed": {
      if (state.recording) {
        state.recording.mode = message.mode === "private" ? "private" : "work";
        await chrome.storage.session.set({ recording: state.recording });
      }
      return { ok: true };
    }

    default:
      return { ok: false };
  }
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (!message || message.target === "offscreen") return undefined;
  handle(message, sender).then(reply, (error) => reply({ ok: false, why: String((error && error.message) || error) }));
  return true;
});

chrome.tabs.onRemoved.addListener(async (tabId) => {
  const state = await load();
  if (state.tabs[tabId] || state.off[tabId]) {
    delete state.tabs[tabId];
    delete state.off[tabId];
    await chrome.storage.session.set({ tabs: state.tabs, off: state.off });
  }
  if (state.dropped && state.dropped.tabId === tabId) await chrome.storage.session.set({ dropped: null });
});
