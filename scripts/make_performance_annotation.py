#!/usr/bin/env python3
"""Export an offline task for complete performed-word annotation of one excerpt.

The page plays the master, the lead stem and the backing stem on one shared
clock, so a word can be heard in isolation and checked in context. Rows can
be pre-filled from Parakeet run separately on the lead and backing excerpts;
every pre-filled row starts unconfirmed and records whether it was edited,
so the effect of the pre-fill on the annotations can be measured later.
Times are exported in seconds and in master samples on the original song
clock. Nothing leaves the machine: the page has no network access.

Usage: make_performance_annotation.py --master WAV --lead WAV --backing WAV
       [--lyrics FILE] --start S --duration S --output DIR [--prefill]
"""
import argparse
import base64
import json
from pathlib import Path
import sys

import numpy as np
import soundfile as sf

PAGE = r'''<!doctype html>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Protoke performance annotation</title>
<style>
:root{font:15px system-ui;color:#182128;background:#f4f4ef}main{max-width:1180px;margin:1.5rem auto;padding:0 1rem}
canvas{width:100%;height:120px;background:#172e36;cursor:crosshair;display:block}
.bar{position:sticky;top:0;background:#f4f4ef;padding:.5rem 0;z-index:2;border-bottom:1px solid #cbd6d6}
.bar label{display:inline-block;margin-right:1rem}
table{width:100%;border-collapse:collapse}td,th{padding:.25rem;border-bottom:1px solid #cbd6d6;text-align:left;vertical-align:middle}
tr.unconfirmed{background:#fff6dd}tr.current{outline:2px solid #e08a1e}
input,select,button{font:inherit;padding:.2rem;color:inherit}input.t{width:5.6rem}input.text{width:10rem}
details pre{white-space:pre-wrap;background:white;padding:.8rem;max-height:14rem;overflow:auto}
#status{color:#8e382b}.help{color:#4d5a60;font-size:.9rem}
</style>
<main>
<h1>Annotate what was actually performed</h1>
<p id="origin"></p>
<div class="bar">
 <label>Listen to <select id="source"><option value="master">Master</option><option value="lead">Lead stem</option><option value="backing">Backing stem</option></select></label>
 <button id="play">Play / pause (space)</button>
 <label>Speed <select id="speed"><option>1</option><option>0.75</option><option>0.5</option></select></label>
 <span id="clock">0.000 s</span>
 <button id="add">Add row at playhead (A)</button> <button id="save">Download annotations</button>
 <span id="progress"></span> <span id="status" role="status"></span>
</div>
<canvas id="wave" width="1100" height="120" aria-label="Lead (top) and backing (bottom) waveforms. Click to seek."></canvas>
<p class="help">Yellow rows are machine suggestions: check each one by ear, correct it, then tick <b>OK</b>. Delete words that were not sung; add any that were.
Source: who sang it. Kind: <b>word</b> sung as written, <b>added</b> sung but not written, <b>repeat</b> an extra occurrence of a written word or line,
<b>partial</b> a cut-off word or stutter fragment, <b>vocalise</b> a non-word sound (oh, yeah-ee, breath effect), <b>omitted</b> a written word that was not sung (no times).
Mark doubtful boundaries in Uncertainty instead of guessing silently.</p>
<details><summary>Written lyric reference</summary><pre id="lyrics"></pre></details>
<table><thead><tr><th>OK</th><th>Kind</th><th>Source</th><th>Text heard</th><th>Start s</th><th>End s</th><th>Uncertainty</th><th></th></tr></thead><tbody id="rows"></tbody></table>
</main>
<script src="task.js"></script>
<script>
const $=id=>document.getElementById(id), canvas=$('wave'), ctx=canvas.getContext('2d');
const players={}; for(const s of ['master','lead','backing']){const p=players[s]=new Audio();p.preload='auto';
 p.src=task.audio?task.audio[s]:task.files[s];  // embedded audio needs no file access, so double-clicking the page works in every browser
 p.onerror=()=>{$('status').textContent=`Could not load the ${s} audio.`};}
let current='master', until=null;
const P=()=>players[current];
$('origin').textContent=`${task.name} · excerpt ${task.start.toFixed(2)}–${(task.start+task.duration).toFixed(2)} s of the song`;
$('lyrics').textContent=task.lyrics||'(no written lyrics supplied)';
function now(){return P().currentTime}
function switchTo(s){const t=now(),playing=!P().paused;P().pause();current=s;P().currentTime=t;P().playbackRate=+$('speed').value;if(playing)P().play();}
$('source').onchange=e=>switchTo(e.target.value);
$('speed').onchange=e=>{for(const p of Object.values(players))p.playbackRate=+e.target.value};
$('play').onclick=e=>{e.currentTarget.blur();until=null;if(P().paused)P().play().catch(err=>$('status').textContent='Playback failed: '+err.message);else P().pause()};
function paint(){ctx.fillStyle='#172e36';ctx.fillRect(0,0,1100,120);
 const draw=(peaks,mid,colour)=>{ctx.strokeStyle=colour;ctx.beginPath();peaks.forEach((v,i)=>{const x=i*1100/peaks.length;ctx.moveTo(x,mid-v*28);ctx.lineTo(x,mid+v*28)});ctx.stroke()};
 draw(task.peaks.lead,32,'#7edacf');draw(task.peaks.backing,90,'#c7a6ff');
 ctx.fillStyle='rgba(255,197,96,.25)';
 for(const r of rowsData()){if(r.start!=null&&r.end!=null)ctx.fillRect(r.start/task.duration*1100,r.source==='backing'?62:4,Math.max(1,(r.end-r.start)/task.duration*1100),56)}
 ctx.fillStyle='#ffc560';ctx.fillRect(now()/task.duration*1100,0,2,120);$('clock').textContent=now().toFixed(3)+' s';}
function tick(){if(until!==null&&now()>=until){P().pause();until=null}paint();requestAnimationFrame(tick)}
canvas.onclick=e=>{const r=canvas.getBoundingClientRect();P().currentTime=(e.clientX-r.left)/r.width*task.duration;until=null};
function el(tag,props={}){return Object.assign(document.createElement(tag),props)}
function sel(options,value){const s=el('select');for(const o of options)s.add(new Option(o,o));s.value=value;return s}
function timeInput(v){const i=el('input',{type:'number',step:0.001,min:0,max:task.duration,className:'t'});if(v!=null)i.value=v.toFixed(3);return i}
function addRow(d={}){const tr=$('rows').insertRow();tr._d=d;
 const ok=el('input',{type:'checkbox',checked:!!d.confirmed,title:'Confirmed by ear'});
 const kind=sel(['word','added','repeat','partial','vocalise','omitted','unsure'],d.kind||'word');
 const source=sel(['lead','backing','both','unsure'],d.source||'lead');
 const text=el('input',{className:'text',value:d.text||''});
 const start=timeInput(d.start),end=timeInput(d.end),unc=el('input',{value:d.uncertainty||'',placeholder:'e.g. release unclear'});
 const nudge=(i,delta)=>{i.value=Math.max(0,(+i.value||0)+delta).toFixed(3);changed()};
 const tcell=i=>{const c=el('span');c.append(i,' ',el('button',{textContent:'set',onclick:()=>{i.value=now().toFixed(3);changed()}}),
   el('button',{textContent:'−',title:'−10 ms',onclick:()=>nudge(i,-.01)}),el('button',{textContent:'+',title:'+10 ms',onclick:()=>nudge(i,.01)}));return c};
 function changed(){tr._d.edited=true;state()}
 function state(){tr.className=ok.checked?'':'unconfirmed';const off=kind.value==='omitted';start.disabled=end.disabled=off;progress()}
 for(const i of [kind,source,text,start,end,unc])i.addEventListener('input',changed);ok.onchange=state;
 const play=el('button',{textContent:'▶',title:'Play this row',onclick:()=>{if(start.value&&end.value){P().currentTime=Math.max(0,+start.value-.15);until=+end.value+.1;P().play().catch(err=>$('status').textContent='Playback failed: '+err.message)}}});
 const ctx2=el('button',{textContent:'⟲',title:'Play with 1.5 s context',onclick:()=>{if(start.value){P().currentTime=Math.max(0,+start.value-1.5);until=(+end.value||+start.value)+1.5;P().play().catch(err=>$('status').textContent='Playback failed: '+err.message)}}});
 const del=el('button',{textContent:'✕',title:'Remove row',onclick:()=>{tr.remove();progress()}});
 [ok,kind,source,text,tcell(start),tcell(end),unc].forEach(x=>tr.insertCell().append(x));tr.insertCell().append(play,ctx2,del);
 tr._get=()=>({confirmed:ok.checked,kind:kind.value,source:source.value,text:text.value.trim(),start:start.value===''?null:+start.value,
   end:end.value===''?null:+end.value,uncertainty:unc.value,prefilled:!!d.prefilled,edited:!!tr._d.edited,
   suggestion:d.prefilled?{text:d.text,start:d.start,end:d.end,source:d.source}:undefined});
 state();return tr}
function rowsData(){return [...$('rows').rows].map(r=>r._get())}
function progress(){const r=rowsData();$('progress').textContent=`${r.filter(x=>x.confirmed).length}/${r.length} confirmed`}
$('add').onclick=()=>{const t=now();const tr=addRow({kind:'added',start:t,end:t+.3,confirmed:false});tr.scrollIntoView({block:'center'})};
document.addEventListener('keydown',e=>{if(e.target.tagName==='INPUT'||e.target.tagName==='SELECT')return;
 if(e.code==='Space'){e.preventDefault();$('play').click()} if(e.key==='a'){$('add').click()}});
$('save').onclick=()=>{const rows=rowsData();
 for(const [i,r] of rows.entries()){if(!r.text){$('status').textContent=`Row ${i+1} has no text.`;return}
  if(r.kind!=='omitted'&&(r.start==null||r.end==null||r.start>=r.end)){$('status').textContent=`Check the times in row ${i+1}.`;return}}
 const events=rows.map(r=>({...r,songStart:r.start==null?null:+(task.start+r.start).toFixed(4),songEnd:r.end==null?null:+(task.start+r.end).toFixed(4),
   masterStartSample:r.start==null?null:Math.round((task.start+r.start)*task.masterRate),masterEndSample:r.end==null?null:Math.round((task.start+r.end)*task.masterRate)}));
 const {peaks,lyrics,...meta}=task;const blob=new Blob([JSON.stringify({...meta,savedAt:new Date().toISOString(),events},null,1)],{type:'application/json'});
 const a=el('a',{href:URL.createObjectURL(blob),download:`${task.slug}.annotations.json`});a.click();$('status').textContent='Saved to your Downloads folder.'};
(task.prefill||[]).forEach(d=>addRow({...d,prefilled:true,confirmed:false}));progress();tick();
</script>'''


