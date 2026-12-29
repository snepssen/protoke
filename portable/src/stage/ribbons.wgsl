/*{
 "about": "One long strip for one instrument. Its waves run on the song's beat and grow with the instrument; light runs along it on that instrument's own entries.",
 "params": {"orbitX": 0, "orbitY": 0, "lean": 0, "span": 0, "arch": 0, "pitch": 0, "phase": 0, "energy": 0, "activity": 0, "twist": 0, "depth": 0, "tint": 0, "headx": 0, "heady": 0, "gain": 1, "shift": 0, "face": 1, "faceX": 0.5, "faceY": 0.34, "faceW": 0.246, "faceH": 0.219, "quietTop": 0.662, "quietEnd": 2},
 "particles": 2860}*/
fn curve(t: f32, fibre: f32) -> vec3f {
    let edge = 2.*t-1.;
    let bell = 1.-edge*edge;
    let phase = P.phase + .51*P.tint;
    let wave = sin(phase-3.8*edge) + .28*sin(.5*phase+2.6*edge);
    let sweep = (.062+.157*P.energy)*wave;
    let softWings = edge*edge*(P.arch+.07*sin(.43*phase+edge*1.6));
    let pitchLift = P.pitch*(.124+.052*cos(3.14*edge));
    let local = vec2f(edge*P.span,.042*bell+sweep-softWings-pitchLift);
    let depth = P.depth + (.078+.063*P.activity)*sin(.49*phase+2.7*edge);
    let twist = P.twist + 1.75*edge+.37*sin(phase*.47-edge*2.);
    let width = (.025+.046*P.energy)*(.53+.47*bell);
    let ribbon = turn(local,P.lean)+vec2f(P.orbitX,P.orbitY+P.shift)
        +width*fibre*vec2f(.28*sin(twist),cos(twist));
    return vec3f(ribbon/(1.-.24*depth),depth);
}

fn spark(n: u32) -> Spark {
    let t = f32(n % 220u)/220.;
    let fibre = f32(n / 220u)/6.-1.;
    let p = curve(t,fibre);
    let q = curve(t+1./220.,fibre);
    let hem = pow(abs(fibre),10.);
    let end = smoothstep(0.,.067,min(t,1.-t));
    let dye = u.pal[6u + u32(P.tint) % 6u].rgb;
    var clearing = vec3f(0.);
    // Light travelling along the strip. Each strip has its own dated events and direction.
    for (var i=0u;i<4u;i++) {
        let event = u.ev[i];
        let age = max(0.,u.time-event.x);
        let speed = abs(event.w);
        let pos = select(t,1.-t,event.w<0.);
        let wave = pos-speed*age;
        let entry = smoothstep(0.,.13,age);
        let decay = exp(-age*(.66 + .19*abs(event.z)));
        let core = exp(-wave*wave*402.);
        let wake = exp(-pow((wave+.045)*14.,2.))*.19;
        let hue = select(vec3f(1.,.51,.20),vec3f(.40,.74,1.),event.z>=0.);
        let pearl = mix(dye,mix(hue,vec3f(1.),.61),.65);
        clearing += (core+wake)*entry*decay*event.y*pearl;
    }
    let base = (.064+.54*P.energy)*(.25+1.53*hem)*dye;
    let lit = (base + clearing*(.85+.52*hem))*end*(1.+p.z*.37)*P.gain;
    return Spark(.5*(p.xy+q.xy),.5*(q.xy-p.xy),.0042+.0013*hem,vec4f(lit,0.),p.z);
}
fn shade(local: vec2f, color: vec4f, depth: f32, uv: vec2f) -> vec4f {
    let head = (uv-vec2f(P.faceX+P.headx,P.faceY+P.heady))/vec2f(P.faceW,P.faceH);
    let proximity = P.face*exp(-1.32*dot(head,head));
    let underFace = 1.-proximity*mix(.83,.57,smoothstep(-.5,.5,depth));
    let lyricSpace = 1.-.81*smoothstep(P.quietTop,P.quietTop+.13,uv.y)*(1.-smoothstep(P.quietEnd,P.quietEnd+.13,uv.y));
    let fibre = exp(-3.2*local.y*local.y)*(1.-smoothstep(.51,1.,abs(local.x)));
    return vec4f(color.rgb*fibre*underFace*lyricSpace,0.);
}
