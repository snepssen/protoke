/*{
 "about": "Light from the sky and air in front of the picture. It reaches everything, lettering too.",
 "params": {"mist": 0, "cool": 0, "flash": 1, "fuse": 0, "climb": 0, "fx": 0, "fy": 0, "span": 0, "sky0": 0, "sky1": 0, "skyY": 0, "motion": 1, "ambient": 1},
 "uses": ["blends"]}*/
fn pool(uv:vec2f, at:vec2f, width:vec2f)->f32{
    let q=(uv-at)/width;
    return exp(-dot(q,q));
}
fn pass0(uv:vec2f)->vec4f {
    let base = tex(src,uv).rgb;
    let ice = u.pal[18].rgb;
    // The matte is heavily softened and only trims the exposure. Every region receives light.
    let depth = tex(matte,uv).b;
    let allowance = (1.-.17*depth)*(.76+.24*tex(plate,uv).b);
    var light = ice*(.028+.047*P.cool)*pool(uv,vec2f(.75,.35),vec2f(.44,.55))*P.ambient;
    var glare = vec3f(0.);
    for(var i=0u;i<4u;i++){
        let e = u.ev[i];
        let age = u.time-e.x;
        let x = select(P.sky0,P.sky1,e.z>.5);
        let source = vec2f(x,P.skyY-.08);
        let timing = smoothstep(.015,.20,age)*exp(-max(age-.14,0.)*2.35);
        let pulse = min(e.y,1.)*timing*P.flash;
        let hue = select(u.pal[19].rgb,ice,e.z>.5);
        light += hue*pulse*(.30*pool(uv,source,vec2f(.29,.47))
                           +.103*pool(uv,source,vec2f(.62,.85)));
        let core = .06*pool(uv,source,vec2f(.07,.17));
        let streak = .035*pool(uv,source,vec2f(.27,.064));
        glare += hue*pulse*(core+streak);
    }
    let ascend = vec2f(P.fx,P.fy-P.span*P.climb);
    light += u.pal[23].rgb*.14*P.fuse*pool(uv,ascend,vec2f(.16,.27));
    let spill = light/(1.+1.8*light);
    let lit = layer_screen(base,spill*allowance,.78);
    // Foreground suspended air with broad low-contrast detail and no silhouette input.
    let grain = wave4(uv*vec2f(.21,.17)+vec2f(-.009*u.time*P.motion,0.)).g;
    let drift = pool(uv,vec2f(.56,.64),vec2f(.72,.31));
    let fog = P.mist*drift*(.29+.71*grain);
    let scatter = vec3f(.16,.20,.33)+light*.33;
    let veil = layer_normal(lit, scatter + .36*lit, fog*.145);
    return vec4f(layer_add(veil,glare*allowance,.63),1.);
}
