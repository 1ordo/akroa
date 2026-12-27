// SPDX-License-Identifier: LicenseRef-Akroa
// Runs on the meeting sites only. It tells the extension one thing: whether a
// call is on in this tab. No address, no meeting name, no names of people,
// and it never touches the page.
(function () {
  "use strict";

  const service = AkroaDetect.serviceFor(location.href);
  if (!service) return;

  let last = null;

  function report(now, left) {
    if (now === last && !left) return;
    last = now;
    // The extension may have been reloaded under this page: then there is
    // nobody to tell, and that is fine.
    try {
      chrome.runtime.sendMessage({ type: "call", service: service.id, inCall: now, left: left === true }).catch(() => {});
    } catch (error) {
      clearInterval(timer);
    }
  }

  const timer = setInterval(() => report(AkroaDetect.inCall(document, service.id)), 2000);
  report(AkroaDetect.inCall(document, service.id));
  window.addEventListener("pagehide", () => report(false, true));
})();
