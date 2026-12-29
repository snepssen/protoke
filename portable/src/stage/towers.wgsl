/*{
 "about": "A bank of ten frequency bands beside the picture's middle, with falling bars and peaks that hang.",
 "params": {"width": 0, "stagger": 0, "rise": 0, "balance": 0, "side": 0, "arc": 0, "barHeight": 0.48, "baseline": 0.661, "maxReach": 0.351, "band0": 0, "peak0": 0, "band1": 0, "peak1": 0, "band2": 0, "peak2": 0, "band3": 0, "peak3": 0, "band4": 0, "peak4": 0, "band5": 0, "peak5": 0, "band6": 0, "peak6": 0, "band7": 0, "peak7": 0, "band8": 0, "peak8": 0, "band9": 0, "peak9": 0, "gain": 1, "grow": 1}}*/
fn pass0(uv:vec2f)->vec4f {
    let bands=array<f32,10>(P.band0,P.band1,P.band2,P.band3,P.band4,P.band5,P.band6,P.band7,P.band8,P.band9);
    let peaks=array<f32,10>(P.peak0,P.peak1,P.peak2,P.peak3,P.peak4,P.peak5,P.peak6,P.peak7,P.peak8,P.peak9);
    let right = P.side > .5;
    let side = select(-1.,1.,right);
    let x = side * (uv.x - .5);
    let floorY = P.baseline + P.arc*.014*sin((x-.25)*11.);
    let w = P.width * .250;
    let inner = .256 - .032*P.rise;
    let height = floorY - uv.y;
    let arch = .038*sin(height*4.2 + .53*P.arc)*smoothstep(0.,.28,abs(height));
    let splay = (.077*P.stagger+.35*P.arc*(x-.35))*min(abs(height),.74);
    let t = (x-inner - arch+splay) / w;
    let band = u32(clamp(floor(10.*t),0.,9.));
    let sideGain = .92 + side*.10*P.balance;
    let gain = sideGain*(.78+.22*P.rise);
    let bar = min(1.,bands[band]);
    let peak = peaks[band];
    let extent = gain*P.barHeight*P.grow;
    let tall = min(P.maxReach*P.grow,extent*pow(bar,.94));
    let tip = min(P.maxReach*P.grow,extent*pow(peak,.94));
    let reflected = abs(height);
    let columns = 1.-smoothstep(.35,.47,abs(fract(10.*t)-.5));
    let grille = .66+.34*smoothstep(.04,.12,abs(fract(reflected*87.)-.5));
    let barLight = smoothstep(0.,.008,tall-reflected)*grille*(.20+.80*bar);
    let peakLight = exp(-pow((reflected-tip)/.003,2.))*smoothstep(.025,.24,peak);
    let reflect = select(.17*exp(10.*height),1.,height>=0.);
    let hue = mix(u.pal[14].rgb,u.pal[15].rgb,P.side);
    let white = mix(hue,vec3f(.92,.97,1.),.38);
    let n = select(0.,1.,t>=0. && t<1.);
    let rays = mix(.13,.96,smoothstep(0.,.76,bar));
    let light = n*columns*reflect*rays*smoothstep(.191,.245,x)*(hue*barLight*.81 + white*peakLight*.73);
    let haze = exp(-pow((x-.422)/.137,2.)-pow((height-.14)/.52,2.))*hue*(.023+.063*gain);
    let shaft = n*reflect*exp(-7.3*pow(fract(10.*t)-.5,2.))*smoothstep(0.,.09,tall-reflected)*rays;
    return vec4f(tex(src,uv).rgb + (light + haze + hue*shaft*.075)*P.gain,1.);
}
