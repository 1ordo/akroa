// SPDX-License-Identifier: LicenseRef-Akroa
// The page of notes opens the print window by itself, once its fonts are ready, and again from its button.
(() => {
  const print = () => window.print();
  document.querySelector("[data-print]").addEventListener("click", print);
  const ready = document.fonts && document.fonts.ready ? document.fonts.ready : Promise.resolve();
  ready.then(() => setTimeout(print, 150));
})();
