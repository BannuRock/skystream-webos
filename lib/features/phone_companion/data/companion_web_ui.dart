/// Self-contained mobile-first web UI served directly by the TV's Phone Companion server.
///
/// Zero external CDN requests so it loads instantaneously on home Wi-Fi even without
/// internet access.
library;

String buildCompanionHtml({required String deviceName}) {
  final safeDevice = _escapeHtml(deviceName);
  return '''<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no" />
  <title>SkyStream TV Helper</title>
  <style>
    :root {
      --bg: #0b0d12;
      --card: #151922;
      --card-2: #1f2533;
      --accent: #3b82f6;
      --accent-2: #60a5fa;
      --ok: #22c55e;
      --err: #ef4444;
      --text: #f3f4f6;
      --muted: #9ca3af;
      --border: #2a3142;
    }
    * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
    body {
      margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      background: var(--bg); color: var(--text); min-height: 100vh; padding-bottom: 32px;
    }
    header {
      padding: 14px 16px; background: var(--card); border-bottom: 1px solid var(--border);
      display: flex; align-items: center; justify-content: space-between; position: sticky; top: 0; z-index: 10;
    }
    .brand { font-weight: 700; font-size: 16px; }
    .sub { font-size: 11px; color: var(--muted); }
    .badge {
      font-size: 11px; padding: 4px 10px; border-radius: 999px;
      background: #1e293b; color: var(--muted); display: flex; align-items: center; gap: 6px;
    }
    .dot { width: 8px; height: 8px; border-radius: 50%; background: var(--err); }
    .dot.ok { background: var(--ok); }
    nav {
      display: grid; grid-template-columns: repeat(3, 1fr); gap: 8px; padding: 12px 16px 0;
    }
    .tab {
      background: var(--card); border: 1px solid var(--border); color: var(--muted);
      padding: 10px; border-radius: 10px; font-weight: 600; font-size: 13px; cursor: pointer;
    }
    .tab.active { background: var(--accent); border-color: var(--accent); color: #fff; }
    main { padding: 14px 16px; max-width: 520px; margin: 0 auto; }
    .panel { display: none; }
    .panel.active { display: block; }
    .card {
      background: var(--card); border: 1px solid var(--border); border-radius: 14px;
      padding: 14px; margin-bottom: 14px;
    }
    h2 { margin: 0 0 10px; font-size: 14px; color: var(--accent-2); font-weight: 600; }
    .dpad {
      display: grid; grid-template-columns: repeat(3, 72px); grid-template-rows: repeat(3, 62px);
      gap: 10px; justify-content: center; margin: 10px 0 14px;
    }
    .btn {
      background: var(--card-2); color: var(--text); border: 1px solid var(--border);
      border-radius: 12px; font-size: 14px; font-weight: 600; cursor: pointer;
      display: flex; align-items: center; justify-content: center; padding: 12px;
    }
    .btn:active { transform: scale(0.96); background: #2d374c; }
    .btn.ok { background: var(--accent); border-color: var(--accent); font-size: 15px; border-radius: 50%; }
    .btn.primary { background: var(--accent); border-color: var(--accent); width: 100%; }
    .row { display: grid; gap: 8px; grid-template-columns: repeat(3, 1fr); margin-bottom: 8px; }
    .row.two { grid-template-columns: repeat(2, 1fr); }
    input, select, textarea {
      width: 100%; padding: 11px 12px; border-radius: 10px; border: 1px solid var(--border);
      background: #0f131b; color: var(--text); font-size: 14px; margin-bottom: 10px;
    }
    textarea { min-height: 76px; font-family: monospace; font-size: 12px; }
    .hint { font-size: 12px; color: var(--muted); margin: 0 0 10px; line-height: 1.4; }
    #toast {
      position: fixed; bottom: 18px; left: 50%; transform: translateX(-50%);
      background: #1f2937; color: #fff; border: 1px solid var(--border);
      padding: 10px 16px; border-radius: 999px; font-size: 13px; display: none; z-index: 20;
      box-shadow: 0 8px 24px rgba(0,0,0,.45);
    }
    #pinGate {
      background: var(--card); border: 1px solid var(--border); border-radius: 14px;
      padding: 16px; margin: 16px; max-width: 480px;
    }
    .hidden { display: none !important; }
  </style>
</head>
<body>
  <header>
    <div>
      <div class="brand">SkyStream TV Helper</div>
      <div class="sub">$safeDevice</div>
    </div>
    <div class="badge"><span id="wsDot" class="dot"></span><span id="wsText">Connecting</span></div>
  </header>

  <div id="pinGate" class="hidden">
    <h2>Enter TV Pairing PIN</h2>
    <p class="hint">Check the 6-digit PIN shown under the QR code on your LG TV.</p>
    <input id="pinInput" type="text" inputmode="numeric" maxlength="6" placeholder="6-digit PIN" />
    <button class="btn primary" onclick="savePin()">Connect</button>
  </div>

  <div id="app">
    <nav>
      <button class="tab active" data-tab="remote" onclick="showTab('remote')">Remote</button>
      <button class="tab" data-tab="ext" onclick="showTab('ext')">Extensions</button>
      <button class="tab" data-tab="tools" onclick="showTab('tools')">Tools</button>
    </nav>

    <main>
      <section id="panel-remote" class="panel active">
        <div class="card">
          <h2>Type on TV</h2>
          <input id="tvText" type="text" placeholder="Search movies, shows, or paste URL..." />
          <div class="row two">
            <button class="btn" onclick="sendText(false)">Send Text</button>
            <button class="btn primary" onclick="sendText(true)">Send &amp; Search</button>
          </div>
        </div>

        <div class="card">
          <h2>Navigation</h2>
          <div class="dpad">
            <div></div>
            <button class="btn" onclick="sendKey('up')">&#9650;</button>
            <div></div>
            <button class="btn" onclick="sendKey('left')">&#9664;</button>
            <button class="btn ok" onclick="sendKey('ok')">OK</button>
            <button class="btn" onclick="sendKey('right')">&#9654;</button>
            <div></div>
            <button class="btn" onclick="sendKey('down')">&#9660;</button>
            <div></div>
          </div>
          <div class="row">
            <button class="btn" onclick="sendKey('back')">Back</button>
            <button class="btn" onclick="sendKey('home')">Home</button>
            <button class="btn" onclick="sendKey('search')">Search</button>
          </div>
        </div>

        <div class="card">
          <h2>Playback</h2>
          <div class="row">
            <button class="btn" onclick="sendKey('seek_back')">-10s</button>
            <button class="btn primary" onclick="sendKey('play_pause')">Play/Pause</button>
            <button class="btn" onclick="sendKey('seek_forward')">+10s</button>
          </div>
          <div class="row">
            <button class="btn" onclick="sendKey('mute')">Mute</button>
            <button class="btn" onclick="sendKey('subtitles')">Subs</button>
            <button class="btn" onclick="sendKey('audio_track')">Audio</button>
          </div>
        </div>
      </section>

      <section id="panel-ext" class="panel">
        <div class="card">
          <h2>Add Repository / Add-on</h2>
          <p class="hint">Paste a URL, <code>cloudstreamrepo://</code> link, shortcode, or Stremio <code>manifest.json</code>.</p>
          <select id="extType">
            <option value="stremio">Stremio Add-on (manifest.json)</option>
            <option value="cloudstream">CloudStream Repo (.cs3 / shortcode)</option>
            <option value="skystream">SkyStream JS Plugin Repo</option>
            <option value="nuvio">Nuvio Scraper Repo</option>
          </select>
          <input id="extUrl" type="text" placeholder="https://... or shortcode" />
          <button class="btn primary" onclick="addExtension()">Send to TV</button>
        </div>

        <div class="card">
          <h2>Upload .cs3 Plugin or Backup JSON</h2>
          <p class="hint">Max 25 MB. Sent directly over local Wi-Fi to your LG TV.</p>
          <input id="fileInput" type="file" accept=".cs3,.json" />
          <button class="btn primary" onclick="uploadFile()">Upload to TV</button>
        </div>
      </section>

      <section id="panel-tools" class="panel">
        <div class="card">
          <h2>Manual Site Clearance Helper</h2>
          <p class="hint">If a site triggers a Cloudflare check on TV, open it on your phone, then send its URL, cookies (<code>k=v; k2=v2</code>), and User-Agent.</p>
          <input id="clrUrl" type="url" placeholder="https://example.com" />
          <textarea id="clrCookies" placeholder="cf_clearance=...; session=..."></textarea>
          <input id="clrUa" type="text" placeholder="User-Agent (optional)" />
          <button class="btn primary" onclick="sendClearance()">Send Clearance to TV</button>
        </div>
        <div class="card">
          <h2>Recent Activity</h2>
          <div id="logList" class="hint">Ready.</div>
        </div>
      </section>
    </main>
  </div>

  <div id="toast"></div>

  <script>
    const params = new URLSearchParams(location.search);
    let pin = params.get('pin') || localStorage.getItem('skystream_pin') || '';
    if (params.get('pin')) localStorage.setItem('skystream_pin', pin);
    let ws = null;
    const logs = [];

    function log(msg) {
      logs.unshift(new Date().toLocaleTimeString() + ' — ' + msg);
      if (logs.length > 15) logs.pop();
      document.getElementById('logList').innerHTML = logs.map(l => l.replace(/</g, '&lt;')).join('<br/>');
    }

    function toast(msg, isErr) {
      const el = document.getElementById('toast');
      el.textContent = msg;
      el.style.borderColor = isErr ? '#ef4444' : '#22c55e';
      el.style.display = 'block';
      clearTimeout(toast._t);
      toast._t = setTimeout(() => el.style.display = 'none', 2400);
    }

    function showTab(name) {
      document.querySelectorAll('.tab').forEach(b => b.classList.toggle('active', b.dataset.tab === name));
      document.querySelectorAll('.panel').forEach(p => p.classList.toggle('active', p.id === 'panel-' + name));
    }

    function setConnected(ok, text) {
      document.getElementById('wsDot').classList.toggle('ok', ok);
      document.getElementById('wsText').textContent = text;
    }

    function needPin(show) {
      document.getElementById('pinGate').classList.toggle('hidden', !show);
      document.getElementById('app').classList.toggle('hidden', show);
    }

    function savePin() {
      pin = document.getElementById('pinInput').value.trim();
      localStorage.setItem('skystream_pin', pin);
      needPin(false);
      connectWs();
    }

    function connectWs() {
      if (!pin) { needPin(true); return; }
      const proto = location.protocol === 'https:' ? 'wss://' : 'ws://';
      ws = new WebSocket(proto + location.host + '/ws?pin=' + encodeURIComponent(pin));
      ws.onopen = () => { setConnected(true, 'Connected'); needPin(false); log('Connected to TV'); };
      ws.onclose = (ev) => {
        setConnected(false, 'Offline');
        if (ev.code === 1008 || ev.code === 4401) {
          needPin(true);
          toast('Invalid pairing PIN', true);
          return;
        }
        setTimeout(connectWs, 2500);
      };
      ws.onerror = () => setConnected(false, 'Error');
    }

    async function apiPost(path, body) {
      const res = await fetch(path, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Companion-Pin': pin },
        body: JSON.stringify(body),
      });
      if (res.status === 401) { needPin(true); throw new Error('Invalid PIN'); }
      const data = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(data.error || ('HTTP ' + res.status));
      return data;
    }

    async function sendKey(key) {
      if (ws && ws.readyState === WebSocket.OPEN) {
        ws.send(JSON.stringify({ type: 'key', key }));
        return;
      }
      try { await apiPost('/api/remote', { key }); }
      catch (e) { toast(e.message, true); }
    }

    async function sendText(submit) {
      const input = document.getElementById('tvText');
      const text = input.value;
      if (!text.trim()) return;
      try {
        await apiPost('/api/text', { text, submit });
        toast(submit ? 'Search sent!' : 'Text sent!');
        log('Sent text (' + text.length + ' chars)');
        if (submit) input.value = '';
      } catch (e) { toast(e.message, true); }
    }

    async function addExtension() {
      const type = document.getElementById('extType').value;
      const url = document.getElementById('extUrl').value.trim();
      if (!url) { toast('Paste a URL or shortcode first', true); return; }
      try {
        await apiPost('/api/extension', { type, url });
        toast('Sent to TV!');
        log('Added ' + type + ': ' + url);
        document.getElementById('extUrl').value = '';
      } catch (e) { toast(e.message, true); }
    }

    async function uploadFile() {
      const input = document.getElementById('fileInput');
      const file = input.files && input.files[0];
      if (!file) { toast('Choose a .cs3 or .json file first', true); return; }
      try {
        const res = await fetch('/api/upload?filename=' + encodeURIComponent(file.name), {
          method: 'POST',
          headers: { 'X-Companion-Pin': pin, 'Content-Type': 'application/octet-stream' },
          body: await file.arrayBuffer(),
        });
        if (res.status === 401) { needPin(true); throw new Error('Invalid PIN'); }
        const data = await res.json().catch(() => ({}));
        if (!res.ok) throw new Error(data.error || ('HTTP ' + res.status));
        toast('Uploaded ' + file.name);
        log('Uploaded ' + file.name);
        input.value = '';
      } catch (e) { toast(e.message, true); }
    }

    async function sendClearance() {
      const url = document.getElementById('clrUrl').value.trim();
      const rawCookies = document.getElementById('clrCookies').value.trim();
      const userAgent = document.getElementById('clrUa').value.trim();
      if (!url || !rawCookies) { toast('URL and cookies are required', true); return; }
      try {
        await apiPost('/api/clearance', { url, cookies: rawCookies, userAgent: userAgent || null });
        toast('Clearance sent to TV!');
        log('Clearance sent for ' + url);
      } catch (e) { toast(e.message, true); }
    }

    if (!pin) needPin(true); else connectWs();
  </script>
</body>
</html>
''';
}

String _escapeHtml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');
