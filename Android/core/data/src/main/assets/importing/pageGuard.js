// Runs before any of the page's own scripts. The web view's request filter never sees sockets, peer connections or
// service workers, so they are taken away: iPhone's content rules block them.
(function () {
    var claude = /^(www\.)?claude\.ai$/.test(location.hostname);
    var remove = function (target, name) {
        try { Object.defineProperty(target, name, { value: undefined, configurable: false, writable: false }); } catch (error) {}
    };
    ["WebTransport", "RTCPeerConnection", "webkitRTCPeerConnection"].forEach(function (name) { remove(window, name); });
    remove(Navigator.prototype, "serviceWorker");
    if (!claude) {
        ["WebSocket", "Worker", "SharedWorker"].forEach(function (name) { remove(window, name); });
        remove(Navigator.prototype, "sendBeacon");
        return;
    }
    // A shared Claude page runs its own code, and may reach only Claude.
    var Socket = window.WebSocket;
    if (!Socket) return;
    var Guarded = function (address, protocols) {
        if (!/^(www\.)?claude\.ai$/.test(new URL(address, location.href).hostname)) throw new Error("blocked");
        return protocols === undefined ? new Socket(address) : new Socket(address, protocols);
    };
    Guarded.prototype = Socket.prototype;
    Object.defineProperty(window, "WebSocket", { value: Guarded, configurable: false, writable: false });
})();
