const { chromium } = require('playwright');
const { pathToFileURL } = require('node:url');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');

(async () => {
  const b = await chromium.launch({executablePath:process.env.CHROME,headless:true});
  try {
    const p = await b.newPage({viewport:{width:1250,height:910}});
    const root=process.env.E13_DIR, dir=process.env.SOUND_DIR||root+'/Listening';
    const errors=[];
    p.on('pageerror', e=>errors.push(e.message));
    p.setDefaultTimeout(7500);
    const key=k=>p.keyboard.press(k);
    const current=()=>p.locator('audio').evaluate(a=>a.currentTime);
    const wait=t=>p.waitForFunction(t=>document.querySelector('audio').currentTime>t,t);
    const report=async()=>{
      const save=p.waitForEvent('download');
      await p.click('#export');
      return JSON.parse(await fs.readFile(await (await save).path(),'utf8'));
    };
    const drag=async(x,y)=>{
      const box=await p.locator('#plot').boundingBox();
      const at=n=>p.mouse.move(box.x+box.width*n,box.y+55,{steps:4});
      await at(x);await p.mouse.down();await at(y);await p.mouse.up();
    };
    await p.goto(pathToFileURL(dir+'/Annotate.html').href);
    assert.deepEqual(errors,[]);
    assert.equal(await p.locator('#clip option').count(),63);
    await p.waitForFunction(()=>document.querySelector('audio').readyState>=2);
    await key('Space');await wait(.32);await key('Space');
    assert(await p.locator('#label').evaluate(q=>q===document.activeElement));
    const at=await current();
    await p.keyboard.type('shh');await key('Enter');await wait(at+.3);
    await key('m');await wait(at+.55);await key('Space');
    const end=await current();
    await p.keyboard.insertText('ʃ → a');await key('Shift+Enter');
    assert(await p.locator('audio').evaluate(a=>a.paused));
    const v=(await report()).trials[0];
    assert.equal(v.events.length,3);
    const [a,tap,c]=v.events;
    assert(Math.abs(a.start/v.rate-at)<.004 && Math.abs(c.start/v.rate-end)<.004);
    assert.deepEqual([a.capture.mode,tap.capture.mode,c.capture.mode],['pause','tap','pause']);
    assert(tap.start>a.start && c.start>tap.start && !tap.label && c.label==='ʃ → a');
    await p.locator('#rail button').nth(1).click();
    await p.keyboard.type('t');await key('Shift+Enter');
    await drag(.25,.65);await p.keyboard.type('ooo');
    await p.check('#uncertain');await p.selectOption('#source','backing');await p.click('#stay');
    await drag(.76,.55);await p.keyboard.insertText('s s');await key('Shift+Enter');
    await p.screenshot({path:root+'/timeline.png',fullPage:true});
    const marks=(await report()).trials[0].events;
    const o=marks.find(e=>e.label==='ooo'),s=marks.find(e=>e.label==='s s');
    assert(o.capture.mode==='span' && o.capture.end===o.end);
    assert(o.uncertain && o.source==='backing' && o.end>s.start && s.start<s.end);
    assert.equal(marks.find(e=>e.label==='t').start,tap.start);
    await p.locator('#events .event button:last-child').first().click();
    await p.click('#undo');
    assert.deepEqual((await report()).trials[0].events,marks);
    await p.selectOption('#speed','.5');
    await p.selectOption('#zoom','4');
    await p.click('[data-lane="lead"]');
    await p.waitForFunction(()=>document.querySelector('audio').readyState>=2);
    assert(Math.abs(await current()-s.end/v.rate)<.005);
    await p.click('#plot');const before=await current();
    await key('ArrowLeft');await key('Shift+ArrowLeft');
    assert(Math.abs(await current()-before+.006)<.0001);
    await p.click('#from');
    await p.locator('#plot').click({position:{x:950,y:22}});
    await p.click('#until');await p.fill('#label','a b');
    await p.check('#loop');await p.click('#audition');
    await p.waitForFunction(()=>{const a=document.querySelector('audio');return !a.paused&&a.playbackRate===.5});
    await p.waitForTimeout(1200);
    await p.click('#play');await p.uncheck('#loop');
    await p.click('#stay');
    const captured=(await report()).trials[0].events.find(e=>e.label==='a b');
    assert(captured.end>captured.start && captured.lane==='lead' && captured.capture.speed===.5);
    await p.fill('#note','test only');await p.click('#reviewed');
    await p.click('#next');await p.fill('#label','unfinished');
    await p.reload();
    assert.equal(await p.inputValue('#label'),'unfinished');
    await p.click('#prev');
    assert.equal(await p.getAttribute('#reviewed','aria-pressed'),'true');
    const file=await report();
    assert.equal(file.trials.length,63);
    assert.equal(file.schema,'protoke.sounds/1');
    assert.equal(file.trials[0].events.length,6);
    await p.locator('#events .event button:last-child').first().click();
    p.once('dialog',d=>d.accept());
    await p.setInputFiles('#file',{name:'backup.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(file))});
    await p.waitForFunction(()=>document.querySelectorAll('.event').length===6);
    assert.deepEqual((await report()).trials[0].events,file.trials[0].events);
    await p.setInputFiles('#file',{name:'bad.json',mimeType:'application/json',buffer:Buffer.from('{}')});
    await p.waitForFunction(()=>document.querySelector('#notice').textContent.includes('Import failed'));
    // A selected event survives a reload without becoming an unsaved edit.
    await p.locator('#events .detail').first().click();
    await p.reload();
    await p.locator('#events .detail').nth(1).click();
    assert.equal(await p.inputValue('#label'),file.trials[0].events[1].label);
    await key('Escape');
    await p.setViewportSize({width:700,height:870});
    await p.screenshot({path:root+'/timeline-narrow.png',fullPage:true});
    for (const w of [390,700,980,1440]) {
      await p.setViewportSize({width:w,height:820});
      assert(await p.evaluate(()=>document.body.scrollWidth<=innerWidth),'overflow at '+w);
    }
    console.log('Timed play/pause, tap, Unicode, overlaps, editing, controls, zoom, persistence and backups passed.');
    for(let i=0;i<63;i++) {
      await p.selectOption('#clip',String(i));
      for(const lane of ['master','lead','backing']){
        await p.click('[data-lane="'+lane+'"]');
        await p.waitForFunction(path=>{
          const a=document.querySelector('audio');
          return a.readyState>=2&&a.currentSrc.endsWith(path)&&Math.abs(a.duration-2.4)<.001 &&
            document.querySelector('#waterfall').getContext('2d').getImageData(25,25,1,1).data[3]===255;
        },'T'+String(i+1).padStart(2,'0')+'-'+lane+'.wav');
      }
    }
    assert.deepEqual(errors,[]);
    console.log('63 clips, 189 audio tracks and corresponding spectra passed.');
  }finally{await b.close()}
})().catch(err=>{console.error(err);process.exitCode=1});
