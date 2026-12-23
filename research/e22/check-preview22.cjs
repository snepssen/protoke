const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.E20_PLAYWRIGHT ||
  '/opt/homebrew/lib/node_modules/@playwright/mcp/node_modules/playwright');

(async () => {
  const dir = path.resolve(process.argv[2]);
  const screenshot = process.argv[3];
  const browser = await chromium.launch({
    executablePath: process.env.E20_CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    args: ['--allow-file-access-from-files', '--autoplay-policy=no-user-gesture-required'],
    headless: true,
  });
  const errors = [];
  try {
    const page = await browser.newPage({viewport: {width: 1220, height: 900}});
    page.on('pageerror', e => errors.push(e.message));
    await page.goto(pathToFileURL(path.join(dir, 'preview.html')).href);
    const cases = await page.locator('#scene option').evaluateAll(options => options.map(o => o.value));
    for (const id of cases) {
      await page.selectOption('#scene', id);
      await page.waitForFunction(id => {
        const a = document.querySelector('audio');
        const scene = JSON.parse(document.querySelector('#data').textContent).find(s => s.id === id);
        const start = (scene.span[0] - scene.audioOrigin) / scene.rate;
        return a.readyState >= 2 && !a.seeking && Math.abs(a.currentTime-start)<.03;
      },id);
      const time = await page.locator('audio').evaluate(a => a.currentTime);
      await page.locator('#restart').click();
      await page.waitForFunction(s => !document.querySelector('audio').paused &&
        document.querySelector('audio').currentTime > s + .06, time);
      await page.locator('audio').evaluate(a => a.pause());
      for (const mode of ['whole', 'syllable', 'sound', 'mixed']) {
        await page.selectOption('#mode', mode);
        assert.equal(await page.locator('#mode').inputValue(), mode);
        assert(await page.locator('audio').evaluate(a => a.paused && a.currentTime > 0));
      }
    }
    await page.selectOption('#scene', 'supplement');
    await page.waitForFunction(() => document.querySelector('audio').readyState >= 2);
    const target = await page.evaluate(() => {
      const scene = JSON.parse(document.querySelector('#data').textContent)[0];
      const word = scene.words.find(w => w.id === scene.focusWordId);
      if (!word) return null;
      const frame = word.presentation.mixed[1];
      document.querySelector('audio').currentTime = (frame.startSample+5) / scene.rate;
      return {id: word.id, text: word.text, expected: frame.utf16Range[1]};
    });
    assert(target && target.expected < target.text.length);
    await page.waitForFunction(t => {
      const d = document.querySelector('[data-current]');
      return d?.dataset.text === t.text && +d.dataset.highlightEnd === t.expected;
    },target);
    const metrics = () => page.locator('[data-current]').evaluate(w => ({
      width: w.getBoundingClientRect().width, left: w.getBoundingClientRect().left,
      sample: document.querySelector('audio').currentTime,
    }));
    const mix = await metrics();
    await page.selectOption('#mode', 'whole');
    const whole = await metrics();
    assert.deepEqual(whole, mix);
    assert.equal(await page.locator('[data-current]').getAttribute('data-highlight-end'), String(target.text.length));
    await page.selectOption('#mode', 'mixed');
    await page.locator('#diagnostic').evaluate(async img => { if (!img.complete) await img.decode(); });
    if (screenshot) await page.screenshot({path:screenshot, fullPage:true});
    assert.deepEqual(errors,[]);
    console.log(`Played and sought ${cases.length} registered audio scenes. Tested all four modes. ${target.text} showed partial actual-text fill with unchanged layout and audio time.`);
  } finally {
    await browser.close();
  }
})().catch(err => { console.error(err); process.exitCode = 1; });
