import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const ROOT = path.dirname(fileURLToPath(import.meta.url));
const ART_DIR = process.env.PREVIEW_DIR || path.join(ROOT, 'preview');
const CHROME = process.env.CHROME_PATH || 'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe';
const FFMPEG = process.env.FFMPEG_PATH || 'ffmpeg';
const OUT_MP4 = process.env.OUT_MP4 || path.join(ROOT, 'dist', 'Flow-1.1-Promo.mp4');
fs.mkdirSync(ART_DIR, { recursive: true });

const FPS = 60;
const BPM = 134.0;
const BAR = (60.0 / BPM) * 4.0;
const DURATION = 40.0 * BAR; // 71.6418s exact!
const TOTAL_FRAMES = Math.round(FPS * DURATION); // 4299 frames
const PORT = 9337;
const PROFILE_DIR = path.join(ROOT, '_chrome_profile');
fs.rmSync(PROFILE_DIR, { recursive: true, force: true });
fs.mkdirSync(PROFILE_DIR, { recursive: true });
fs.mkdirSync(path.dirname(OUT_MP4), { recursive: true });

const PREVIEW_ONLY = process.argv.includes('--preview');

// Keyframes to export as crisp PNGs for visual QA & storyboard preview
const KEYFRAMES = new Map([
  [Math.round(3.15 * FPS), 'promo_v6_01_hook.png'],
  [Math.round(6.20 * FPS), 'promo_v6_02_hero.png'],
  [Math.round(10.60 * FPS), 'promo_v6_03_install.png'],
  [Math.round(17.20 * FPS), 'promo_v6_04_maint_fan.png'],
  [Math.round(24.20 * FPS), 'promo_v6_05_4k120.png'],
  [Math.round(31.80 * FPS), 'promo_v6_06a_collab_3d.png'],
  [Math.round(36.80 * FPS), 'promo_v6_06b_share_toggle.png'],
  [Math.round(43.00 * FPS), 'promo_v6_07_nics.png'],
  [Math.round(53.00 * FPS), 'promo_v6_08_roadmap.png'],
  [Math.round(57.60 * FPS), 'promo_v6_09_fake_end.png'],
  [Math.round(62.20 * FPS), 'promo_v6_10_twist.png'],
  [Math.round(66.50 * FPS), 'promo_v6_11_github_killshot.png'],
]);

async function waitForDevTools(port) {
  for (let i = 0; i < 60; i++) {
    try {
      const r = await fetch(`http://127.0.0.1:${port}/json/list`);
      if (r.ok) {
        const list = await r.json();
        const page = list.find(x => x.type === 'page' && x.webSocketDebuggerUrl);
        if (page) return page.webSocketDebuggerUrl;
      }
    } catch {}
    await new Promise(r => setTimeout(r, 150));
  }
  throw new Error('Chrome DevTools failed to start');
}

