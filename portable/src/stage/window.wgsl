/*{
 "about": "Warm light from a lamp or window that is painted in the artwork, spilling over what is near it.",
 "params": {"warm": 0, "dim": 0, "fuse": 0, "climb": 0, "x0": 0, "y0": 0, "x1": 0, "y1": 0, "fx": 0, "fy": 0, "span": 0, "windowEmission": 0.63, "windowBloom": 0.51, "keyGain": 1, "fillGain": 1, "night": 0.4, "keyW": 0.078, "keyH": 0.173, "fillW": 0.053, "fillH": 0.102},
 "uses": ["blends"]}*/
fn pool(uv:vec2f, at:vec2f, width:vec2f)->f32{
    let q = (uv-at)/width;
    return exp(-dot(q,q));
}
fn pass0(uv:vec2f)->vec4f {
    let base = tex(src,uv).rgb;
    let keyAt = vec2f(P.x0,P.y0);
    let fillAt = vec2f(P.x1,P.y1);
    let amber = u.pal[16].rgb;
    let surface = tex(matte,uv).b;
    let cabin = P.keyGain*pool(uv,keyAt,vec2f(P.keyW,P.keyH));
    let lantern = P.fillGain*.77*pool(uv,fillAt,vec2f(P.fillW,P.fillH));
    let wash = P.keyGain*pool(uv,keyAt+vec2f(.065,.13),vec2f(.29,.50));
    // Broad depth slope and low-passed tonal detail steer reflected light inside the subject.
    let offset = normalize(keyAt-uv+vec2f(.0001))*.012;
    let near = tex(matte,uv+offset).b;
    let depthSlope = clamp((near-surface)*2.,-.3,.3);
    let relief = clamp((luma(linear(tex(art,uv+offset).rgb))-luma(base))*.30,-.10,.10);
    let reflected = (.58 + depthSlope * surface*.38 + relief) * wash * P.warm;
    let night = layer_multiply(base,vec3f(.68,.72,.82), P.night+.52*P.dim);
    let warm = layer_soft_light(night,u.pal[17].rgb,min(.68,reflected));
    let spill = amber*(lantern*P.warm*.83 + reflected*.49);
    var c0 = layer_screen(warm,spill,.86);
    // Give the window a separate emission gain and a shoulder before shared bloom.
    let windowLight = layer_screen(c0,amber*cabin*P.warm*.83,.86)-c0;
    let exposed = c0+windowLight*P.windowEmission;
    let shoulder = smoothstep(.68,.99,max(exposed.r,max(exposed.g,exposed.b)));
    c0 += windowLight*P.windowEmission*mix(1.,P.windowBloom,shoulder);
    c0 = layer_color(c0,amber,.11*clamp(reflected,0.,1.));
    let flare = vec2f(P.fx+.014*sin(7.*P.climb),P.fy-P.span*P.climb);
    let spark = pool(uv,flare,vec2f(.004,.009))*3.8;
    let tail = pool(uv,flare+vec2f(0.,.05),vec2f(.004,.066))*smoothstep(0.,.014,uv.y-flare.y);
    // Only the source and trail are occluded. The light is added in the atmosphere pass.
    let distant = P.fuse*(spark+.72*tail)*u.pal[22].rgb*(1.-subject(uv));
    return vec4f(layer_add(c0,distant,1.),1.);
}
