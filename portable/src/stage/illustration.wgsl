/*{
 "about": "The artwork, full frame. Its subjects may breathe a little inside their own outline; edges and lettering stay.",
 "params": {"x0": 0, "y0": 0, "x1": 0, "y1": 0, "bounce0": 0, "bounce1": 0, "lean0": 0, "lean1": 0, "zoom0": 0, "zoom1": 0, "elastic0": 0, "elastic1": 0}}*/
fn displacement(uv:vec2f, pivot:vec2f, bob:f32, lean:f32, zoom:f32, elastic:f32) -> vec2f {
    let ratio = vec2f(aspect(),1.);
    let p = (uv-pivot)*ratio;
    let transformed = turn(p,-lean)/(1.+zoom);
    let bend = elastic*p.y*vec2f(.19*sin(8.*p.y),.16*sin(p.x*7.));
    return (transformed-p+bend)/ratio - vec2f(0.,bob);
}
fn pass0(uv:vec2f)->vec4f {
    let weights = tex(plate,uv);
    let d0 = displacement(uv,vec2f(P.x0,P.y0),P.bounce0,P.lean0,P.zoom0,P.elastic0);
    let d1 = displacement(uv,vec2f(P.x1,P.y1),P.bounce1,P.lean1,P.zoom1,P.elastic1);
    // Warp one continuous plate, pinning edges and lettering. No peeled foreground copy.
    let shifted = uv + weights.r*d0 + weights.g*d1;
    return vec4f(linear(tex(art,shifted).rgb),1.);
}
