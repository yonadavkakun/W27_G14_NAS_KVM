// The KVM web page served by the ESP32-S3 at "/".
// Stage 1: live video + tap/click on the image -> mouse click at that point on the computer.
// Stage 2: keyboard – text box, special keys, and a "live keyboard" mode that forwards key presses.
// Stage 3: calibration – tap the 4 screen corners once; the board then maps every tap through a perspective
//          transform. The page always sends IMAGE coordinates and draws the calibrated outline over the video.
// The video comes from port 81 (/stream); commands go to port 80 (/input).
#pragma once

static const char KVM_PAGE[] = R"rawliteral(<!doctype html>
<html lang="en"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>NAS KVM</title>
<style>
  :root { --bg:#111; --fg:#eee; --muted:#999; --accent:#3b82f6; --bar:#1d1d1d; }
  * { box-sizing:border-box; }
  body { margin:0; background:var(--bg); color:var(--fg); font:15px system-ui, sans-serif; }
  header { display:flex; flex-wrap:wrap; gap:8px; align-items:center; padding:8px 12px; background:var(--bar); }
  header h1 { font-size:16px; margin:0 8px 0 0; }
  button { background:#333; color:var(--fg); border:1px solid #444; border-radius:6px; padding:6px 12px; font-size:14px; }
  button.on { background:var(--accent); border-color:var(--accent); }
  #wrap { padding:8px; }
  #view { position:relative; }
  #overlay { position:absolute; inset:0; width:100%; height:100%; pointer-events:none; }
  #calPoly { fill:rgba(59,130,246,0.08); stroke:#3b82f6; stroke-width:2; vector-effect:non-scaling-stroke; }
  #calDots circle { fill:#f59e0b; stroke:#000; stroke-width:1; vector-effect:non-scaling-stroke; }
  #calInfo.warn { color:#f59e0b; }
  button.active { background:#f59e0b; border-color:#f59e0b; color:#000; }
  #screen { display:block; width:100%; height:auto; background:#000; cursor:crosshair;
            touch-action:manipulation; user-select:none; -webkit-user-select:none; }
  #status { padding:6px 12px; color:var(--muted); font-size:13px; }
  #offline { display:none; aspect-ratio:16/9; width:100%; background:#000; color:var(--muted);
             align-items:center; justify-content:center; text-align:center; font-size:16px; }
  section { padding:8px 12px; display:flex; flex-wrap:wrap; gap:6px; align-items:center; }
  section h2 { width:100%; font-size:14px; margin:4px 0 0; color:var(--muted); font-weight:600; }
  #text { flex:1; min-width:180px; background:#222; color:var(--fg); border:1px solid #444;
          border-radius:6px; padding:7px 10px; font-size:15px; }
  .note { width:100%; color:var(--muted); font-size:12px; }
  select, input[type=range] { background:#222; color:var(--fg); border:1px solid #444; border-radius:6px; padding:4px; }
  #fps { color:var(--fg); font-variant-numeric:tabular-nums; }
</style></head>
<body>
<header>
  <h1>NAS KVM</h1>
  <span>Tap action:</span>
  <button id="m-left" class="on" onclick="setMode('left')">Left click</button>
  <button id="m-right" onclick="setMode('right')">Right click</button>
  <button id="m-dbl" onclick="setMode('dbl')">Double click</button>
</header>
<div id="wrap">
  <div id="view">
    <img id="screen" alt="">
    <svg id="overlay" viewBox="0 0 32767 32767" preserveAspectRatio="none">
      <polygon id="calPoly" points="" style="display:none"></polygon>
      <g id="calDots"></g>
    </svg>
  </div>
  <div id="offline">Video disconnected<br>reconnecting...</div>
</div>
<div id="status">Connecting to the camera...</div>
<section>
  <h2>NAS power</h2>
  <span id="nasState">…</span>
  <button id="wakeBtn" onclick="wakeNas()">Wake NAS</button>
  <span id="nasMsg" class="note"></span>
</section>
<section>
  <h2>Calibration</h2>
  <button id="calBtn" onclick="startCalibration()">Calibrate</button>
  <button onclick="clearCalibration()">Clear calibration</button>
  <span id="calInfo">Not calibrated: taps map to the whole camera image.</span>
  <span class="note">Calibrate once after placing the camera: tap the 4 corners of the monitor's screen in the video.
    Re-calibrate if the camera moves, or after changing Mirror/Flip or between 16:9 (1280x720) and the other resolutions.</span>
</section>
<section>
  <h2>Video</h2>
  <label>Mode
    <select id="vmode" onchange="setVideoMode(this.value)">
      <option value="pull">Low latency</option>
      <option value="stream">Smooth stream</option>
    </select>
  </label>
  <label>Resolution
    <select id="res" onchange="setVideo()">
      <option value="qvga">320x240</option><option value="vga">640x480</option>
      <option value="svga">800x600</option><option value="xga">1024x768</option>
      <option value="hd">1280x720</option><option value="sxga">1280x1024</option>
      <option value="uxga">1600x1200</option>
    </select>
  </label>
  <label>Quality <input type="range" id="q" min="4" max="63" step="1" onchange="setVideo()" oninput="qVal.textContent=this.value">
    <span id="qVal"></span></label>
  <label><input type="checkbox" id="mirror" onchange="setVideo()"> Mirror</label>
  <label><input type="checkbox" id="flip" onchange="setVideo()"> Flip</label>
  <span id="fps">– FPS</span>
  <span class="note">Low latency: the page asks for the next frame only after showing the current one, so the picture
    is never behind (best for controlling the computer, and on slow networks). Smooth stream: the board pushes frames
    continuously – smoother motion, but on a slow network the picture can fall a second or two behind.</span>
  <span class="note">Quality: lower number = sharper image but bigger frames and fewer FPS. Settings are saved on the board.
    The OV2640 sensor itself is limited to ~15 FPS above 800x600, and ~30 FPS at 800x600 and below.</span>
</section>
<section>
  <h2>Keyboard</h2>
  <input id="text" placeholder="Text to type on the computer" autocomplete="off">
  <button onclick="sendText(false)">Type</button>
  <button onclick="sendText(true)">Type + Enter</button>
  <span class="note">English letters, digits and symbols only (the computer's keyboard layout must be English).</span>
</section>
<section>
  <h2>Keys</h2>
  <button onclick="key('enter')">Enter</button>
  <button onclick="key('esc')">Esc</button>
  <button onclick="key('tab')">Tab</button>
  <button onclick="key('backspace')">Backspace</button>
  <button onclick="key('up')">&uarr;</button>
  <button onclick="key('down')">&darr;</button>
  <button onclick="key('left')">&larr;</button>
  <button onclick="key('right')">&rarr;</button>
  <button onclick="key('win')">Win</button>
  <button onclick="key('alttab')">Alt+Tab</button>
  <button onclick="confirm('Send Ctrl+Alt+Del to the computer?') && key('ctrlaltdel')">Ctrl+Alt+Del</button>
</section>
<section>
  <h2>BIOS / boot</h2>
  <button onclick="key('f1')">F1</button>
  <button onclick="key('f2')">F2</button>
  <button onclick="key('f10')">F10</button>
  <button onclick="key('f12')">F12</button>
  <button onclick="key('delete')">Del</button>
</section>
<section>
  <label><input type="checkbox" id="live"> Live keyboard: forward my key presses to the computer</label>
  <span class="note">Works from a computer with a physical keyboard. Click outside the text box first.</span>
</section>
<script>
const img = document.getElementById('screen');
const statusEl = document.getElementById('status');
// KVM_TOKEN: the page is opened as http://<board>/?auth=<token>; every request carries it on.
const AUTH = new URLSearchParams(location.search).get('auth') || '';
function A(u) { return AUTH ? u + (u.includes('?') ? '&' : '?') + 'auth=' + encodeURIComponent(AUTH) : u; }
const streamUrl = A('http://' + location.hostname + ':81/stream');
let mode = 'left';

function setMode(m) {
  mode = m;
  for (const id of ['left','right','dbl'])
    document.getElementById('m-' + id).classList.toggle('on', id === m);
}

// Video: a plain MJPEG stream in an <img>, like the CameraWebServer example.
// The board streams to one viewer at a time, so on page load we ask it once to drop any old viewer
// (e.g. a forgotten tab). After that we only reconnect if the stream really drops.
// If the video drops, don't leave the last frame on screen (it would look live): hide it and show
// "Video disconnected" until a new frame arrives.
const offlineEl = document.getElementById('offline');
let live = false, reconnectTimer = null;
function showVideo() {
  live = true;
  img.style.display = 'block';
  offlineEl.style.display = 'none';
  statusEl.textContent = 'Live. Tap the image to click on the computer.';
}
function showDisconnected() {
  live = false;
  img.removeAttribute('src');               // drop the last frame
  img.style.display = 'none';
  offlineEl.style.display = 'flex';
  statusEl.textContent = 'Video disconnected, reconnecting...';
  clearTimeout(reconnectTimer);
  if (videoMode === 'stream') reconnectTimer = setTimeout(startStream, 2000);   // pull mode retries by itself
}

// Two video modes:
//  'pull'   (default) – fetch one frame from :81/frame, show it, then fetch the next. Nothing can pile up in the
//            network, so the picture is never behind, even on a slow phone hotspot.
//  'stream' – MJPEG from :81/stream: the board pushes frames continuously. Smoother, but on a slow network frames
//            queue up and the picture can lag a second or two behind the clicks.
const frameUrl = A('http://' + location.hostname + ':81/frame');
let videoMode = 'pull', pullGen = 0, lastFrameUrl = null;

function startStream() {                    // MJPEG mode
  if (!live) statusEl.textContent = 'Connecting to the camera...';
  img.onload = showVideo;
  img.onerror = () => { if (img.getAttribute('src')) showDisconnected(); };
  img.src = streamUrl;
}
async function pullLoop(gen) {              // low-latency mode
  img.onload = null; img.onerror = null;
  let fails = 0;
  while (videoMode === 'pull' && gen === pullGen) {
    try {
      const r = await fetch(frameUrl, { cache: 'no-store', signal: AbortSignal.timeout(5000) });
      if (!r.ok) throw new Error('HTTP ' + r.status);
      const url = URL.createObjectURL(await r.blob());
      if (gen !== pullGen) { URL.revokeObjectURL(url); break; }
      await new Promise((resolve, reject) => { img.onload = resolve; img.onerror = reject; img.src = url; });
      if (lastFrameUrl) URL.revokeObjectURL(lastFrameUrl);
      lastFrameUrl = url;
      fails = 0;
      if (!live) showVideo();
    } catch (e) {
      if (gen !== pullGen) break;
      if (++fails >= 2 && live) showDisconnected();
      await new Promise(r => setTimeout(r, 1000));
    }
  }
}
function startVideo() {
  pullGen++;
  clearTimeout(reconnectTimer);
  if (videoMode === 'pull') pullLoop(pullGen);
  else startStream();
}
function setVideoMode(m) {
  videoMode = m;
  img.removeAttribute('src');               // closes an open MJPEG connection
  live = false;
  startVideo();
}
fetch(A('/takeover')).catch(() => {}).finally(() => setTimeout(startVideo, 300));

// ---------- NAS power (Wake-on-LAN through this board) ----------
const NAS_LABEL = {on:'On', off:'Off', waking:'Waking…', no_response:'No response'};
async function pollNas() {
  try {
    const s = await (await fetch('/nas/status', { cache: 'no-store' })).json();
    let t = 'NAS: ' + (NAS_LABEL[s.state] || s.state);
    if (s.state === 'waking') t += ' (' + s.since_wake_s + ' s since the packet)';
    if (s.state === 'on' && s.last_boot_s) t += ' (came up ' + s.last_boot_s + ' s after the packet)';
    if (s.nas_ip === '0.0.0.0') t += ' – NAS IP unknown, can\'t check whether it is up';
    document.getElementById('nasState').textContent = t;
    document.getElementById('wakeBtn').disabled = s.state === 'on' || s.state === 'waking';
  } catch (e) { document.getElementById('nasState').textContent = 'NAS: board unreachable'; }
}
async function wakeNas() {
  const msg = document.getElementById('nasMsg');
  msg.textContent = 'Sending…';
  try {
    const r = await (await fetch('/nas/wake', { method: 'POST' })).json();
    msg.textContent = { sent: 'Magic packet sent', already_on: 'The NAS is already on', error: 'Send failed' }[r.result] || r.result;
  } catch (e) { msg.textContent = 'Board unreachable'; }
  pollNas();
}
setInterval(pollNas, 3000);
pollNas();

// ---------- Video settings + live FPS ----------
const resEl = document.getElementById('res'), qEl = document.getElementById('q');
const qVal = document.getElementById('qVal'), fpsEl = document.getElementById('fps');
const mirrorEl = document.getElementById('mirror'), flipEl = document.getElementById('flip');
let settingsLoaded = false, missed = 0;
// A stream can also die silently (board restarted, Wi-Fi dropped) without an image error.
// The board reports whether it is streaming; two bad answers in a row = disconnected.
async function pollStatus() {
  try {
    const s = await (await fetch('/status', { signal: AbortSignal.timeout(1500) })).json();
    fpsEl.textContent = s.streaming
      ? `${s.fps.toFixed(1)} FPS · ${s.kb_per_frame} KB/frame · ${Math.round(s.fps * s.kb_per_frame)} KB/s`
      : 'not streaming';
    missed = s.streaming ? 0 : missed + 1;
    showCalibration(s);
    if (!settingsLoaded) {
      resEl.value = s.res; qEl.value = s.q; qVal.textContent = s.q;
      mirrorEl.checked = !!s.mirror; flipEl.checked = !!s.flip; settingsLoaded = true;
    }
  } catch (e) { fpsEl.textContent = 'board unreachable'; missed++; }
  if (live && missed >= 2) showDisconnected();
}
setInterval(pollStatus, 2000);
pollStatus();
async function setVideo() {
  qVal.textContent = qEl.value;
  const m = mirrorEl.checked ? 1 : 0, f = flipEl.checked ? 1 : 0;
  await call(A(`/video?res=${resEl.value}&q=${qEl.value}&mirror=${m}&flip=${f}`),
             `video ${resEl.options[resEl.selectedIndex].text}, quality ${qEl.value}, mirror ${m}, flip ${f}`);
}

// Tap position inside the image -> 0..32767 IMAGE coordinates. The board maps them to the screen
// (through the calibration, if there is one).
function imageCoords(e) {
  const r = img.getBoundingClientRect();
  const fx = Math.min(Math.max((e.clientX - r.left) / r.width, 0), 1);
  const fy = Math.min(Math.max((e.clientY - r.top) / r.height, 0), 1);
  return [Math.round(fx * 32767), Math.round(fy * 32767)];
}

// ---------- Stage 3: calibration ----------
const CORNER_NAMES = ['TOP-LEFT', 'TOP-RIGHT', 'BOTTOM-RIGHT', 'BOTTOM-LEFT'];
const calInfo = document.getElementById('calInfo'), calBtn = document.getElementById('calBtn');
const calPoly = document.getElementById('calPoly'), calDots = document.getElementById('calDots');
let calMode = false, calPoints = [];

function drawDots(points) {
  calDots.innerHTML = points.map(([x, y]) =>
    `<circle cx="${x}" cy="${y}" r="300"></circle>`).join('');
}
function drawOutline(corners) {               // corners: flat [x0,y0,...,x3,y3] or null
  if (!corners) { calPoly.style.display = 'none'; return; }
  const pts = [];
  for (let i = 0; i < 8; i += 2) pts.push(corners[i] + ',' + corners[i + 1]);
  calPoly.setAttribute('points', pts.join(' '));
  calPoly.style.display = '';
}
function startCalibration() {
  calMode = true; calPoints = [];
  calBtn.classList.add('active');
  drawOutline(null); drawDots([]);
  calInfo.className = '';
  calInfo.textContent = `Calibrating: tap the ${CORNER_NAMES[0]} corner of the screen (1/4).`;
}
async function addCalibrationPoint(x, y) {
  calPoints.push([x, y]);
  drawDots(calPoints);
  if (calPoints.length < 4) {
    calInfo.textContent = `Calibrating: tap the ${CORNER_NAMES[calPoints.length]} corner of the screen (${calPoints.length + 1}/4).`;
    return;
  }
  calMode = false;
  calBtn.classList.remove('active');
  const flat = calPoints.flat();
  const res = await fetch(A('/calibrate?c=' + flat.join(',')));
  if (res.ok) { calInfo.textContent = 'Calibrated.'; drawOutline(flat); }
  else { calInfo.className = 'warn'; calInfo.textContent = 'Calibration failed: ' + await res.text() + ' – try again.'; }
  drawDots([]);
  calStatusKnown = false;                     // refresh from /status
}
async function clearCalibration() {
  calMode = false; calBtn.classList.remove('active'); drawDots([]);
  await call(A('/calibrate?clear=1'), 'calibration cleared');
  drawOutline(null);
  calStatusKnown = false;
}
let calStatusKnown = false;
function showCalibration(s) {                 // called from pollStatus with the board's /status
  if (calMode) return;
  if (s.calibrated) {
    calInfo.className = ''; calInfo.textContent = 'Calibrated: taps are mapped to the screen.';
    drawOutline(s.cal);
  } else if (s.cal_stale) {
    calInfo.className = 'warn';
    calInfo.textContent = 'The calibration was made with other video settings (aspect ratio / mirror / flip) – re-calibrate.';
    drawOutline(null);
  } else {
    calInfo.className = ''; calInfo.textContent = 'Not calibrated: taps map to the whole camera image.';
    drawOutline(null);
  }
  calStatusKnown = true;
}

img.addEventListener('click', async (e) => {
  const [x, y] = imageCoords(e);
  if (calMode) { addCalibrationPoint(x, y); return; }
  const t = mode === 'dbl' ? 'dbl' : 'click';
  const b = mode === 'right' ? 2 : 1;
  const t0 = performance.now();
  try {
    const res = await fetch(A(`/input?t=${t}&x=${x}&y=${y}&b=${b}`));
    const ms = Math.round(performance.now() - t0);
    const body = await res.text();
    statusEl.textContent = !res.ok ? `Error: ${body}`
      : body === 'outside' ? 'That tap is outside the screen (not sent).'
      : `${mode} click – ${ms} ms`;
  } catch (err) {
    statusEl.textContent = 'Could not reach the board: ' + err;
  }
});
img.addEventListener('contextmenu', (e) => e.preventDefault());   // no browser menu on long press

// ---------- Stage 2: keyboard ----------
async function call(url, label) {
  const t0 = performance.now();
  try {
    const res = await fetch(url);
    const ms = Math.round(performance.now() - t0);
    statusEl.textContent = res.ok ? `${label} – ${ms} ms` : `Error: ${await res.text()}`;
    return res.ok;
  } catch (err) {
    statusEl.textContent = 'Could not reach the board: ' + err;
    return false;
  }
}
function key(k) { return call(A('/key?k=' + k), 'key ' + k); }

const textEl = document.getElementById('text');
async function sendText(withEnter) {
  const s = textEl.value;
  if (s && !(await call(A('/type?s=' + encodeURIComponent(s)), `typed ${s.length} characters`))) return;
  if (withEnter) await key('enter');
  textEl.value = '';
}
textEl.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); sendText(true); } });

// Live keyboard: forward key presses (outside the text box) to the computer
const KEY_MAP = { Enter:'enter', Escape:'esc', Tab:'tab', Backspace:'backspace', Delete:'delete',
  ArrowUp:'up', ArrowDown:'down', ArrowLeft:'left', ArrowRight:'right', Home:'home', End:'end',
  PageUp:'pgup', PageDown:'pgdn', F1:'f1', F2:'f2', F3:'f3', F4:'f4', F5:'f5', F6:'f6', F7:'f7',
  F8:'f8', F9:'f9', F10:'f10', F11:'f11', F12:'f12' };
document.addEventListener('keydown', (e) => {
  if (!document.getElementById('live').checked || e.target === textEl) return;
  if (e.ctrlKey || e.altKey || e.metaKey) return;          // leave browser shortcuts alone
  if (KEY_MAP[e.key]) { e.preventDefault(); key(KEY_MAP[e.key]); }
  else if (e.key.length === 1) { e.preventDefault(); call(A('/type?s=' + encodeURIComponent(e.key)), 'typed ' + e.key); }
});
</script>
</body></html>
)rawliteral";
