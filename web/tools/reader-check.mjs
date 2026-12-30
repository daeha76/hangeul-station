// 넘겨보기(읽기 화면) 점검: web/build.sh 로 만든 묶음(web/dist/studio)을 그대로 띄우고, 앱이 하는 순서대로
// 문서를 넣은 뒤 키와 단추를 눌러 본다. 화면에 창을 띄우지 않는다.
//   node web/tools/reader-check.mjs [스크린샷 폴더]
// 문서: 편집기 저장소에 든 공개 예제(public/samples)
import { createRequire } from 'node:module';
import { createServer } from 'node:http';
import { existsSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const here = path.dirname(fileURLToPath(import.meta.url));
const vendor = path.join(here, '../.vendor/rhwp-0.9.2/rhwp-studio');
const puppeteer = createRequire(path.join(vendor, 'package.json'))('puppeteer-core');
const dist = path.join(here, '../dist/studio');
const shots = process.argv[2];
const CHROME = process.env.CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.wasm': 'application/wasm', '.woff2': 'font/woff2' };

const server = createServer((request, response) => {
  const file = path.join(dist, path.normalize(decodeURIComponent(new URL(request.url, 'http://x').pathname)));
  if (!file.startsWith(dist) || !existsSync(file)) { response.writeHead(404).end(); return; }
  response.writeHead(200, { 'content-type': TYPES[path.extname(file)] ?? 'application/octet-stream' }).end(readFileSync(file));
}).listen(0, '127.0.0.1');
await new Promise(resolve => server.once('listening', resolve));
const url = `http://127.0.0.1:${server.address().port}/index.html`;
const browser = await puppeteer.launch({ headless: true, executablePath: CHROME, args: ['--disable-frame-rate-limit'] });
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
const results = [];
const check = (name, ok, detail = '') => { results.push(ok); console.log(ok ? 'PASS' : 'FAIL', name, detail); };

async function openWindow({ reader }) {
  const page = await browser.newPage();
  await page.setViewport({ width: 1280, height: 860 });
  page.errors = [];
  page.on('pageerror', error => page.errors.push(String(error)));
  page.on('console', message => { if (message.type() === 'error') page.errors.push(message.text()); });
  await page.evaluateOnNewDocument(start => {
    // 앱의 startInReaderScript. 크롬은 <html>이 생기기 전에 부르므로 생기는 순간 찍는다
    if (start) new MutationObserver((_, watcher) => {
      if (!document.documentElement) return;
      watcher.disconnect(); document.documentElement.dataset.reader = 'opening';
    }).observe(document, { childList: true });
    const listeners = new Set();
    window.__msgs = [];
    window.rhwpDesktopHost = Object.freeze({
      version: 1, postMessage(m) { window.__msgs.push(m); }, subscribe(l) { listeners.add(l); return () => listeners.delete(l); },
    });
    let id = 0;
    window.__request = async (method, params = {}) => {
      const mine = `t-${++id}`;
      for (const l of listeners) l({ version: 1, kind: 'request', id: mine, method, params });
      for (;;) {
        const found = window.__msgs.find(m => m.kind === 'response' && m.id === mine);
        if (found) { if (!found.ok) throw new Error(found.error); return found.result; }
        await new Promise(r => setTimeout(r, 10));
      }
    };
    // 글꼴 안내 창은 앱의 자동 점검처럼 닫는다
    document.addEventListener('DOMContentLoaded', () => new MutationObserver(() => document.querySelectorAll('.modal-overlay').forEach(o => {
      if (/글꼴|복구/.test(o.querySelector('.dialog-title')?.textContent || '')) o.querySelector('.dialog-close')?.click();
    })).observe(document.body, { childList: true, subtree: true }));
  }, reader);
  await page.goto(url);
  await page.waitForFunction(() => window.__msgs.some(m => m.event === 'ready' || m.event === 'failed'), { timeout: 30000 });
  return page;
}
const load = (page, name) => page.evaluate(async (fileName, bytes) => {
  const raw = atob(bytes);
  await window.__request('load.begin', { fileName, byteLength: raw.length });
  const CHUNK = 768 * 1024;
  for (let offset = 0; offset < raw.length; offset += CHUNK) {
    await window.__request('load.chunk', { offset, bytes: btoa(raw.slice(offset, offset + CHUNK)) });
  }
  return window.__request('load.commit');
}, name, readFileSync(path.join(vendor, 'public/samples', name)).toString('base64'));
const state = page => page.evaluate(() => {
  const root = document.getElementById('reader');
  const view = root?.querySelector('.reader-view');
  const box = view?.getBoundingClientRect();
  const centered = box && [...root.querySelectorAll('.reader-page')].find(p => {
    const b = p.getBoundingClientRect();
    return b.top <= box.top + box.height / 2 && b.bottom >= box.top + box.height / 2 && b.left <= box.left + box.width / 2 && b.right >= box.left + box.width / 2;
  });
  return {
    mode: document.documentElement.dataset.reader ?? 'edit',
    page: root ? Number(root.querySelector('footer input').value) : null,
    total: root?.querySelector('footer span').textContent,
    centered: centered ? Number(centered.dataset.page) + 1 : null,
    drawn: !!centered?.querySelector('svg'),
    pages: root?.querySelectorAll('.reader-page').length,
    active: document.activeElement?.className || document.activeElement?.tagName,
  };
});
const press = async (page, ...keys) => { for (const key of keys) await page.keyboard.press(key); await wait(700); return state(page); };
const click = async (page, label) => {
  await page.evaluate(text => [...document.querySelectorAll('#reader button')].find(b => b.textContent === text).click(), label);
  await wait(500);
  return state(page);
};
const shot = async (page, name) => { if (shots) await page.screenshot({ path: path.join(shots, `${name}.png`) }); };
const settled = async page => { await page.waitForFunction(() => document.querySelector('#reader .reader-page svg'), { timeout: 20000 }); await wait(400); };

// 1. 파일을 연 창
const page = await openWindow({ reader: true });
let s = await state(page);
check('불러오기 전에는 편집 화면 대신 여는 중 화면', s.mode === 'opening' && await page.evaluate(() => getComputedStyle(document.getElementById('studio-root')).visibility === 'hidden'));
const loaded = await load(page, 'biz_plan.hwp');
await settled(page);
s = await state(page);
check('파일은 넘겨보기로 열리고 앱도 안다', s.mode === 'open' && s.page === 1 && s.drawn && loaded.dirty === false
  && await page.evaluate(() => window.__msgs.filter(m => m.event === 'changed').at(-1)?.value.reader === true), JSON.stringify(s));
await shot(page, 'open');
s = await press(page, 'PageDown'); check('Page Down 한 번에 한 쪽', s.page === 2 && s.centered === 2 && s.drawn, JSON.stringify(s));
s = await press(page, 'PageDown', 'PageDown', 'PageUp'); check('빠르게 눌러도 번호가 밀리지 않음', s.page === 3 && s.centered === 3, JSON.stringify(s));
s = await press(page, 'End'); check('End 마지막 쪽', s.page === 6 && s.centered === 6 && s.drawn, JSON.stringify(s));
s = await press(page, 'PageDown'); check('마지막 쪽에서 멈춤', s.page === 6);
s = await press(page, 'Home'); check('Home 첫 쪽', s.page === 1 && s.centered === 1);
s = await click(page, '가로'); s = await press(page, 'PageDown', 'PageDown'); check('가로로 넘기기', s.page === 3 && s.centered === 3, JSON.stringify(s));
await shot(page, 'horizontal');
s = await click(page, '두 쪽'); s = await press(page, 'PageDown'); check('두 쪽씩 넘기기', s.page === 5, JSON.stringify(s));
await shot(page, 'spread');
await click(page, '두 쪽'); await click(page, '세로'); await press(page, 'Home'); await click(page, '폭 맞춤');
const read = [];
for (let i = 0; i < 3; i++) read.push((await press(page, 'Space')).page);
check('폭 맞춤에서 스페이스는 쪽을 다 읽고 넘어감', read[0] === 1 && read[2] === 2, JSON.stringify(read));
await shot(page, 'fit-width');
await page.mouse.move(640, 430); await page.mouse.wheel({ deltaY: 4000 }); await wait(500);
s = await state(page); check('휠로 굴리면 쪽 번호가 따라옴', s.page === s.centered && s.page > 2, JSON.stringify(s));
await click(page, '폭 맞춤');
await page.click('#reader footer input'); await page.keyboard.type('5'); s = await press(page, 'Enter');
check('쪽 번호를 적어 이동', s.page === 5 && s.centered === 5 && s.active === 'reader-view', JSON.stringify(s));

// 2. 뒤에 있는 편집기로 키가 새지 않는다
const seq = () => page.evaluate(async () => { const v = await window.__request('state'); return `${v.changeSeq}/${v.dirty}`; });
const before = await seq();
await page.keyboard.type('abc'); await press(page, 'Backspace', 'Delete', 'Enter');
for (const key of ['e', 'y', 'v', 'z']) { await page.keyboard.down('Control'); await page.keyboard.press(key); await page.keyboard.up('Control'); }
check('글자·지우기·단축키가 문서를 바꾸지 않음', before === await seq(), `${before} → ${await seq()}`);

// 3. 인쇄·PDF 부탁이 앱으로 간다
const commands = () => page.evaluate(() => window.__msgs.filter(m => m.kind === 'command').map(m => m.command));
await click(page, '인쇄'); await click(page, 'PDF로 저장');
check('인쇄·PDF는 앱의 창으로', JSON.stringify(await commands()) === '["print","exportPdf"]', JSON.stringify(await commands()));
const printed = await page.evaluate(async () => (await window.__request('print.pages')).pages.length);
check('넘겨보기 중에도 인쇄 쪽을 만든다', printed === 6, String(printed));

// 4. 보던 쪽에서 수정하고 돌아온다
await click(page, '수정하기'); await wait(500);
s = await state(page);
const status = await page.evaluate(() => document.getElementById('sb-page').textContent);
// 편집기 상태 표시줄은 문서가 매긴 쪽 번호를 쓴다: 이 문서의 다섯째 장은 "3쪽"이다
check('수정하기는 보던 쪽에서', s.mode === 'edit' && status.startsWith('3 /'), JSON.stringify([s.mode, status, s.active]));
await shot(page, 'edit');
await page.keyboard.type('Q'); await wait(600);
const after = await page.evaluate(() => document.getElementById('sb-page').textContent);
check('바로 글자가 들어가고 화면이 튀지 않음', (await seq()).endsWith('true') && after.startsWith('3 /'), `${await seq()} ${after}`);
await page.evaluate(() => window.__request('reader', { open: true })); await settled(page);
s = await state(page);
check('앱 메뉴로 다시 넘겨보기, 같은 쪽', s.mode === 'open' && s.page === 5 && s.drawn, JSON.stringify(s));
check('고친 글이 넘겨보기에도 보임', await page.evaluate(() => [...document.querySelectorAll('.reader-page[data-page="4"] svg text')].some(t => t.textContent.includes('Q'))));
check('스크립트 오류 없음', page.errors.length === 0, page.errors.slice(0, 3).join(' | '));
await page.close();

// 5. 새 문서는 바로 수정 화면
const blank = await openWindow({ reader: false });
s = await state(blank); check('새 문서는 수정 화면', s.mode === 'edit' && s.pages === undefined, JSON.stringify(s));
await blank.close();

// 6. 열지 못한 파일은 넘겨보기에 갇히지 않는다
const broken = await openWindow({ reader: true });
const failed = await broken.evaluate(async () => {
  await window.__request('load.begin', { fileName: 'x.hwp', byteLength: 3 });
  await window.__request('load.chunk', { offset: 0, bytes: btoa('abc') });
  return window.__request('load.commit').then(() => 'ok', error => error.message);
});
check('깨진 파일은 오류를 알리고 화면을 푼다', failed !== 'ok' && (await state(broken)).mode === 'edit', failed.slice(0, 60));
await broken.close();

// 7. 다른 문서들도 모든 쪽이 그려진다
for (const name of ['kps-ai.hwp', 'form-002.hwpx', 'BlogForm_BookReview.hwp']) {
  const other = await openWindow({ reader: true });
  await load(other, name); await settled(other);
  const count = Number((await state(other)).total.replace(/\D/g, ''));
  let blankPages = 0; let slowest = 0;
  for (let i = 1; i <= count; i++) {
    const started = Date.now();
    await other.waitForFunction(n => document.querySelector(`.reader-page[data-page="${n - 1}"] svg`), { timeout: 5000 }, i).catch(() => { blankPages++; });
    slowest = Math.max(slowest, Date.now() - started);
    if (i < count) await other.keyboard.press('PageDown');
  }
  await wait(600); s = await state(other);
  check(`${name} ${count}쪽 모두 그림`, blankPages === 0 && s.page === count && s.pages < 12 && other.errors.length === 0, `가장 느린 쪽 ${slowest}ms ${other.errors[0] ?? ''}`);
  await shot(other, name.replace(/\W/g, '_'));
  await other.close();
}
await browser.close(); server.close();
console.log(`${results.filter(Boolean).length}/${results.length}`);
process.exit(results.every(Boolean) ? 0 : 1);
