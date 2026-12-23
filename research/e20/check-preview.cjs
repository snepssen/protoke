const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.E20_PLAYWRIGHT ||
                           '/opt/homebrew/lib/node_modules/@playwright/mcp/node_modules/playwright');
(async () => {
    const directory = process.argv[2];
    const chrome = process.env.E20_CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
    const browser = await chromium.launch({executablePath: chrome, headless: true,
        args: ['--allow-file-access-from-files']});
    try {
        const page = await browser.newPage({viewport:{width:1360,height:1040}});
        await page.route(/https?:.*/, route => route.abort());
        const errors = [];
        page.on('pageerror', e => errors.push(e.message));
        await page.goto(pathToFileURL(path.resolve(directory,'preview.html')).href);
        const buttons = page.locator('#scenes button');
        assert.equal(await buttons.count(),5);
        for (let i=0;i<5;i++){
            await buttons.nth(i).click();
            await page.waitForFunction(()=>document.querySelector('audio').readyState>=1);
            const scene=await page.evaluate(()=>({range:scene.span,rate:scene.rate,
                origin:scene.audioOrigin,duration:audio.duration,loaded:el('spectrum').complete}));
            assert(scene.duration+0.03 >= (scene.range[1]-scene.origin)/scene.rate,
                   `Registered waveform is too short for scene ${i+1}`);
            await page.locator('#play').click();
            await page.waitForFunction(()=>!audio.paused && localMaster() > scene.span[0] + scene.rate*.07)
            await page.locator('#play').click();
            assert(await page.evaluate(()=>audio.paused));
            await page.locator('#position').evaluate(e=>{
                e.value=Number(e.max)*.45;
                e.dispatchEvent(new Event('input',{bubbles:true}));
            });
            await page.waitForFunction(()=>Math.abs(localMaster()-(scene.span[0]+Number(seek.value)*scene.rate))<
                                             scene.rate*.09);
            assert.equal(await page.locator('.panel').count(),3);
            await page.waitForFunction(()=>el('spectrum').naturalWidth>0);
        }
        await buttons.first().click();
        await page.waitForFunction(()=>audio.readyState>=1 && el('spectrum').naturalWidth>0);
        await page.locator('#position').evaluate(e=>{
            e.value=((scene.words.find(w=>w.text==="I've").startSample+1500)-scene.span[0])/scene.rate;
            e.dispatchEvent(new Event('input',{bubbles:true}));
        });
        await page.waitForFunction(()=>document.querySelectorAll('.panel .word.active').length===3);
        await page.locator('#interp').check();
        assert.equal(await page.locator('.progress:visible').count(),3);
        assert.equal(errors.length,0,errors.join('\n'));
        if(process.argv[3]) await page.screenshot({path:process.argv[3],fullPage:true});
        process.stdout.write('Five local audio cases, shared playback and seeking, three modes, and visual interpolation verified\n');
    } finally {await browser.close();}
})().catch(err=>{process.stderr.write(String(err.stack||err)+'\n');process.exitCode=1;});
