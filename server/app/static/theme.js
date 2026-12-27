// SPDX-License-Identifier: LicenseRef-Akroa
// Runs before the page is drawn, so a saved choice of light never flashes dark first.
try { if (localStorage.getItem("theme") === "light") document.documentElement.dataset.theme = "light"; } catch {}
