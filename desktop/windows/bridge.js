// Embedded by the Windows host as bitssh.bridge.js. WebView2 runs document-created
// scripts in frames too; only the backend app's top-level document gets this bridge.
((origin) => {
  'use strict';
  if (window !== window.top || location.origin !== origin || location.pathname !== '/') return;
  // WebResourceRequested filters HTTP loads, but Chromium need not report a
  // WebSocket handshake there. Install the socket allowlist before the SPA modules run.
  function restrictConnections() {
    if (!document.head) return false;
    const meta = document.createElement('meta');
    meta.httpEquiv = 'Content-Security-Policy';
    meta.content = `connect-src 'self' ws://${location.host}; frame-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'`;
    document.head.prepend(meta);
    return true;
  }
  if (!restrictConnections()) {
    const observer = new MutationObserver(() => { if (restrictConnections()) observer.disconnect(); });
    observer.observe(document, {childList: true, subtree: true});
  }

  const webview = window.chrome.webview;
  const send = (op, fields) => webview.postMessage({op, ...fields});
  const pending = new Map();
  let sequence = 0;
  let context = null;

  webview.addEventListener('message', ({data}) => {
    if (!data || data.op !== 'clipboard' || !pending.has(data.id)) return;
    const callback = pending.get(data.id);
    pending.delete(data.id);
    callback(typeof data.text === 'string' ? data.text : '');
  });

  function dragOut(payload) {
    const {session, files} = JSON.parse(payload);
    send('dragOut', {session, files});
  }
  window.__bridge = Object.freeze({
    setOpacity(value) { send('setOpacity', {value}); },
    setTitlebar(bg, fg, border) { send('setTitlebar', {bg, fg, border}); },
    setClipboard(text) { send('setClipboard', {text}); },
    getClipboard(callback) {
      if (typeof callback !== 'function') return;
      const id = String(++sequence);
      pending.set(id, callback);
      send('getClipboard', {id});
    },
    setContext(payload) {
      const {session, remote} = JSON.parse(payload);
      context = {session, remote};
      send('setContext', context);
    },
    dragOut,
    showDragOut: dragOut
  });

  // React handles in-app row drags and highlights this aside on dragover.
  // Intercept only actual Explorer file drops on that same mounted SFTP panel.
  // File objects (also for dropped directories), never script-supplied path strings,
  // are transferred synchronously, while the OS data store is still readable.
  window.addEventListener('drop', (event) => {
    const dt = event.dataTransfer;
    if (!event.isTrusted || !dt || !dt.files.length ||
        dt.types.includes('application/x-bitssh-local') ||
        dt.types.includes('application/x-bitssh-remote')) return;
    const panel = event.target instanceof Element && event.target.closest('aside.sftp');
    if (!panel || typeof window.__sftpRefresh !== 'function' || !context ||
        window.__store?.getState().activeId !== context.session) return;
    if (typeof webview.postMessageWithAdditionalObjects !== 'function') return;
    webview.postMessageWithAdditionalObjects({op: 'drop', ...context}, Array.from(dt.files));
    // No second upload via SftpPanel.onDrop. Its dragleave clears the overlay.
    event.preventDefault();
    event.stopImmediatePropagation();
    panel.dispatchEvent(new DragEvent('dragleave', {bubbles: true}));
  }, true);
})(__BITSSH_ORIGIN__);