def excerpt(path, start, duration, target):
    info = sf.info(str(path))
    first = int(round(start * info.samplerate))
    audio, rate = sf.read(str(path), start=first, frames=int(round(duration * info.samplerate)), dtype="float32", always_2d=True)
    sf.write(target, audio, rate, subtype="PCM_16")  # playback copy only
    mono = audio.mean(axis=1)
    peaks = [round(float(np.abs(c).max()), 4) for c in np.array_split(mono, 1100)]
    top = max(peaks) or 1
    return rate, [round(p / top, 4) for p in peaks]


def prefill(files, ffmpeg):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import transcribe
    rows = []
    for source in ("lead", "backing"):
        for word in transcribe.transcribe(str(files[source]), "mlx-parakeet", ffmpeg=ffmpeg):
            rows.append({"kind": "word", "source": source, "text": word["text"].strip(),
                         "start": round(word["start"], 3), "end": round(word["end"], 3)})
    return sorted(rows, key=lambda r: r["start"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("master", "lead", "backing", "output"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    parser.add_argument("--lyrics", type=Path)
    parser.add_argument("--start", type=float, required=True)
    parser.add_argument("--duration", type=float, required=True)
    parser.add_argument("--name", required=True)
    parser.add_argument("--prefill", action="store_true")
    parser.add_argument("--ffmpeg", default="ffmpeg")
    args = parser.parse_args()
    args.output.mkdir(parents=True, mode=0o700)
    files, peaks, rates = {}, {}, {}
    for source in ("master", "lead", "backing"):
        files[source] = args.output / f"{source}.wav"
        rates[source], peaks[source] = excerpt(getattr(args, source), args.start, args.duration, files[source])
    slug = "".join(c if c.isalnum() else "-" for c in args.name.lower()).strip("-") + f"-{int(args.start)}s"
    task = {"name": args.name, "slug": slug, "start": args.start, "duration": args.duration,
            "masterRate": sf.info(str(args.master)).samplerate,
            "sources": {s: {"path": str(getattr(args, s))} for s in ("master", "lead", "backing")},
            "files": {s: f"{s}.wav" for s in files},
            "audio": {s: "data:audio/wav;base64," + base64.b64encode(files[s].read_bytes()).decode() for s in files},
            "lyrics": args.lyrics.read_text() if args.lyrics else "",
            "peaks": {"lead": peaks["lead"], "backing": peaks["backing"]},
            "prefill": prefill(files, args.ffmpeg) if args.prefill else [],
            "prefillEngine": "mlx-parakeet (lead and backing excerpts separately)" if args.prefill else None}
    (args.output / "task.js").write_text("const task=" + json.dumps(task, ensure_ascii=True) + ";\n")
    (args.output / "Annotate.html").write_text(PAGE)
    print(f"{args.name}: {len(task['prefill'])} suggested rows", file=sys.stderr)


if __name__ == "__main__":
    main()
