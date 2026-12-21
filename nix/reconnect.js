// Ruffle opens one WebSocket per game socket; when it drops (a closed laptop
// lid, a flaky link) the AS3 client shows error 10004 and the session is gone.
// World sockets instead get a stand-in that reconnects underneath, resuming
// the session ws-resume.py keeps open, so the game never sees the drop.
// Only when the server has ended the session does Ruffle get a close, and
// the page offers a reconnect button in place of 10004's dead help link.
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

  var DEAD_AFTER_MS = 20000; // the bridge acks every 5s; silence means a dead link
  var ACK_EVERY_MS = 5000;

  function toBytes(data) {
    if (typeof data === "string") return new TextEncoder().encode(data);
    if (data instanceof ArrayBuffer) return new Uint8Array(data.slice(0));
    if (ArrayBuffer.isView(data)) return new Uint8Array(data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength));
    return new TextEncoder().encode(String(data));
  }

  function Resilient(url) {
    var target = new EventTarget();
    var self = this;
    this.url = url;
    this.protocol = "";
    this.extensions = "";
    this.binaryType = "blob";
    this.readyState = 0;
    this.bufferedAmount = 0;
    this.onopen = this.onmessage = this.onerror = this.onclose = null;
    this.addEventListener = target.addEventListener.bind(target);
    this.removeEventListener = target.removeEventListener.bind(target);

    var sid = null, socket = null, live = null, closedByPage = false, finished = false;
    var received = 0;          // game bytes from the server
    var sent = [], sentBase = 0, sentTotal = 0; // unacknowledged game bytes
    var lastHeard = 0, attempt = 0, retryTimer = null, watchdog = null, acker = null;

    function emit(type, init) {
      var event = type === "message" ? new MessageEvent("message", init) :
        type === "close" ? new CloseEvent("close", init) : new Event(type);
      var handler = self["on" + type];
      if (typeof handler === "function") handler.call(self, event);
      target.dispatchEvent(event);
    }

    function deliver(bytes) {
      received += bytes.byteLength;
      var data = self.binaryType === "arraybuffer" ? bytes.buffer : new Blob([bytes]);
      emit("message", { data: data });
    }

    function trimSent(acked) {
      while (sent.length && sentBase + sent[0].byteLength <= acked) {
        sentBase += sent[0].byteLength;
        sent.shift();
      }
    }

    function finish(code) {
      if (finished) return;
      finished = true;
      self.readyState = 3;
      clearTimeout(retryTimer); clearInterval(watchdog); clearInterval(acker);
      if (socket) { try { socket.close(); } catch (e) {} }
      if (!closedByPage) offerReconnect();
      emit("close", { code: code || 1006, reason: "", wasClean: !!closedByPage });
    }

    function scheduleRetry() {
      if (finished) return;
      if (sid === null) return finish(1006); // never got in: a real failure
      clearTimeout(retryTimer);
      retryTimer = setTimeout(connect, Math.min(500 * Math.pow(2, attempt++), 5000));
    }

    function connect() {
      if (finished) return;
      var ws = new Native(url);
      socket = ws;
      live = null;
      ws.binaryType = "arraybuffer";
      ws.onopen = function () {
        ws.send(JSON.stringify({ sid: sid, rx: received }));
      };
      ws.onmessage = function (event) {
        if (ws !== socket) return;
        lastHeard = Date.now();
        if (typeof event.data === "string") {
          var control = JSON.parse(event.data);
          if (control.error || control.closed) return finish(1000);
          if (control.sid) {
            var firstTime = sid === null;
            sid = control.sid; attempt = 0;
            trimSent(control.rx);
            // Resend what the server never got, from its own count.
            var skip = control.rx - sentBase;
            sent.forEach(function (chunk) {
              if (skip >= chunk.byteLength) { skip -= chunk.byteLength; return; }
              ws.send(skip > 0 ? chunk.subarray(skip) : chunk);
              skip = 0;
            });
            // Only now may new bytes go straight out; before, they would race the resend.
            live = ws;
            if (firstTime) { self.readyState = 1; emit("open"); }
          } else if ("ack" in control) {
            trimSent(control.ack);
          }
          return;
        }
        deliver(new Uint8Array(event.data));
      };
      ws.onclose = function () {
        if (ws !== socket) return;
        socket = null;
        if (closedByPage) return finish(1000);
        scheduleRetry();
      };
      ws.onerror = function () {};
    }

    this.send = function (data) {
      if (finished || self.readyState === 0) return;
      var bytes = toBytes(data);
      sent.push(bytes);
      sentTotal += bytes.byteLength;
      if (live && live === socket && socket.readyState === 1) socket.send(bytes);
    };

    this.close = function () {
      if (finished) return;
      closedByPage = true;
      if (socket && socket.readyState === 1) {
        try { socket.send(JSON.stringify({ close: true })); } catch (e) {}
      }
      finish(1000);
    };

    // A sleeping laptop leaves sockets that look open but are dead: drop any
    // that has gone quiet, and retry at once when the machine comes back.
    watchdog = setInterval(function () {
      if (socket && socket.readyState === 1 && lastHeard && Date.now() - lastHeard > DEAD_AFTER_MS) {
        lastHeard = 0;
        socket.close();
      }
    }, 2000);
    acker = setInterval(function () {
      if (live && live === socket && socket.readyState === 1) socket.send(JSON.stringify({ ack: received }));
    }, ACK_EVERY_MS);
    function wake() {
      if (!finished && socket && socket.readyState === 1 && Date.now() - lastHeard > ACK_EVERY_MS * 2) socket.close();
      if (!finished && !socket) { clearTimeout(retryTimer); attempt = 0; connect(); }
    }
    window.addEventListener("online", wake);
    document.addEventListener("visibilitychange", function () { if (!document.hidden) wake(); });

    // Leaving the page is not a drop: end the session now rather than leave a
    // penguin standing in the room for the whole grace period.
    window.addEventListener("pagehide", function () {
      if (live && live === socket && socket.readyState === 1) {
        try { socket.send(JSON.stringify({ close: true })); } catch (e) {}
      }
    });

    // Lets the page (or a test) cut the link on purpose.
    (window.__houdiniSockets = window.__houdiniSockets || []).push(function () { if (socket) socket.close(); });

    connect();
  }
  Resilient.CONNECTING = 0; Resilient.OPEN = 1; Resilient.CLOSING = 2; Resilient.CLOSED = 3;

  function Watched(url, protocols) {
    var path = String(url).replace(/^wss?:\/\/[^/]+/, "");
    if (worldPaths.indexOf(path) !== -1) return new Resilient(url);
    return protocols === undefined ? new Native(url) : new Native(url, protocols);
  }
  Watched.prototype = Native.prototype;
  ["CONNECTING", "OPEN", "CLOSING", "CLOSED"].forEach(function (k) { Watched[k] = Native[k]; });
  window.WebSocket = Watched;
})();
