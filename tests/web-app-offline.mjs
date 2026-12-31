// Does templates/web-app/sw.js really work with no connection? Used by tests/web-app.test.sh.
// Usage: node tests/web-app-offline.mjs <a built app's folder>   (set CHROME if Chrome isn't at /usr/bin/google-chrome)
// Serves the folder itself, so it can go away, get stuck, break or change while the page is open.
import http from 'node:http';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import puppeteer from 'puppeteer-core';

const root = path.resolve(process.argv[2]);
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.svg': 'image/svg+xml', '.png': 'image/png', '.webmanifest': 'application/manifest+json' };
let mode = 'ok', title = '';
const server = http.createServer(async (req, res) => {
  if (mode === 'stuck') return; // never answers
  if (mode === 'gone') { req.socket.destroy(); return; }
  if (mode === 'error') { res.writeHead(500, { 'content-type': 'text/html' }).end('<title>Server error</title>'); return; }
  const name = path.basename(new URL(req.url, 'http://x').pathname) || 'index.html';
  try {
    let body = await readFile(path.join(root, name));
    if (title && name === 'index.html') body = String(body).replace(/<title>[^<]*/, '<title>' + title);
    res.writeHead(200, { 'content-type': TYPES[path.extname(name)] || 'text/plain' }).end(body);
  } catch { res.writeHead(404).end(); }
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const url = `http://127.0.0.1:${server.address().port}/`;
const browser = await puppeteer.launch({ executablePath: process.env.CHROME || '/usr/bin/google-chrome', headless: true, args: ['--no-sandbox'] });
let bad = 0;
const check = (name, good) => { if (!good) { bad++; console.log('      wrong: ' + name); } };
try {
  const page = await browser.newPage();
  const open = async (to = url) => { const start = Date.now(); await page.goto(to, { timeout: 15000 }).catch(() => {}); return { title: await page.title(), ms: Date.now() - start }; };
  await page.goto(url);
  // Another app at the same address: its saved files have to survive
  await page.evaluate(async () => { await caches.open('other-app-1.0.0'); await caches.open('demo-app-0.0.1'); const r = await navigator.serviceWorker.getRegistration(); if (r) await r.unregister(); });
  await page.goto(url);
  await page.evaluate(() => navigator.serviceWorker.ready);
  await page.waitForFunction(() => navigator.serviceWorker.controller, { timeout: 10000 });
  await page.waitForFunction(async () => !(await caches.keys()).includes('demo-app-0.0.1'), { timeout: 10000 }).catch(() => {});
  const names = await page.evaluate(() => caches.keys());
  check('its own old files are cleared', !names.includes('demo-app-0.0.1'));
  check("another app's files are left alone", names.includes('other-app-1.0.0'));
  mode = 'gone';
  check('opens with no connection', (await open()).title === 'Demo & Notes');
  check('index.html opens too', (await open(url + 'index.html')).title === 'Demo & Notes');
  check('the self-test opens too', (await open(url + 'selftest.html')).title === 'Demo & Notes self-test');
  mode = 'error';
  check('opens the saved page when the site has a problem', (await open()).title === 'Demo & Notes');
  mode = 'stuck';
  const slow = await open();
  check(`opens on a stuck connection after about 4 seconds (took ${slow.ms} ms)`, slow.title === 'Demo & Notes' && slow.ms > 3000 && slow.ms < 8000);
  server.closeAllConnections(); // let go of the stuck requests, the way a phone's network does in the end
  mode = 'ok'; title = 'New version';
  check('shows a new version right away when online', (await open()).title === 'New version');
  mode = 'gone';
  check('and saves it for offline', (await open()).title === 'New version');
} finally {
  await browser.close();
  server.closeAllConnections(); server.close();
}
process.exit(bad ? 1 : 0);
