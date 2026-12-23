'use strict';

const $ = id => document.getElementById(id);
const audio = $('sound'), plot = $('plot'), canvas = $('waterfall');
const schema = 'protoke.sounds/1', storageKey = 'protoke-E13-sound-timeline-v1';
const lanes = ['master', 'lead', 'backing'];
const sources = Array.from($('source').options, o => o.value);
const blank = () => ({events: [], reviewed: false, note: '', position: 0, draft: null});
const clip = () => clips[index];
const row = () => data[clip().id];
const seconds = n => n / clip().rate;
const fmt = n => seconds(n).toFixed(3);
const bounded = n => Math.min(clip().frames, Math.max(0, Math.round(n)));
const position = () => bounded(audio.currentTime * clip().rate);
const rangeText = e => fmt(e.start) + (e.end == null ? '' : ' – ' + fmt(e.end)) + ' s';
const el = (tag, cls, text) => {
  const node = document.createElement(tag);
  node.className = cls;
  if (text != null) node.textContent = text;
  return node;
};
const undo = new Map();
let lane = 'master', index = 0, data = {}, audition = null, pointer = null;
let image = null, generation = 0, offset = 0, lastClock = -1;
let storageOK = true, origin = 'seek';
const snapshot = () => ({
  schema, units: 'clip samples', lane, current: clip().id,
  trials: clips.map(c => ({id: c.id, rate: c.rate, frames: c.frames, ...data[c.id]}))
});

function parse(file) {
  if (file.schema !== schema || !Array.isArray(file.trials) || file.trials.length !== clips.length)
    throw Error('Choose a Sound timeline JSON export from this study.');
  const result = {};
  for (const c of clips) {
    const t = file.trials.find(x => x.id === c.id);
    const valid = n => Number.isInteger(n) && n >= 0 && n <= c.frames;
    if (!t || t.rate !== c.rate || t.frames !== c.frames || !valid(t.position) ||
        typeof t.reviewed !== 'boolean' || typeof t.note !== 'string' || !Array.isArray(t.events))
      throw Error('Invalid clip data for ' + c.id);
    const ids = new Set();
    function check(e, draft) {
      if (!valid(e.start) || (e.end !== null && (!valid(e.end) || e.end <= e.start)) ||
          typeof e.label !== 'string' || !lanes.includes(e.lane) || !sources.includes(e.source) ||
          typeof e.uncertain !== 'boolean' || (draft ? e.id !== null && !ids.has(e.id)
            : !Number.isSafeInteger(e.id) || e.id < 1 || ids.has(e.id)))
        throw Error('Invalid sound in ' + c.id);
      const capture=e.capture;
      if (!capture || !['tap','seek','pause','span','end'].includes(capture.mode) ||
          !valid(capture.start) || (capture.end!==null && (!valid(capture.end) || capture.end<=capture.start)) ||
          ![.25,.5,.75,1].includes(capture.speed))
        throw Error('Invalid capture in ' + c.id);
      if (!draft) ids.add(e.id);
      return {capture, id:e.id, start:e.start, end:e.end, lane:e.lane, label:e.label, source:e.source, uncertain:e.uncertain};
    }
    result[c.id] = {events:t.events.map(e => check(e, false)), note:t.note,
      reviewed:t.reviewed, position:t.position, draft:t.draft ? check(t.draft, true) : null};
  }
  return result;
}

function persist() {
  if (!storageOK) return;
  try {
    localStorage.setItem(storageKey, JSON.stringify(snapshot()));
    $('status').textContent = 'Saved locally';
    $('status').className = '';
  } catch {
    $('status').textContent = 'Storage unavailable · Export a copy';
    $('status').className = 'warn';
  }
}
function checkpoint() {
  const stack = undo.get(index) || [];
  stack.push(structuredClone({...row(), draft:null}));
  if (stack.length > 50) stack.shift();
  undo.set(index, stack);
}
function warn(message = '') { $('notice').textContent = message; }
function focusEntry() { $('label').focus({preventScroll:true}); }
function fresh(sample = position(), mode=origin, end=null) {
  const capture={start:sample, end, mode, speed:Number($('speed').value)};
  return {id:null, capture, start:sample, end, label:'', lane, source:'unknown', uncertain:false};
}
function dirty() {
  row().reviewed = false;
  progress();
  persist();
}
function progress() {
  const n = Object.values(data).filter(t => t.reviewed).length;
  $('progress').textContent = n + ' / ' + clips.length + ' reviewed';
  $('reviewed').textContent = row().reviewed ? '✓ Reviewed' : 'Mark reviewed';
  $('reviewed').setAttribute('aria-pressed', row().reviewed);
  clips.forEach((v,i) => {
    const t = data[v.id];
    $('clip').options[i].textContent = v.id + (t.reviewed ? ' ✓' : t.events.length || t.draft ? ' •' : '');
  });
}

