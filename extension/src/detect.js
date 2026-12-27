// SPDX-License-Identifier: LicenseRef-Akroa
// Which meeting site a page is, and whether a call is on in it.
//
// Loaded three ways: as a content script on the meeting sites, by the service
// worker with importScripts, and by the tests under Node. It reads the page
// and keeps nothing.
(function (root) {
  "use strict";

  const SERVICES = [
    { id: "meet", name: "Google Meet", hosts: ["meet.google.com"] },
    {
      id: "teams",
      name: "Microsoft Teams",
      hosts: ["teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft"],
    },
  ];

  // Controls that exist only while a call is on. These are a second signal:
  // the sites rename them without notice, so `playsLiveSound` comes first.
  const LEAVE_CONTROLS = {
    meet: ['button[jsname="CQylAd"]', "[data-call-ended='false']"],
    teams: ["#hangup-button", '[data-tid="hangup-main-btn"]', '[data-tid="call-hangup"]'],
  };

  /** The meeting site at this address, or null. Only https, only the exact hosts. */
  function serviceFor(address) {
    let url;
    try {
      url = new URL(address);
    } catch (error) {
      return null;
    }
    if (url.protocol !== "https:") return null;
    return SERVICES.find((service) => service.hosts.includes(url.hostname)) || null;
  }

  function serviceById(id) {
    return SERVICES.find((service) => service.id === id) || null;
  }

  /**
   * True for a media element that is playing other people's sound: it runs,
   * it is not muted, and its source is a live stream with a live audio track.
   * The waiting room has only your own preview, which is muted.
   */
  function playsLiveSound(element) {
    if (!element || element.paused || element.muted || element.volume === 0) return false;
    const stream = element.srcObject;
    if (!stream || typeof stream.getAudioTracks !== "function") return false;
    return stream.getAudioTracks().some((track) => track.readyState === "live" && track.enabled !== false);
  }

  /** Whether a call is on in this document. `id` is the site's id. */
  function inCall(doc, id) {
    const media = Array.from(doc.querySelectorAll("audio, video"));
    if (media.some(playsLiveSound)) return true;
    return (LEAVE_CONTROLS[id] || []).some((selector) => doc.querySelector(selector) !== null);
  }

  const api = { SERVICES, serviceFor, serviceById, playsLiveSound, inCall };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  else root.AkroaDetect = api;
})(typeof self !== "undefined" ? self : globalThis);
