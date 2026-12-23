/* Run against a private local microscope instance with Playwright and Chromium. */
const { chromium } = require("playwright"),
  assert = require("node:assert/strict");
(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROME });
  try {
    const p = await browser.newPage({ viewport: { width: 1440, height: 940 } });
    const errors = [];
    p.on("pageerror", (e) => errors.push(String(e)));
    p.on("response", (r) => {
      if (r.status() >= 400) errors.push(r.status());
    });
    const log = (msg) => console.log(JSON.stringify(msg));
    await p.goto(process.argv[2]);
    const ready = async () => {
      await p.waitForFunction(() =>
        document.querySelector("#status").textContent.includes("columns"),
      );
      log(await p.innerText("#status"));
    };
    await ready();
    const value = () => p.inputValue("#pos");
    const before = Number(await value());
    await p.keyboard.press("ArrowRight");
    assert.equal(Number(await value()), before + 1);
    const r = await p.locator("#scope").boundingBox();
    const drag = async (x, y) => {
      await p.mouse.move(x, r.y + 160);
      await p.mouse.down();
      await p.mouse.move(y, r.y + 160);
      await p.mouse.up();
    };
    await drag(505, 745);
    await p.fill("#label", "uncertain burst");
    await p.click("#save");
    await drag(660, 809);
    await p.fill("#label", "overlap");
    await p.click("#save");
    assert.equal(await p.locator("#notes button").count(), 2);
    const download = p.waitForEvent("download");
    await p.click("#download");
    let file = await (await download).path();
    await p.click("#undo");
    await p.setInputFiles("#file", file);
    await p.waitForFunction(
      () => document.querySelector("#notes").childElementCount === 2,
    );
    await p.selectOption("#speed", ".5");
    await p.click("#solo");
    await p.waitForFunction(() =>
      document.querySelector("#play").textContent.includes("Pause"),
    );
    await p.waitForTimeout(70);
    let at = Number(await value());
    await p.waitForTimeout(140);
    let after = Number(await value());
    log({ at, after });
    assert(after > at);
    log({ selectedPlaybackSamples: after - at });
    await p.click("#play");
    await p.selectOption("#fx", "noise");
    await ready();
    await p.selectOption("#source", "processed");
    await p.click("#play");
    await p.waitForFunction(() =>
      document.querySelector("#play").textContent.includes("Pause"),
    );
    await p.click("#play");
    await p.selectOption("#mode", "reassigned");
    await ready();
    await p.selectOption("#scale", "linear");
    await p.check("#harm");
    await p.check("#env");
    await p.click("#plus");
    await ready();
    await p.screenshot({
      path: process.env.E9_DIR + "/inspection.png",
      fullPage: true,
    });
    await p.selectOption("#track", "01");
    await ready();
    await p.selectOption("#mode", "stft");
    await ready();
    await p.selectOption("#fx", "dry");
    await ready();
    await p.selectOption("#scale", "log");
    await p.uncheck("#harm");
    await p.uncheck("#env");
    await p.fill("#pos", "11000000");
    await p.press("#pos", "Enter");
    await ready();
    await p.selectOption("#focus", "01,195.55");
    await ready();
    await p.screenshot({
      path: process.env.E9_DIR + "/scope.png",
      fullPage: true,
    });
    await p.selectOption("#focus", "07,36.55");
    await ready();
    await p.screenshot({
      path: process.env.E9_DIR + "/overlap.png",
      fullPage: true,
    });
    await p.evaluate(() => move(head, 32));
    await ready();
    assert.equal(await p.evaluate(() => tile.rows[0].stride), 1);
    await p.evaluate(() => move(head, rate * 12));
    await ready();
    assert.deepEqual(errors, []);
    log("OK");
  } finally {
    await browser.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
