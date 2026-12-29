/*{
 "about": "Distant fireworks in an open sky, behind the subject.",
 "params": {"gain": 0, "x0": 0, "x1": 0, "height": 0},
 "particles": 2688}*/
// Two sources in the illustration. Light trails sample earlier ballistic positions analytically.
fn spark(n:u32)->Spark {
    let e=u.ev[n/896u];
    let j=n%896u;
    let f=f32(j%14u)/14.;
    let age=u.time-e.x-.32*f;
    if age<0. || age>1.8 {return Spark(vec2f(3.),vec2f(0.),0.,vec4f(0.),0.);}
    let right=e.z>.5;
    let home=centred(select(vec2f(P.x0,P.height),vec2f(P.x1,P.height),right));
    let r=rnd2(j/14u,u32(111.*e.w));
    let theta=(r.x-.5)*2.53;
    let speed=(.48+r.y*.69)*e.y;
    let vel=vec2f(sin(theta),-cos(theta))*speed;
    let drag=1.-exp(-1.32*age);
    let at=home+vel*drag/1.32+vec2f(.031*age,.29*age*age);
    let tangent=vel*(1.-drag)+vec2f(.031,.58*age);
    let rgb=mix(select(u.pal[20].rgb,u.pal[21].rgb,right),u.pal[5].rgb,r.y*r.y);
    let power=P.gain*(1.-f)*(1.-smoothstep(.42,1.52,age))*smoothstep(0.,.14,age);
    return Spark(at,tangent*.015,.005,vec4f(rgb*power,0.),0.);
}
fn shade(l:vec2f,c0:vec4f,d:f32,uv:vec2f)->vec4f{
    return vec4f(c0.rgb*exp(-2.6*dot(l,l))*(1.-subject(uv)),0.);
}