// Render the two E9 spectral bands once per lane. All horizontal coordinates are local samples.
const width = () => clip().frames / Number($('zoom').value);
const percent = n => (n - offset) / width() * 100;
function timeAt(e) {
  const rect = plot.getBoundingClientRect();
  return bounded(offset + Math.max(0,Math.min(1,(e.clientX-rect.left)/rect.width)) * width());
}
function tint(img) {
  const copy = document.createElement('canvas');
  copy.width = img.naturalWidth; copy.height = img.naturalHeight;
  const g = copy.getContext('2d');
  g.drawImage(img,0,0);
  const buffer = g.getImageData(0,0,copy.width,copy.height);
  const colors = [[9,14,30],[24,28,63],[49,49,111],[66,97,163],[62,181,199],[136,240,211],[255,238,172]];
  for(let i=0;i<buffer.data.length;i+=4) {
    const u = buffer.data[i] / 255 * (colors.length-1);
    const j = Math.min(colors.length-2, Math.floor(u));
    for(let k=0;k<3;k++) buffer.data[i+k] = colors[j][k] + (u-j)*(colors[j+1][k]-colors[j][k]);
  }
  g.putImageData(buffer,0,0);
  return copy;
}
function draw() {
  const g = canvas.getContext('2d');
  canvas.width = Math.round(plot.clientWidth * devicePixelRatio);
  canvas.height = Math.round(plot.clientHeight * devicePixelRatio);
  if (image) g.drawImage(image, image.width * offset / clip().frames, 0,
    image.width * width() / clip().frames, image.height, 0,0,canvas.width,canvas.height);
  const ruler = $('ruler');
  ruler.replaceChildren();
  const ticks = plot.clientWidth < 450 ? 4 : plot.clientWidth < 850 ? 6 : 12;
  for(let i=0; i<=ticks; i++) {
    const tick=el('span','tick',fmt(offset + i * width()/ticks));
    tick.style.left = (i/ticks*100)+'%';
    if (i===0) tick.style.transform='translateX(6px)';
    if (i===ticks) tick.style.transform='translateX(calc(-100% - 6px))';
    ruler.append(tick);
  }
  markers();
  clock();
}
function markers() {
  const rail=$('rail'), bands=$('bands'), stops=[];
  rail.replaceChildren(); bands.replaceChildren();
  row().events.forEach((e,i) => {
    const from = percent(e.start), to = percent(e.end ?? e.start);
    if (from>100 || to<0) return;
    const band = el('div',e.end==null?'band point':'band');
    band.style.left = Math.min(from,99.8)+'%';
    band.style.width = (to-from)+'%';
    bands.append(band);
    const chip = el('button',row().draft?.id===e.id?'selected':'', (i+1)+' · '+(e.label || '…'));
    chip.title = rangeText(e)+' '+(e.label || 'Add label');
    chip.onclick = () => edit(e);
    rail.append(chip);
    const span = e.end==null ? 0 : (Math.min(100,to)-Math.max(0,from))*rail.clientWidth/100;
    const w = Math.min(rail.clientWidth, Math.max(span, Math.min(150,chip.scrollWidth+4)));
    chip.classList.toggle('span', e.end!=null);
    chip.dataset.start=e.start;
    chip.dataset.end=e.end??(e.start+clip().rate*.075);
    const x = Math.max(0, Math.min(rail.clientWidth-w, from*rail.clientWidth/100));
    let line = 0;
    while ((stops[line] ?? -4) + 4 > x) line++;
    stops[line] = x + w;
    Object.assign(chip.style,{top:(5+line*27)+'px',left:x+'px',width:w+'px'});
  });
  rail.style.height = Math.min(120,stops.length*27+8)+'px';
  selection();
}
function selection() {
  const d=row().draft;
  const node=$('selection');
  node.hidden = !d;
  if (d) {
    node.style.left = percent(d.start)+'%';
    node.style.width = (percent(d.end ?? d.start)-percent(d.start))+'%';
  }
  $('stamp').textContent = rangeText(d || fresh());
  $('point').hidden = !d?.end;
  $('cancel').hidden = !d;
  $('mode').textContent = d?.id != null ? 'Edit sound' : d?.end != null ? 'New span' : 'New sound';
  $('commit').textContent = d?.id != null ? 'Update & play ↵' : 'Save & play ↵';
}
function center(sample) {
  offset = Math.max(0,Math.min(clip().frames-width(),Math.round(sample-width()/2)));
  draw();
}
function clock() {
  const t=position();
  $('time').textContent=fmt(t);
  plot.setAttribute('aria-valuenow',seconds(t));
  $('cursor').style.left=Math.max(0, Math.min(100, percent(t)))+'%';
  $('cursor').hidden=percent(t)<0 || percent(t)>100;
  if (!row().draft) $('stamp').textContent=fmt(t)+' s';
  for (const chip of $('rail').children)
    chip.classList.toggle('sounding', t>=Number(chip.dataset.start) && t<Number(chip.dataset.end));
}
function tick() {
  if (audition && !audio.paused && position() >= audition.end) completeReplay();
  const t=position();
  if (lastClock!==t) {
    lastClock=t;
    if (!pointer && (t<offset || t>offset+width())) center(t);
    clock();
  }
  requestAnimationFrame(tick);
}
function seek(sample) {
  origin='seek';
  audio.currentTime=seconds(bounded(sample));
  row().position=bounded(sample);
  if (!pointer && (sample<offset || sample>offset+width())) center(sample);
  clock();
}
function stop() {
  if (!audio.paused) origin='pause';
  audition=null;
  audio.pause();
  row().position=position();
  persist();
}
async function play() {
  if (audio.ended || position()>=clip().frames) seek(0);
  if (document.activeElement?.matches('input,select')) document.activeElement.blur();
  try { await audio.play(); }
  catch(e) { if(e.name!=='AbortError') warn('Audio could not play. Keep this page beside its WAV files.'); }
}
function toggle() {
  if (!audio.paused) { stop(); focusEntry(); }
  else { audition=null; play(); }
}
function transport() {
  const playing=!audio.paused;
  const name=playing?'Pause':'Play';
  $('play').querySelector('span').textContent=name;
  $('play').setAttribute('aria-label',name);
  $('play').querySelector('use').setAttribute('href',playing?'#pauseIcon':'#playIcon');
}
function replay(e) {
  const margin = Math.round(clip().rate*(e.end===null ? .24 : .045));
  const anchor = position();
  stop();
  audition={anchor,previous:origin,from:bounded(e.start-margin),end:bounded((e.end??e.start)+margin)};
  seek(audition.from);
  play();
}
function completeReplay() {
  if ($('loop').checked) { seek(audition.from); play(); return; }
  const {anchor,previous}=audition;
  stop();seek(anchor);origin=previous;persist();focusEntry();
}
function loadLane(resume=false) {
  const id=++generation;
  image=null;
  const img=new Image();
  img.onload=()=>{
    if(id!==generation) return;
    try {image=tint(img);} catch {image=img;}
    draw();
  };
  img.src='data:image/png;base64,'+clip().images[lane];
  audio.src=clip().id+'-'+lane+'.wav';
  audio.playbackRate=Number($('speed').value);
  seek(row().position);
  for(const button of $('lanes').children) button.setAttribute('aria-pressed',button.dataset.lane===lane);
  if (resume) play();
  center(row().position);
}
function show(next) {
  index=(next+clips.length)%clips.length;
  $('clip').selectedIndex=index;
  $('duration').textContent='/ '+seconds(clip().frames).toFixed(3)+' s';
  plot.setAttribute('aria-valuemax',seconds(clip().frames));
  $('note').value=row().note;
  warn();loadLane();refresh();
}
function refresh() {
  const d=row().draft || fresh();
  $('label').value=d.label;
  $('source').value=d.source;
  $('uncertain').checked=d.uncertain;
  $('undo').disabled=!undo.get(index)?.length;
  const list=$('events');
  list.replaceChildren();
  $('count').textContent=row().events.length;
  if (!row().events.length) list.append(el('div','empty','Pause to name a sound, or tap M during playback to label it later.'));
  row().events.forEach((e,i)=>{
    const line=el('div',d.id===e.id?'event selected':'event');
    const detail=el('button','detail');
    detail.append(el('span','when',rangeText(e)),el('b','',(i+1)+' · '+(e.label||'Add label…')),
      el('small','',e.lane+' / '+e.source+(e.uncertain?' · unsure':'')));
    detail.onclick=()=>edit(e);
    const listen=el('button','','Replay');
    listen.onclick=()=>replay(e);
    const del=el('button','','Delete');
    del.onclick=()=>{
      if(row().draft?.id===e.id && changed() && !confirm('Remove this sound and its unsaved edit?')) return;
      checkpoint();
      row().events=row().events.filter(v=>v.id!==e.id);
      if(row().draft?.id===e.id) row().draft=null;
      dirty();refresh();
    };
    line.append(detail,listen,del);list.append(line);
  });
  markers();progress();
}
function changed() {
  const d=row().draft;
  if (!d) return false;
  const prev=row().events.find(v=>v.id===d.id);
  return prev ? ['start','end','label','source','uncertain','lane'].some(k=>d[k]!==prev[k]) : !!(d.label || d.end!=null || d.uncertain || d.source!=='unknown');
}
function edit(e) {
  if(changed() && !confirm('Discard the current draft and edit another sound?')) return;
  stop();
  row().draft={...e};seek(e.start);refresh();persist();focusEntry();$('label').select();
}
function nextId() {return row().events.reduce((n,x)=>Math.max(n,x.id),0)+1;}
function insert(e) {
  checkpoint();
  if(e.id==null) e.id=nextId();
  row().events=row().events.filter(x=>x.id!==e.id).concat(e).sort((a,b)=>a.start-b.start||a.id-b.id);
  dirty();
}
function tap() {
  if (audio.paused && changed()) { warn('Save the current sound first.');return; }
  const e=fresh(position(),audio.paused ? origin : 'tap');
  row().position=e.start;
  insert(e);refresh();
  if(audio.paused) edit(e);
}
function save(resume) {
  const e={...(row().draft || fresh())};
  e.label=$('label').value.trim();
  if(!e.label){warn('Type the sound, or use Tap a mark to leave it unnamed.');focusEntry();return;}
  stop();warn();
  row().draft=null;
  insert(e);refresh();
  if(e.end!=null) seek(e.end);
  persist();
  if(resume && position()<clip().frames) play();
  else focusEntry();
}
function setDraft(d) {
  row().draft=d;
  row().position=position();
  warn();selection();
  if (changed()) dirty(); else persist();
}
function changeField() {
  if(!audio.paused) stop();
  setDraft({...row().draft || fresh(),label:$('label').value,source:$('source').value,uncertain:$('uncertain').checked});
}
function cancel() {
  row().draft=null;warn();refresh();persist();$('label').blur();
}
function setEdge(which) {
  stop();
  const d={...(row().draft || fresh())},t=position();
  if(which==='end' && t<=d.start){warn('Seek past the start to set the end, or drag across the sound.');return;}
  if(which==='start' && d.end!=null && t>=d.end){warn('Choose a start before the end.');return;}
  d[which]=t;
  setDraft(d);focusEntry();
}

