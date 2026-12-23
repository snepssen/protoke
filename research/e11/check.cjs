const { chromium } = require('playwright');
const { pathToFileURL } = require('node:url');
const path = require('node:path');
const assert = require('node:assert/strict');
const out = name => path.join(process.env.E11_DIR, name);

(async()=>{
  const browser = await chromium.launch({executablePath:process.env.CHROME,headless:true});
  try {
    const page = await browser.newPage({viewport:{width:1250,height:910}});
    const errors = [];
    page.on('pageerror', e => errors.push(e.message));
    await page.goto(pathToFileURL(out('Review.html')).href);
    const video = page.locator('#film');
    const all = await page.locator('#pass option').evaluateAll(options=>options.map(o=>o.value));
    assert.equal(all.length,18);
    for(const k of all){
      await page.selectOption('#pass',k);
      await page.waitForFunction(k=>(film.currentSrc.endsWith('/'+k+'.mp4')||film.currentSrc.endsWith('/'+k+'-visor.mp4')) && film.readyState>=2,k);
      await page.click('#play');
      await page.waitForFunction(()=>film.currentTime>.14);
      await page.click('#play');
      assert(await video.evaluate(v=>v.paused));
      const dur = await video.evaluate(v=>v.duration);
      for(const pct of [.77,.13,.48]){
        await page.locator('#scope').click({position:{x:Math.round(1180*pct),y:58}});
        await page.waitForFunction(()=>!film.seeking && film.readyState>=2);
        assert(Math.abs(await video.evaluate(v=>v.currentTime)-pct*dur)<.06);
      }
      if(['slow','verse','intro','lab','yodel','interrupt'].includes(k))
        await page.screenshot({path:out(k+'-page.png')});
      if(k==='verse'){
        for(const _ of [1,2]){
          await page.click('#solo');
          await page.waitForFunction(()=>film.readyState>=2 && !film.seeking);
          assert(Math.abs(await video.evaluate(v=>v.currentTime)-.48*dur)<.06);
        }
      }
      console.log(k,dur,await page.textContent('#clock'));
    }
    await page.click('summary');
    await page.selectOption('#mode','missing');
    await page.selectOption('#song','07');
    assert((await page.textContent('#hyp')).includes('Both edges'));
    assert.deepEqual(errors,[]);
  } finally { await browser.close(); }
})().catch(err=>{console.error(err);process.exitCode=1;});
