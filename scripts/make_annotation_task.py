#!/usr/bin/env python3
"""Export a self-contained, unfilled annotation task for a local song excerpt."""
import argparse
import json
from pathlib import Path
import subprocess
import wave

import numpy as np


PAGE = '''<!doctype html>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Protoke annotation task</title>
<style>
:root{font:16px system-ui;color:#182128;background:#f4f4ef}main{max-width:980px;margin:2.5rem auto;padding:0 1rem} audio,canvas{width:100%}
canvas{height:110px;background:#172e36;cursor:crosshair} pre{white-space:pre-wrap;background:white;padding:1rem}
table{width:100%;border-collapse:collapse} th{text-align:left} td,th{padding:.35rem;border-bottom:1px solid #cbd6d6}
input,select,button{font:inherit;padding:.3rem;color:inherit}input[type=number]{width:5.5rem} label{display:block;margin:.5rem 0} #status{color:#8e382b}
</style>
<main><h1>Annotate the vocal performance</h1><p id="origin"></p><audio id="audio" controls src="excerpt.wav"></audio>
<canvas id="wave" width="900" height="100" aria-label="Waveform. Click to seek."></canvas>
<label>Playback speed <select id="speed"><option value="1">1×</option><option value="0.75">0.75×</option><option value="0.5">0.5×</option></select></label>
<details open><summary>Written lyric reference</summary><pre id="lyrics"></pre></details>
<p>Listen to the complete phrase. Enter each performed word and syllable. Add any selected phonemes, repeats and unwritten sounds. Mark omitted words without times. Times are relative to the excerpt.</p>
<table><thead><tr><th>Kind</th><th>Written or heard text</th><th>Start s</th><th>End s</th><th>Uncertainty</th><th>Actions</th></tr></thead><tbody id="rows"></tbody></table>
<p><button id="add">Add annotation</button> <button id="save">Download annotations</button></p><p id="status" role="status"></p></main>
<script src="task.js"></script>
<script>
const $ = id => document.getElementById(id), audio = $('audio'), canvas = $('wave'), ctx = canvas.getContext('2d');
$('origin').textContent = `${task.name} · excerpt starts at ${task.start.toFixed(3)} s in the original`; $('lyrics').textContent = task.lyrics;
function paint(){ ctx.fillStyle='#172e36';ctx.fillRect(0,0,900,100);ctx.strokeStyle='#7edacf';ctx.beginPath();task.peaks.forEach((v,i)=>{const x=i*900/task.peaks.length;ctx.moveTo(x,50-v*47);ctx.lineTo(x,50+v*47)});ctx.stroke();ctx.fillStyle='#ffc560';ctx.fillRect(audio.currentTime/task.duration*900,0,2,100); }
function button(name, action){ const b=document.createElement('button');b.textContent=name;b.onclick=action;return b; }
function row(){const tr=$('rows').insertRow(); const select=document.createElement('select');
 for(const kind of ['word','syllable','phoneme','added','repeat','omitted','unknown','echo'])select.add(new Option(kind,kind));
 tr.insertCell().append(select); const label=document.createElement('input');label.setAttribute('aria-label','Written or heard text');tr.insertCell().append(label);
 const times=['Start','End'].map(name=>{const cell=tr.insertCell(),i=document.createElement('input');i.type='number';i.step=.001;i.min=0;i.max=task.duration;i.setAttribute('aria-label',name+' seconds');cell.append(i,button('Set',()=>i.value=audio.currentTime.toFixed(3)));return i;});
 const uncertainty=document.createElement('input');uncertainty.placeholder='e.g. weak release';uncertainty.setAttribute('aria-label','Uncertainty');tr.insertCell().append(uncertainty);
 select.onchange=()=>times.forEach(t=>{t.disabled=select.value==='omitted';if(t.disabled)t.value='';});
 tr.insertCell().append(button('Play',()=>{if(!times[0].value||!times[1].value)return;audio.currentTime=+times[0].value;until=+times[1].value;audio.play();}),button('Remove',()=>tr.remove())); }
let until=null;
audio.ontimeupdate=()=>{if(until!==null&&audio.currentTime>=until){audio.pause();until=null;}paint();}; $('speed').onchange=e=>audio.playbackRate=+e.target.value;
canvas.onclick=e=>{const r=canvas.getBoundingClientRect();audio.currentTime=(e.clientX-r.left)/r.width*task.duration;until=null;paint();};
$('add').onclick=row; $('save').onclick=()=>{const events=[]; let i=0;
 for(const tr of $('rows').rows){const [kind,label,start,end,uncertainty]=tr.querySelectorAll('select,input');i++;
 if(!label.value.trim()||kind.value!=='omitted'&&(!start.value||!end.value||+start.value>=+end.value||+start.value<0||+end.value>task.duration)){$('status').textContent=`Check text and times in row ${i}.`;return;}
 const event={kind:kind.value,text:label.value,uncertainty:uncertainty.value};if(kind.value!=='omitted')Object.assign(event,{startSample:Math.round(+start.value*task.sampleRate),endSample:Math.round(+end.value*task.sampleRate)});events.push(event);}
 const {peaks,...record}=task; const url=URL.createObjectURL(new Blob([JSON.stringify({...record,events},null,2)],{type:'application/json'}));const a=document.createElement('a');a.href=url;a.download='annotations.json';a.click();URL.revokeObjectURL(url);$('status').textContent='Annotations exported.';};
row();paint();
</script>'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--audio", type=Path, required=True)
    parser.add_argument("--lyrics", type=Path, required=True)
    parser.add_argument("--start", type=float, required=True)
    parser.add_argument("--duration", type=float, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if not 0 <= args.start or not 1 <= args.duration <= 45:
        parser.error("Choose an excerpt between one and 45 seconds.")
    args.output.mkdir(mode=0o700)
    wavefile = args.output / "excerpt.wav"
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", args.audio, "-ss", str(args.start),
                    "-t", str(args.duration), "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", wavefile], check=True)
    with wave.open(str(wavefile)) as audio:
        signal = np.frombuffer(audio.readframes(audio.getnframes()), dtype="<i2").astype(np.float32)/32768
    if not len(signal):
        raise ValueError("The excerpt has no audio.")
    data = {"name": args.audio.stem, "start": args.start, "duration": len(signal)/16000,
            "sampleRate":16000,"lyrics":args.lyrics.read_text(),
            "peaks":[round(float(abs(chunk).max()),4) for chunk in np.array_split(signal,900)]}
    (args.output/"task.js").write_text("const task="+json.dumps(data,ensure_ascii=True)+";\n")
    (args.output/"Annotate.html").write_text(PAGE)


if __name__ == "__main__":
    main()
