// SPDX-License-Identifier: LicenseRef-Akroa
// The link to the Akroa app on this Mac: a WebSocket to 127.0.0.1, which
// never leaves the computer. The app hears nothing before the pairing code.
(function (root) {
  "use strict";

  const DEFAULT_PORT = 49517;

  /** The saved pairing code and port. */
  async function settings() {
    const saved = await chrome.storage.local.get(["code", "port", "mode"]);
    return { code: saved.code || "", port: saved.port || DEFAULT_PORT, mode: saved.mode || "work" };
  }

  /**
   * Opens the link and pairs. Resolves with { socket, ready } where `ready` is
   * the app's first answer, or rejects with an Error whose message is one of:
   * "unreachable" (the app is not listening), "code" (wrong pairing code).
   */
  function open(port, code, timeout = 2500) {
    return new Promise((resolve, reject) => {
      let settled = false;
      let socket;
      const fail = (why) => {
        if (settled) return;
        settled = true;
        try {
          socket.close();
        } catch (error) {
          // Already closed.
        }
        reject(new Error(why));
      };
      try {
        socket = new WebSocket("ws://127.0.0.1:" + port + "/");
      } catch (error) {
        reject(new Error("unreachable"));
        return;
      }
      socket.binaryType = "arraybuffer";
      const timer = setTimeout(() => fail("unreachable"), timeout);
      socket.onopen = () => socket.send(JSON.stringify({ type: "hello", code: code, version: 1 }));
      socket.onerror = () => fail("unreachable");
      socket.onclose = () => fail("unreachable");
      socket.onmessage = (event) => {
        if (typeof event.data !== "string") return;
        const message = JSON.parse(event.data);
        if (message.type === "refused") return fail(message.why || "code");
        if (message.type !== "ready") return;
        clearTimeout(timer);
        settled = true;
        socket.onerror = null;
        socket.onclose = null;
        socket.onmessage = null;
        resolve({ socket: socket, ready: message });
      };
    });
  }

  /** Asks the app how it is, then hangs up. Never rejects. */
  async function probe() {
    const { code, port } = await settings();
    if (!code) return { paired: false };
    try {
      const { socket, ready } = await open(port, code);
      socket.close();
      return { paired: true, reachable: true, recording: ready.recording === true, mode: ready.mode };
    } catch (error) {
      if (error.message === "code") return { paired: true, reachable: true, wrongCode: true };
      return { paired: true, reachable: false };
    }
  }

  root.AkroaLink = { DEFAULT_PORT, settings, open, probe };
})(typeof self !== "undefined" ? self : globalThis);
