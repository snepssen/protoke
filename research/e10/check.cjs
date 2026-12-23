const { chromium } = require("playwright"),
  assert = require("node:assert/strict"),
  fs = require("fs");
(async () => {
  const D = process.env.E10_DIR + "/",
    browser = await chromium.launch({ executablePath: process.env.CHROME });
  try {
    const p = await browser.newPage({ viewport: { width: 1376, height: 990 } }),
      errors = [];
    p.on("pageerror", (e) => errors.push(String(e)));
    p.setDefaultTimeout(8500);
    await p.goto(fs.readFileSync(D + "scope.log", "utf8").trim());
    async function ready() {
      await p.waitForFunction(
        () => document.querySelector("#film").readyState >= 2,
      );
    }
    await ready();
    await p.click("#next");
    await p.waitForFunction(() =>
      document.querySelector("#clock").textContent.endsWith("frame 1"),
    );
    await p.click("#prev");
    await p.waitForFunction(() =>
      document.querySelector("#clock").textContent.endsWith("frame 0"),
    );
    for (let k of await p
      .locator("#pick option")
      .evaluateAll((opts) => opts.map((o) => o.value))) {
      await p.selectOption("#pick", k);
      await ready();
      await p.click("#scope", { position: { x: 650, y: 40 } });
      await p.waitForFunction(
        () =>
          document.querySelector("#film").currentTime > 0.6 &&
          !document.querySelector("#film").seeking,
      );
      await p.locator("#film").evaluate((x) => {
        x.muted = true;
        return x.play();
      });
      await p.waitForTimeout(150);
      await p.locator("#film").evaluate((x) => x.pause());
      console.log(k, await p.innerText("#clock"));
      await p.locator("#graph").screenshot({ path: D + k + ".png" });
      if (["firework", "yodel", "chant", "slow", "lab"].includes(k))
        await p.screenshot({ path: D + k + "-review.png" });
    }
    await p.click("#queue button");
    await ready();
    await p.selectOption("#example", { index: 1 });
    await p.selectOption("#example", { index: 0 });
    assert((await p.innerText("#links")).includes("Path 2"));
    await p.click("#transitions summary");
    await p.click("#compare");
    await p.waitForFunction(() =>
      Array.from(document.querySelectorAll("details video")).every(
        (v) => v.currentTime > 1.05,
      ),
    );
    await p
      .locator("details video")
      .evaluateAll((vs) => vs.forEach((v) => v.pause()));
    await p.locator("#transitions").screenshot({ path: D + "transition.png" });
    await p.selectOption("#pick", "yodel");
    await ready();
    const open = p.waitForEvent("popup");
    await p.click("#detail");
    const e9 = await open;
    await e9.waitForFunction(
      () => document.querySelector("#status")?.textContent.includes("columns"),
      undefined,
      { timeout: 30000 },
    );
    console.log(
      "E9",
      await e9.inputValue("#pos"),
      await e9.innerText("#status"),
    );
    assert.equal(Number(await e9.inputValue("#pos")), Math.round(58.8 * 48000));
    assert.deepEqual(errors, []);
    console.log("PASS");
  } finally {
    await browser.close();
  }
})().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
