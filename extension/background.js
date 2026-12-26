// Service worker: keeps a WebSocket to the Context Recorder app and forwards page events / snapshots.
const APP_URL = "ws://127.0.0.1:47823";
const MAX_QUEUE = 200;

let socket = null;
let connecting = false;
let pingTimer = null;
const queue = [];

function connect() {
  if (connecting || (socket && socket.readyState === WebSocket.OPEN)) return;
  connecting = true;
  let ws;
  try {
    ws = new WebSocket(APP_URL);
  } catch {
    connecting = false;
    return;
  }
  ws.onopen = () => {
    connecting = false;
    socket = ws;
    send({ type: "hello", version: chrome.runtime.getManifest().version });
    while (queue.length) ws.send(JSON.stringify(queue.shift()));
    // Regular traffic keeps the MV3 service worker alive while the app is running.
    clearInterval(pingTimer);
    pingTimer = setInterval(() => send({ type: "ping" }), 20000);
    setBadge(true);
  };
  ws.onmessage = (e) => handle(JSON.parse(e.data));
  ws.onclose = ws.onerror = () => {
    connecting = false;
    if (socket === ws) socket = null;
    clearInterval(pingTimer);
    setBadge(false);
  };
}

function send(msg) {
  if (socket && socket.readyState === WebSocket.OPEN) {
    socket.send(JSON.stringify(msg));
    return;
  }
  // Hold everything but keepalives until the socket is back (results and page captures included).
  if (msg.type !== "ping" && msg.type !== "hello") {
    queue.push(msg);
    if (queue.length > MAX_QUEUE) queue.shift();
  }
  connect();
}

function setBadge(connected) {
  // A small amber dot when the app isn't reachable; no badge when connected.
  chrome.action.setBadgeText({ text: connected ? "" : " " });
  chrome.action.setBadgeBackgroundColor({ color: "#f5b041" });
  chrome.action.setTitle({ title: connected ? "Context Recorder: connected" : "Context Recorder: app not running" });
}

// App requests: {type: "snapshot" | "region", id, payload?, capturePage?}, {type: "viewports", id}, or
// {type: "reload"} when the app ships a newer copy of these files: an unpacked extension re-reads them on reload.
async function handle(msg) {
  if (msg.type === "reload") return chrome.runtime.reload();
  if (msg.type === "viewports") return send({ type: "result", id: msg.id, data: await viewports() });
  if (msg.type !== "snapshot" && msg.type !== "region") return;
  let data;
  let tab;
  try {
    tab = await requestedTab(msg.payload);
    if (!tab || tab.id === undefined) {
      data = { error: "no active tab" };
    } else {
      const request = { type: msg.type, payload: msg.payload };
      try {
        data = await chrome.tabs.sendMessage(tab.id, request);
      } catch {
        // Tab was open before the extension loaded: inject now and retry once.
        try {
          await injectInto(tab.id);
          data = await chrome.tabs.sendMessage(tab.id, request);
          data = { ...data, lateInjection: true };
        } catch {
          // chrome:// pages, the Web Store, PDFs, etc.
          data = { error: "page can't be inspected (chrome:// or restricted page)" };
        }
      }
      data = { ...data, tabId: tab.id, windowId: tab.windowId };
    }
  } catch (err) {
    data = { error: String(err) };
  }
  send({ type: "result", id: msg.id, data });

  // Save the whole page (DOM + styles + images) as MHTML so it can be opened and inspected later.
  if (msg.capturePage && tab && !data.error) {
    send(await capturePage(tab.id, msg.id));
  }
}

// The page a request is about: the snapshot's own tab for a region, or else the page of the window at
// `windowBounds` (Chrome's bounds and the window server's agree to within a few points), or else the
// last-focused window's.
async function requestedTab({ tabId, windowBounds: at } = {}) {
  if (tabId !== undefined) return chrome.tabs.get(tabId);
  if (at) {
    const [match] = (await browserWindows(["normal", "popup"]))
      .map((w) => ({ w, off: Math.max(...["left", "top", "width", "height"].map((k) => Math.abs(w[k] - at[k]))) }))
      .filter(({ off }) => off <= 4)
      .sort((a, b) => a.off - b.off);
    if (match) return match.w.tabs.find((t) => t.active);
  }
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  return tab;
}