function switchClip(i) {
  stop();show(i);persist();
}
$('clip').onchange=()=>switchClip($('clip').selectedIndex);
$('prev').onclick=()=>switchClip(index-1);
$('next').onclick=()=>switchClip(index+1);
$('play').onclick=toggle;
$('restart').onclick=()=>{stop();seek(0);play();};
audio.onplay=audio.onpause=transport;
audio.onended=()=>{
  if(audition) completeReplay();
  else {origin='end';row().position=position();persist();focusEntry();}
};
$('speed').onchange=()=>{audio.playbackRate=Number($('speed').value);$('speed').blur();};
$('zoom').onchange=()=>{center(position());$('zoom').blur();};
for(const button of $('lanes').children) button.onclick=()=>{
  if(button.dataset.lane===lane) return;
  const resume=!audio.paused;
  stop();lane=button.dataset.lane;loadLane(resume);persist();
};
$('audition').onclick=()=>replay(row().draft||fresh());
$('tap').onclick=tap;
$('from').onclick=()=>setEdge('start');
$('until').onclick=()=>setEdge('end');
$('point').onclick=()=>setDraft({...row().draft,end:null});
$('form').onsubmit=e=>{e.preventDefault();save(true);};
$('stay').onclick=()=>save(false);
$('cancel').onclick=cancel;
$('label').oninput=$('source').onchange=$('uncertain').onchange=changeField;
$('label').onfocus=()=>{if(!audio.paused) stop();};
$('note').oninput=()=>{row().note=$('note').value;dirty();};
$('undo').onclick=()=>{
  const stack=undo.get(index);
  if(!stack?.length || (changed() && !confirm('Discard the draft and undo the last saved change?'))) return;
  stop();
  const t=position(), note=row().note;
  data[clip().id]={...stack.pop(),position:t,note,reviewed:false};
  refresh();persist();
};
$('reviewed').onclick=()=>{
  if (changed()) {warn('Save or cancel your draft before reviewing this clip.');focusEntry();return;}
  row().reviewed=!row().reviewed;
  progress();persist();
};
plot.onpointerdown=e=>{
  if(e.button!==0 || pointer) return;
  e.preventDefault();stop();
  pointer={id:e.pointerId,start:timeAt(e),x:e.clientX,original:row().draft};
  plot.setPointerCapture(e.pointerId);
  seek(pointer.start);
};
plot.onpointermove=e=>{
  if(!pointer || e.pointerId!==pointer.id) return;
  const t=timeAt(e);
  seek(t);
  const a=Math.min(t,pointer.start),b=Math.max(t,pointer.start);
  if(Math.abs(e.clientX-pointer.x)>=3 && a!==b) {
    row().draft={...(pointer.original||fresh(a,'span',b)),start:a,end:b};
  } else row().draft=pointer.original;
  selection();
};
plot.onpointerup=e=>{
  if(!pointer || e.pointerId!==pointer.id) return;
  plot.onpointermove(e);
  if(row().draft && row().draft!==pointer.original) seek(row().draft.end);
  pointer=null;
  warn();if(changed()) dirty();else persist();focusEntry();
};
plot.onpointercancel=()=>{
  if(pointer) row().draft=pointer.original;
  pointer=null;selection();
};
document.addEventListener('keydown',e=>{
  if(e.isComposing || e.ctrlKey || e.metaKey || e.altKey || $('guide').open) return;
  if(e.key==='Escape') {stop();cancel();return;}
  if(e.target===$('label')) {
    if(e.key==='Enter') {e.preventDefault();if(!e.repeat)save(!e.shiftKey);return;}
    if(e.target.value || ![' ','ArrowLeft','ArrowRight'].includes(e.key)) return;
  } else if(e.target.matches('input,select,textarea')) return;
  if(e.key===' ') {e.preventDefault();if(!e.repeat)toggle();return;}
  if(e.key==='ArrowLeft'||e.key==='ArrowRight') {
    e.preventDefault();stop();
    const step=(e.shiftKey?1:5)*clip().rate/1000;
    seek(position()+(e.key==='ArrowLeft'?-step:step));
    persist();return;
  }
  if(e.repeat) return;
  if(e.key.toLowerCase()==='m' && !audio.paused) {e.preventDefault();tap();return;}
  if(e.key.toLowerCase()==='r' && e.target!==$('label')) {
    e.preventDefault();replay(row().draft||fresh());return;
  }
  if(e.key.length===1 && !row().draft?.label) {
    e.preventDefault();stop();focusEntry();$('label').value=e.key;changeField();
  }
});
$('help').onclick=()=>{stop();$('guide').showModal();};
$('close').onclick=()=>$('guide').close();
$('export').onclick=()=>{
  stop();
  const link=document.createElement('a');
  link.href=URL.createObjectURL(new Blob([JSON.stringify(snapshot(),null,2)],{type:'application/json'}));
  link.download='protoke-sounds-'+new Date().toISOString().replaceAll(':','-')+'.json';
  link.click();setTimeout(()=>URL.revokeObjectURL(link.href),30000);
};
$('restore').onclick=()=>{stop();$('file').click();};
$('file').onchange=async()=>{
  const file=$('file').files[0];
  if(!file) return;
  try {
    const imported=JSON.parse(await file.text());
    const restored=parse(imported);
    if(!confirm('Replace this browser’s sound timeline with the imported copy? Export the current timeline first if you need both.'))return;
    data=restored;storageOK=true;undo.clear();
    lane=lanes.includes(imported.lane)?imported.lane:'master';
    show(Math.max(0,clips.findIndex(c=>c.id===imported.current)));persist();
  } catch(e) {warn('Import failed. '+e.message);}
  finally {$('file').value='';}
};
window.addEventListener('pagehide',()=>{row().position=position();persist();});
clips.forEach((v,i)=>{$('clip').add(new Option(v.id,i));data[v.id]=blank();});
try{
  const local=JSON.parse(localStorage.getItem(storageKey)||'null');
  if(local) {
    data=parse(local);
    lane=lanes.includes(local.lane)?local.lane:'master';
    index=Math.max(0,clips.findIndex(c=>c.id===local.current));
  }
  $('status').textContent=local?'Saved locally':'Local autosave';
}catch{
  storageOK=false;
  $('status').textContent='Local save unavailable · Export a copy';
  $('status').className='warn';
}
show(index);
new ResizeObserver(draw).observe(plot);
tick();
