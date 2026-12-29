/*{
 "about": "A wide pool of two colours behind a character. Bass and tension widen it.",
 "params": {"wash": 0, "turn": 0, "dim": 0}}*/
fn pass0(uv:vec2f)->vec4f {
    let p=centred(uv);
    let q=p-vec2f(P.turn*.55,-.16);
    let g=exp(-dot(q,q)*1.6);
    let c0=mix(u.pal[12].rgb,u.pal[13].rgb,smoothstep(-1.,1.,q.x));
    let dust=wave4(p*.11+u.time*.007).x;
    let v=(.12+g)*c0*(.34+.5*dust)*(.19+P.wash)*(1.-P.dim*.83);
    return vec4f(v,1.);
}
