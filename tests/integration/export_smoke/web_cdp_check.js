// 用真实 Chrome（Playwright-Core）加载 Web 导出，走「主菜单 → 真实点击开始游戏 → 进入对局」：
//   1) 等主菜单就绪（控制台 <console> 出现 [MENU] READY 与 [MENU] LAYOUT）→ 截主菜单图；
//   2) 按 LAYOUT 打印的「开始游戏」按钮在视口坐标里的位置，换算到 canvas 屏幕坐标，用鼠标按下/抬起真实点击；
//   3) 等 [CLIENT] STATE_FIRST（浏览器端经 ws 连上服务端并收到首帧 state）→ 截对局图。
// 输出全部浏览器控制台行（带 [console] 前缀）供调用方 grep 断言；结果标记 [CDP] RESULT ...
// 用法：node web_cdp_check.js <shot_menu> [url] [wait_ms] [shot_game]
// 依赖：本机 Chrome + playwright-core（默认找 WORKBUDDY 自带路径，可用 PW_CORE=... 覆盖）。
// 退出码：0 成功；2 缺依赖；3 菜单未就绪；4 点击后未进入对局；1 其他异常。
const shotMenu = process.argv[2] || 'menu_shot.png';
const url = process.argv[3] || 'http://127.0.0.1:8955/index.html';
const waitMs = parseInt(process.argv[4] || '20000', 10);
const shotGame = process.argv[5] || '';
const pwPath = process.env.PW_CORE || 'C://Users//12491//.workbuddy//binaries//node//versions//22.23.4-6//node_modules//@playwright//cli//node_modules//playwright-core';
let pw;
try { pw = require(pwPath); } catch (e) { console.log('[CDP] SKIP no playwright-core:', e.message); process.exit(2); }

const lines = [];
const waiters = [];
function onLine(text) {
  lines.push(text);
  for (let i = waiters.length - 1; i >= 0; i--) {
    if (waiters[i].re.test(text)) { const w = waiters.splice(i, 1)[0]; clearTimeout(w.timer); w.resolve(text); }
  }
}
function waitLine(re, timeoutMs) {
  for (const l of lines) { if (re.test(l)) return Promise.resolve(l); }
  return new Promise((resolve) => {
    const w = { re, resolve };
    w.timer = setTimeout(() => {
      const k = waiters.indexOf(w);
      if (k >= 0) waiters.splice(k, 1);
      resolve(null);
    }, timeoutMs);
    waiters.push(w);
  });
}

(async () => {
  const browser = await pw.chromium.launch({
    executablePath: process.env.CHROME_EXE || 'C://Program Files\\Google\\Chrome\\Application\\chrome.exe',
    headless: true,
    args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--no-sandbox', '--autoplay-policy=no-user-gesture-required']
  });
  const page = await browser.newPage({ viewport: { width: 960, height: 540 } });
  page.on('console', m => { console.log('[console]', m.type(), m.text()); onLine(m.text()); });
  page.on('pageerror', e => console.log('[pageerror]', e.message));
  page.on('requestfailed', r => console.log('[reqfail]', r.url(), r.failure() && r.failure().errorText));
  await page.goto(url, { waitUntil: 'domcontentloaded', timeout: 20000 });

  // 1) 主菜单就绪
  const ready = await waitLine(/\[MENU\] READY /, waitMs);
  await page.waitForTimeout(600);
  await page.screenshot({ path: shotMenu });
  console.log('[CDP] SHOT_MENU', shotMenu, 'ready=' + (ready !== null));
  if (!ready) {
    console.log('[CDP] RESULT menu_not_ready');
    await browser.close();
    process.exit(3);
  }
  if (/\[MENU\] AUTO_START reason=/.test(lines.join('\n'))) {
    console.log('[CDP] WARN 菜单被 AUTO_START 跳过（应保留主菜单）');
  }
  const layout = await waitLine(/\[MENU\] LAYOUT view=(\d+)x(\d+) start=(-?\d+),(-?\d+),(\d+),(\d+)/, 5000);
  if (!layout) {
    console.log('[CDP] RESULT no_layout');
    await browser.close();
    process.exit(3);
  }
  const m = layout.match(/view=(\d+)x(\d+) start=(-?\d+),(-?\d+),(\d+),(\d+)/);
  const vw = parseInt(m[1], 10), vh = parseInt(m[2], 10);
  const bx = parseInt(m[3], 10), by = parseInt(m[4], 10), bw = parseInt(m[5], 10), bh = parseInt(m[6], 10);
  const rect = await page.evaluate(() => {
    const c = document.querySelector('canvas');
    if (!c) return null;
    const b = c.getBoundingClientRect();
    return { x: b.left, y: b.top, w: b.width, h: b.height };
  });
  if (!rect) {
    console.log('[CDP] RESULT no_canvas');
    await browser.close();
    process.exit(4);
  }
  const cx = rect.x + ((bx + bw / 2) / vw) * rect.w;
  const cy = rect.y + ((by + bh / 2) / vh) * rect.h;
  console.log(`[CDP] CLICK view=${vw}x${vh} btn=${bx},${by},${bw},${bh} canvas=${rect.x},${rect.y},${rect.w},${rect.h} -> css=${cx.toFixed(1)},${cy.toFixed(1)}`);

  // 2) 真实鼠标点击「开始游戏」
  await page.mouse.move(cx, cy);
  await page.waitForTimeout(120);
  await page.mouse.down();
  await page.waitForTimeout(90);
  await page.mouse.up();

  // 3) 等进入对局（收到 state）
  const inGame = await waitLine(/\[CLIENT\] STATE_FIRST /, 18000);
  await page.waitForTimeout(800);
  if (shotGame) await page.screenshot({ path: shotGame });
  console.log('[CDP] SHOT_GAME', shotGame, 'in_game=' + (inGame !== null));
  console.log('[CDP] RESULT', inGame !== null ? 'ok' : 'no_state');
  await browser.close();
  process.exit(inGame !== null ? 0 : 4);
})().catch(e => { console.log('[CDP] FATAL', e.message); process.exit(1); });
