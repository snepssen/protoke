// Linear RGB with straight source colour and explicit coverage. All paths return HDR-safe RGB.
fn layer_normal(base:vec3f, source:vec3f, coverage:f32)->vec3f {
    return mix(base,source,clamp(coverage,0.,1.));
}
fn layer_add(base:vec3f, emission:vec3f, gain:f32)->vec3f {
    return base+max(emission,vec3f(0.))*max(gain,0.);
}
fn layer_screen(base:vec3f, light:vec3f, gain:f32)->vec3f {
    return base + max(vec3f(1.)-base,vec3f(0.))*(1.-exp(-max(light*gain,vec3f(0.))));
}
fn layer_multiply(base:vec3f, transmission:vec3f, amount:f32)->vec3f {
    return mix(base,base*clamp(transmission,vec3f(0.),vec3f(1.)),clamp(amount,0.,1.));
}
fn layer_overlay(base:vec3f, source:vec3f, amount:f32)->vec3f {
    let b=clamp(base,vec3f(0.),vec3f(1.));
    let f=clamp(source,vec3f(0.),vec3f(1.));
    let value=select(2.*b*f,1.-2.*(1.-b)*(1.-f),b>vec3f(.5));
    return base+(value-b)*clamp(amount,0.,1.);
}
fn layer_soft_light(base:vec3f, source:vec3f, amount:f32)->vec3f {
    let b=clamp(base,vec3f(0.),vec3f(1.));
    let f=clamp(source,vec3f(0.),vec3f(1.));
    let lift=select(((16.*b-12.)*b+4.)*b,sqrt(b),b>vec3f(.25));
    let value=select(b-(1.-2.*f)*b*(1.-b),b+(2.*f-1.)*(lift-b),f>vec3f(.5));
    return base+(value-b)*clamp(amount,0.,1.);
}
fn layer_color(base:vec3f, tint:vec3f, amount:f32)->vec3f {
    let ratio=tint/max(luma(tint),.01);
    let chroma=luma(base)*(ratio-1.);
    let strength=min(clamp(amount,0.,1.),min(
        base.r/max(-chroma.r,.0001),min(base.g/max(-chroma.g,.0001),base.b/max(-chroma.b,.0001))));
    return base+chroma*strength;
}