// The windows of these types on screen, last-focused first: it is the one in front when two have the same bounds.
async function browserWindows(windowTypes) {
  const [windows, focused] = await Promise.all([
    chrome.windows.getAll({ populate: true, windowTypes }),
    chrome.windows.getLastFocused({ windowTypes }).catch(() => undefined),
  ]);
  return windows
    .filter((w) => w.state !== "minimized")
    .sort((a, b) => (b.id === focused?.id) - (a.id === focused?.id));
}

// Where each browser window and its page sit on screen, for the app's hover hints. The app turns a page's
// sizes into a screen rectangle; a window whose page can't be asked (chrome:// etc.) is listed with bounds only.
async function viewports() {
  const list = (await browserWindows(["normal"])).map(async ({ id, left, top, width, height, tabs }) => {
    const tab = tabs.find((t) => t.active);
    const metrics = tab && /^(https?|file):/.test(tab.url) ? await pageMetrics(tab.id) : undefined;
    return { id, left, top, width, height, metrics };
  });
  return { windows: await Promise.all(list) };
}

// Run in the tab on demand, so tabs opened before the extension loaded answer too. A page that is busy or
// off limits gives nothing, soon enough that the other windows still answer within the app's 300 ms.
function pageMetrics(tabId) {
  const asked = chrome.scripting
    .executeScript({
      target: { tabId },
      injectImmediately: true,
      func: () => ({ screenX, screenY, outerWidth, outerHeight, innerWidth, innerHeight, devicePixelRatio }),
    })
    .then(([frame]) => frame.result, () => undefined);
  return Promise.race([asked, new Promise((resolve) => setTimeout(resolve, 200))]);
}

// Save the whole page (DOM + styles + images) as MHTML so it can be opened and inspected later.
// One retry: the first capture after a service-worker restart occasionally fails.
async function capturePage(tabId, id) {
  let lastError;
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      const blob = await chrome.pageCapture.saveAsMHTML({ tabId });
      if (!blob || !blob.size) throw new Error("empty capture");
      return { type: "page-capture", id, data: await toBase64(blob) };
    } catch (err) {
      lastError = err;
      await new Promise((r) => setTimeout(r, 400));
    }
  }
  return { type: "page-capture", id, error: String((lastError && lastError.message) || lastError) };
}

async function toBase64(blob) {
  const bytes = new Uint8Array(await blob.arrayBuffer());
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(binary);
}

// Content scripts declared in the manifest only reach tabs loaded after install, so inject into open ones.
async function injectInto(tabId) {
  await chrome.scripting.executeScript({ target: { tabId }, files: ["page.js"], world: "MAIN" });
  await chrome.scripting.executeScript({ target: { tabId }, files: ["relay.js"] });
}

async function injectIntoOpenTabs() {
  const tabs = await chrome.tabs.query({ url: ["http://*/*", "https://*/*", "file:///*"] });
  await Promise.all(tabs.map((t) => injectInto(t.id).catch(() => {})));
}

chrome.runtime.onMessage.addListener((msg, sender) => {
  if (msg.type === "event") {
    send({ type: "event", event: { ...msg.event, tabId: sender.tab && sender.tab.id } });
  } else if (msg.type === "connect") {
    connect();
  } else if (msg.type === "status") {
    return Promise.resolve({ connected: !!(socket && socket.readyState === WebSocket.OPEN) });
  }
});

// Wake periodically to reconnect if the app was started after Chrome.
chrome.alarms.create("reconnect", { periodInMinutes: 0.5 });
chrome.alarms.onAlarm.addListener(connect);
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(() => {
  connect();
  injectIntoOpenTabs();
});
connect();
