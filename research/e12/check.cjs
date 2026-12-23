const {chromium}=require('playwright')
const {pathToFileURL}=require('node:url')
const assert=require('node:assert/strict')
const file=n=>require('node:path').join(process.env.E12_DIR,n)
;(async()=>{
 const b=await chromium.launch({executablePath:process.env.CHROME,headless:true})
 try{
 const p=await b.newPage({viewport:{width:1250,height:940}})
 const errors=[]
 p.on('pageerror',e=>errors.push(e.message))
 p.setDefaultTimeout(7500)
 await p.goto(pathToFileURL(file('Review.html')).href)
 const n=await p.locator('#cases option').count()
 assert(n>=16)
 for(let i=0;i<n;i++){
   await p.selectOption('#cases',String(i))
   for(const lane of ['master','backing','lead']){
    await p.selectOption('#lane',lane)
    await p.waitForFunction(path=>listen.readyState>=2 && listen.currentSrc.endsWith(path),'listen-'+i+'-'+lane+'.wav')
   }
   await p.locator('#keys button').last().click()
   await p.waitForFunction(()=>listen.currentTime>0 && !listen.seeking)
   if((await p.locator('#word').textContent()).includes('buckle'))await p.screenshot({path:file('loss.png')})
 }
 await p.click('#next')
 await p.locator('#view').click({position:{x:200,y:80}})
 await p.click('#half')
 assert.equal(await p.locator('#listen').evaluate(v=>v.playbackRate),.5)
 await p.locator('#listen').evaluate(v=>v.play())
 await p.waitForFunction(()=>listen.currentTime>.38)
 await p.locator('#listen').evaluate(v=>v.pause())
 await p.screenshot({path:file('recovery.png')})
 const keys=await p.locator('#film option').evaluateAll(options=>options.map(o=>o.value))
 assert.equal(keys.length,27)
 for(const key of keys){
  await p.selectOption('#film',key)
  await p.waitForFunction(k=>{const v=document.querySelector('video');return v.currentSrc.endsWith('face-'+k+'.mp4') && v.readyState>=2},key)
  await p.locator('video').evaluate(v=>v.play())
  await p.waitForFunction(()=>document.querySelector('video').currentTime>.08)
  await p.locator('video').evaluate(v=>{v.pause();v.currentTime=v.duration*.55})
  await p.waitForFunction(()=>!document.querySelector('video').seeking)
  if(key==='verse-visor')await p.locator('video').screenshot({path:file('matrix.png')})
 }
 assert.deepEqual(errors,[])
 console.log(n,'occurrences, three lanes each. Audio, seek, half speed and',keys.length,'videos passed.')
 }finally{await b.close()}
})().catch(err=>{console.error(err);process.exitCode=1})
