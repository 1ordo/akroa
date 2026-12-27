// SPDX-License-Identifier: LicenseRef-Akroa
// Holds the one tab's sound while a recording runs, and passes it to the app.
// An extension's service worker can't hold a media stream, so this document
// does. It exists only between Record and Stop.
(function () {
  "use strict";

  let socket = null;
  let stream = null;
  let context = null;
  let ending = false;
  // The loudest sample of the last tenth of a second, 0 to 1. For the popup's meter.
  let level = 0;

  /** Waits for the next text message of one of these types. */
  function next(types, timeout = 5000) {
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error("unreachable")), timeout);
      const previous = socket.onmessage;
      socket.onmessage = (event) => {
        if (typeof event.data !== "string") return;
        const message = JSON.parse(event.data);
        if (!types.includes(message.type)) return;
        clearTimeout(timer);
        socket.onmessage = previous;
        resolve(message);
      };
    });
  }

  function release() {
    if (stream) stream.getTracks().forEach((track) => track.stop());
    stream = null;
    if (context) context.close().catch(() => {});
    context = null;
    if (socket) {
      socket.onclose = null;
      socket.onmessage = null;
      try {
        socket.close();
      } catch (error) {
        // Already closed.
      }
    }
    socket = null;
  }

  // Set while the end of a recording waits to hear what became of it.
  let heard = null;

  /** Ends the recording. `why`: extension, app, tab or link. */
  function end(why) {
    if (ending) return;
    ending = true;
    const open = Boolean(socket && socket.readyState === WebSocket.OPEN);
    if (open && why !== "app") socket.send(JSON.stringify({ type: "stop" }));
    let finished = false;
    const finish = (result) => {
      if (finished) return;
      finished = true;
      heard = null;
      release();
      ending = false;
      chrome.runtime.sendMessage({ type: "ended", why: why, result: result || null }).catch(() => {});
    };
    if (open && (why === "extension" || why === "app")) {
      // The app says what became of the recording once its files are closed:
      // kept, or removed for being too short. Wait for that, but not for long.
      heard = finish;
      setTimeout(() => finish(null), 1200);
    } else {
      // Give the stop a moment to leave before the socket closes.
      setTimeout(() => finish(null), 150);
    }
  }

  async function begin(request) {
    if (socket || stream) return { ok: false, why: "busy" };
    try {
      const opened = await AkroaLink.open(request.port, request.code);
      socket = opened.socket;
      if (opened.ready.recording) throw new Error("busy");

      // Audio only: no picture of the tab is ever taken.
      stream = await navigator.mediaDevices.getUserMedia({
        audio: { mandatory: { chromeMediaSource: "tab", chromeMediaSourceId: request.streamId } },
        video: false,
      });
      context = new AudioContext({ sampleRate: 48000 });
      await context.resume();
      const source = context.createMediaStreamSource(stream);
      // Capturing a tab silences it for the person, so play it straight back.
      source.connect(context.destination);
      await context.audioWorklet.addModule("pcm-worklet.js");
      const pcm = new AudioWorkletNode(context, "pcm", {
        numberOfInputs: 1,
        numberOfOutputs: 0,
        channelCount: 1,
        channelCountMode: "explicit",
        channelInterpretation: "speakers",
      });

      socket.send(JSON.stringify({
        type: "start",
        service: request.service,
        mode: request.mode,
        rate: context.sampleRate,
      }));
      const answer = await next(["started", "refused"]);
      if (answer.type === "refused") throw new Error(answer.why || "failed");

      pcm.port.onmessage = (event) => {
        const samples = new Int16Array(event.data);
        let peak = 0;
        for (let index = 0; index < samples.length; index += 16) peak = Math.max(peak, Math.abs(samples[index]));
        level = peak / 32768;
        if (socket && socket.readyState === WebSocket.OPEN) socket.send(event.data);
      };
      source.connect(pcm);

      socket.onmessage = (event) => {
        if (typeof event.data !== "string") return;
        const message = JSON.parse(event.data);
        if (message.type === "stopped") end("app");
        if (message.type === "result" && heard) heard(message);
        if (message.type === "mode") chrome.runtime.sendMessage({ type: "mode-changed", mode: message.mode }).catch(() => {});
      };
      socket.onclose = () => {
        if (heard) heard(null);
        else end("link");
      };
      stream.getAudioTracks().forEach((track) => {
        track.onended = () => end("tab");
      });
      return { ok: true, mode: answer.mode };
    } catch (error) {
      release();
      return { ok: false, why: error.message || "failed" };
    }
  }

  chrome.runtime.onMessage.addListener((message, sender, reply) => {
    if (!message || message.target !== "offscreen") return undefined;
    if (message.type === "begin") {
      begin(message).then(reply);
      return true;
    }
    if (message.type === "level") reply({ level: stream ? level : 0 });
    if (message.type === "end") {
      end("extension");
      reply({ ok: true });
    }
    if (message.type === "mode" && socket && socket.readyState === WebSocket.OPEN) {
      socket.send(JSON.stringify({ type: "mode", mode: message.mode }));
      reply({ ok: true });
    }
    return undefined;
  });
})();