class CDP {
  constructor(ws) {
    this.ws = ws;
    this.id = 1;
    this.pending = new Map();
    ws.addEventListener('message', ev => {
      const msg = JSON.parse(ev.data);
      if (msg.id && this.pending.has(msg.id)) {
        const { resolve, reject } = this.pending.get(msg.id);
        this.pending.delete(msg.id);
        if (msg.error) reject(new Error(msg.error.message));
        else resolve(msg.result);
      }
    });
  }
  send(method, params = {}) {
    return new Promise((resolve, reject) => {
      const id = this.id++;
      this.pending.set(id, { resolve, reject });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }
}

async function main() {
  const t0 = Date.now();
  const pageUrl = pathToFileURL(path.join(ROOT, 'promo.html')).href;
  console.log('Launching headless Chrome for 1080p@60fps rendering...');
  const chrome = spawn(CHROME, [
    '--headless=new',
    `--remote-debugging-port=${PORT}`,
    `--user-data-dir=${PROFILE_DIR}`,
    '--window-size=1920,1080',
    '--force-device-scale-factor=1',
    '--hide-scrollbars',
    '--disable-background-timer-throttling',
    '--no-first-run',
    '--no-default-browser-check',
    pageUrl
  ], { stdio: 'ignore' });

  let ffmpeg = null;
  try {
    const wsUrl = await waitForDevTools(PORT);
    const ws = new WebSocket(wsUrl);
    await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
    const cdp = new CDP(ws);

    await cdp.send('Page.enable');
    await cdp.send('Emulation.setDeviceMetricsOverride', {
      width: 1920, height: 1080, deviceScaleFactor: 1, mobile: false
    });
    // Wait for all images & HarmonyOS Sans SC fonts to finish loading
    await cdp.send('Runtime.evaluate', {
      expression: 'Promise.all([document.fonts.ready, ...Array.from(document.images).map(i => i.complete ? Promise.resolve() : new Promise(r => { i.onload = i.onerror = r; }))])',
      awaitPromise: true
    });

    if (PREVIEW_ONLY) {
      for (const [f, fname] of KEYFRAMES.entries()) {
        const t = f / FPS;
        await cdp.send('Runtime.evaluate', { expression: `window.renderAt(${t.toFixed(5)});` });
        await new Promise(r => setTimeout(r, 40));
        const pngShot = await cdp.send('Page.captureScreenshot', { format: 'png', fromSurface: true });
        fs.writeFileSync(path.join(ART_DIR, fname), Buffer.from(pngShot.data, 'base64'));
        console.log(`Preview exported ${fname} (t=${t.toFixed(2)}s)`);
      }
      ws.close();
      console.log(`PREVIEW DONE in ${((Date.now() - t0) / 1000).toFixed(1)}s`);
      return;
    }

    const audioPath = path.join(ROOT, 'soundtrack.wav');
    ffmpeg = spawn(FFMPEG, [
      '-y',
      '-f', 'image2pipe',
      '-vcodec', 'mjpeg',
      '-framerate', String(FPS),
      '-i', 'pipe:0',
      '-i', audioPath,
      '-c:v', 'libx264',
      '-preset', 'medium',
      '-crf', '17',
      '-pix_fmt', 'yuv420p',
      '-c:a', 'aac',
      '-b:a', '256k',
      '-movflags', '+faststart',
      '-shortest',
      OUT_MP4
    ], { stdio: ['pipe', 'inherit', 'inherit'] });

    const ffDone = new Promise((res, rej) => {
      ffmpeg.on('close', code => code === 0 ? res() : rej(new Error(`ffmpeg exited ${code}`)));
      ffmpeg.on('error', rej);
    });

    for (let f = 0; f < TOTAL_FRAMES; f++) {
      const t = f / FPS;
      await cdp.send('Runtime.evaluate', {
        expression: `window.renderAt(${t.toFixed(5)});`
      });
      const shot = await cdp.send('Page.captureScreenshot', {
        format: 'jpeg',
        quality: 96,
        fromSurface: true
      });
      const buf = Buffer.from(shot.data, 'base64');
      if (!ffmpeg.stdin.write(buf)) {
        await new Promise(r => ffmpeg.stdin.once('drain', r));
      }

      if (KEYFRAMES.has(f)) {
        const pngShot = await cdp.send('Page.captureScreenshot', { format: 'png', fromSurface: true });
        fs.writeFileSync(path.join(ART_DIR, KEYFRAMES.get(f)), Buffer.from(pngShot.data, 'base64'));
      }

      if (f % 300 === 0 || f === TOTAL_FRAMES - 1) {
        const pct = ((f + 1) * 100 / TOTAL_FRAMES).toFixed(1);
        const sec = ((Date.now() - t0) / 1000).toFixed(1);
        console.log(`Rendered frame ${f + 1}/${TOTAL_FRAMES} (${pct}%) elapsed=${sec}s`);
      }
    }

    ffmpeg.stdin.end();
    await ffDone;
    ws.close();
    const stat = fs.statSync(OUT_MP4);
    console.log(`DONE! Output=${OUT_MP4} Size=${(stat.size / 1048576).toFixed(2)} MB TotalElapsed=${((Date.now() - t0) / 1000).toFixed(1)}s`);
  } finally {
    try { chrome.kill(); } catch {}
    setTimeout(() => { try { fs.rmSync(PROFILE_DIR, { recursive: true, force: true }); } catch {} }, 500);
  }
}

main().catch(err => { console.error(err); process.exit(1); });
