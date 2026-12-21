// The AS3 client answers a dropped world socket with error 10004, whose only
// button leads to Disney's long-gone help pages. Watch the world sockets Ruffle
// opens and, when one closes without the page leaving, offer a way back in.
(function () {
  var worldPaths = window.HOUDINI_WORLD_SOCKETS || [];
  var Native = window.WebSocket;
  var leaving = false;
  window.addEventListener("beforeunload", function () { leaving = true; });

  function offerReconnect() {
    if (leaving || document.getElementById("houdini-reconnect")) return;
    var bar = document.createElement("div");
    bar.id = "houdini-reconnect";
    bar.style.cssText = "position:fixed;left:50%;bottom:24px;transform:translateX(-50%);" +
      "z-index:2147483647;background:#fff;color:#003366;border:3px solid #ff6600;" +
      "border-radius:12px;padding:12px 18px;font:bold 16px sans-serif;" +
      "box-shadow:0 4px 16px rgba(0,0,0,.35);display:flex;gap:14px;align-items:center";
    var text = document.createElement("span");
    text.textContent = "Se perdió la conexión con el servidor.";
    var button = document.createElement("button");
    button.textContent = "Reconectar";
    button.style.cssText = "font:bold 16px sans-serif;background:#ff6600;color:#fff;" +
      "border:0;border-radius:8px;padding:8px 16px;cursor:pointer";
    button.onclick = function () {
      leaving = true;
      location.hash = "#/login";
      location.reload();
    };
    bar.appendChild(text);
    bar.appendChild(button);
    document.body.appendChild(bar);
  }

  function Watched(url, protocols) {
    var socket = protocols === undefined ? new Native(url) : new Native(url, protocols);
    var path = String(url).replace(/^wss?:\/\/[^/]+/, "");
    if (worldPaths.indexOf(path) !== -1) socket.addEventListener("close", offerReconnect);
    return socket;
  }
  Watched.prototype = Native.prototype;
  ["CONNECTING", "OPEN", "CLOSING", "CLOSED"].forEach(function (k) { Watched[k] = Native[k]; });
  window.WebSocket = Watched;
})();
