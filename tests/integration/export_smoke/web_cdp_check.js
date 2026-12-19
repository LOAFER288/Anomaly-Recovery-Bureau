// 用真实 Chrome（Playwright-Core CDP）加载 Web 导出并联本地 ws 服务端；输出浏览器控制台关键行并截图。
// 用法：node web_cdp_check.js <shot_path> [url] [wait_ms]
// 依赖：本机 Chrome + playwright-core（默认找 WORKBUDDY 自带路径，可用 PW_CORE=... 覆盖）。
const shot = process.argv[2];
const url = process.argv[3] || 'http://127.0.0.1:8955/index.html';
const waitMs = parseInt(process.argv[4] || '16000', 10);
const pwPath = process.env.PW_CORE || 'C://Users//12491//.workbuddy//binaries//node//versions//22.23.4-6//node_modules//@playwright//cli//node_modules//playwright-core';
let pw;
try { pw = require(pwPath); } catch (e) { console.log('[CDP] SKIP no playwright-core:', e.message); process.exit(2); }
(async () => {
  const browser = await pw.chromium.launch({
    executablePath: process.env.CHROME_EXE || 'C://Program Files\\Google\\Chrome\\Application\\chrome.exe',
    headless: true,
    args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--no-sandbox', '--autoplay-policy=no-user-gesture-required']
  });
  const page = await browser.newPage({ viewport: { width: 960, height: 540 } });
  page.on('console', m => console.log('[console]', m.type(), m.text()));
  page.on('pageerror', e => console.log('[pageerror]', e.message));
  page.on('requestfailed', r => console.log('[reqfail]', r.url(), r.failure() && r.failure().errorText));
  await page.goto(url, { waitUntil: 'domcontentloaded', timeout: 20000 });
  await page.waitForTimeout(waitMs);
  await page.screenshot({ path: shot });
  console.log('[CDP] shot saved', shot);
  await browser.close();
})().catch(e => { console.log('[CDP] FATAL', e.message); process.exit(1); });
