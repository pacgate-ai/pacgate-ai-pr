/* Pacgate 2026-12-11: crypto.randomUUID is only defined in a SECURE CONTEXT.
 *
 * The qm web UI calls it at MODULE INIT (`var ge=crypto.randomUUID()` in
 * core-bridge), so on a plain-http origin the call throws before React mounts
 * and the page renders blank with no visible error beyond the console:
 *
 *   TypeError: crypto.randomUUID is not a function
 *     at /assets/core-bridge-*.js
 *
 * Measured 2026-12-11 in Chrome against http://pacgate-ai02:8182:
 *   isSecureContext: false, crypto.randomUUID: undefined, crypto.subtle: undefined
 * The same page over https, or on http://localhost, is a secure context and
 * works - which is why this only bites a LAN hostname.
 *
 * This shim supplies the missing function using getRandomValues (available in
 * every context) and is loaded BEFORE the app bundle. It is a compatibility
 * shim, not a security change: the values are still CSPRNG output.
 */
(function () {
  var c = globalThis.crypto;
  if (!c) return;
  if (typeof c.randomUUID === "function") return;
  function hex(n) {
    var s = "";
    for (var i = 0; i < n; i++) s += Math.floor(Math.random() * 16).toString(16);
    return s;
  }
  c.randomUUID = function randomUUID() {
    var b = new Uint8Array(16);
    if (typeof c.getRandomValues === "function") c.getRandomValues(b);
    else for (var i = 0; i < 16; i++) b[i] = Math.floor(Math.random() * 256);
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    var h = [];
    for (var j = 0; j < 16; j++) h.push((b[j] + 0x100).toString(16).slice(1));
    return h.slice(0, 4).join("") + "-" + h.slice(4, 6).join("") + "-" + h.slice(6, 8).join("") +
      "-" + h.slice(8, 10).join("") + "-" + h.slice(10, 16).join("");
  };
})();