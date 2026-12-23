extension MetalCompositor {
    static let visorShader = """
    #define GLOW_STRENGTH 0.68
    #define GLOW_FALLOFF 3.8
    struct Visor { float4 rotation; float4 bounds; float4 appearance; float4 channels; uint4 grid; float4 surface; float4 shape; };

    float3 visorInverse(float3 p, float3 a) {
        float c = cos(a.z), s = sin(a.z);
        p.xy = float2(c*p.x+s*p.y,-s*p.x+c*p.y);
        c = cos(a.y); s = sin(a.y);
        p.yz = float2(c*p.y+s*p.z,-s*p.y+c*p.z);
        c = cos(a.x); s = sin(a.x);
        p.xz = float2(c*p.x-s*p.z,s*p.x+c*p.z);
        return p;
    }
    uint visorCell(device const uchar *cover, int2 q, uint2 count, uint off) {
        if (any(q < 0) || any(uint2(q) >= count)) return 0;
        uint cell = uint(q.y)*count.x+uint(q.x);
        return (uint(cover[off+cell/4]) >> (2*(cell&3))) & 3;
    }
    float visorLED(device const uchar *cover, int2 q, constant Visor &v) {
        uint a = visorCell(cover,q,v.grid.xy,v.grid.z);
        uint b = visorCell(cover,q,v.grid.xy,v.grid.w);
        float2 levels = v.channels.xy;
        float first = a == 0 ? 0 : (a == 2 ? levels.y : levels.x);
        float second = b == 0 ? 0 : (b == 2 ? levels.y : levels.x);
        return mix(first,second,v.rotation.w);
    }
    fragment float4 paintVisor(Fragment f [[stage_in]],constant Visor &v [[buffer(2)]],
                               device const uchar *cover [[buffer(3)]]) {
        float2 pixel = (f.local*2-1)*1.36;
        float3 angle = v.rotation.xyz;
        float camera = 4.7;
        float3 eye = visorInverse(float3(0,0,camera),angle);
        float3 ray = visorInverse(float3(pixel/camera,-1),angle);
        float3 hit, n;
        float2 panel;
        if (v.shape.w > 0.) {
            // A convex sloped muzzle. The first intersection and outward
            // normal establish occlusion even when the surface has no colour.
            float2 bend = v.shape.yz;
            float a = dot(bend,ray.xy*ray.xy);
            float b = ray.z + v.shape.x*ray.y + 2.*dot(bend,eye.xy*ray.xy);
            float c = eye.z - v.surface.z + v.shape.x*eye.y + dot(bend,eye.xy*eye.xy);
            float determinant = b*b-4.*a*c;
            if (determinant < 0.) return float4(0.);
            float root = -b+sqrt(determinant);
            if (root < .0001) return float4(0.);
            float t = 2.*c/root;
            if (t <= 0.) return float4(0.);
            hit = eye + ray*t;
            float width = v.surface.x * (1.-v.surface.w*clamp(hit.y/v.surface.y,0.,1.));
            float2 edge = abs(hit.xy/float2(width,v.surface.y));
            // Rounded, tapered shoulder contour around the panel.
            if (dot(edge*edge,edge*edge)>1.) return float4(0.);
            n = normalize(float3(2.*bend*hit.xy+float2(0.,v.shape.x),1.));
            // Calibrate the LED coordinates to the flat grid in the neutral
            // view. Under motion each LED retains this same surface location.
            panel = hit.xy*camera/(camera-hit.z);
        } else {
            // Frozen E25 track assets keep their original interpretation.
            float3 axes = float3(1.,mix(.67,.80,v.appearance.w),mix(.40,.81,v.appearance.z));
            float3 o = eye/axes, d = ray/axes;
            float qa = dot(d,d), qb = dot(o,d), qc = dot(o,o)-1;
            float determinant = qb*qb-qa*qc;
            if (determinant < 0.) return float4(0.);
            hit = eye + ray*((-qb-sqrt(determinant))/qa);
            n = normalize(hit/(axes*axes));
            panel = float2(atan2(hit.x,hit.z/axes.z)*1.08,asin(clamp(hit.y/axes.y,-1.,1.))*1.28);
        }
        float facing = dot(n,normalize(eye-hit));
        if (facing <= 0.) return float4(0.);
        float rim = pow(1-facing,3);
        float3 sheen = normalize(float3(-.25,-.60,.88));
        float reflection = pow(max(0.,dot(n,sheen)),16.)*v.appearance.y;
        float3 shell = float3(.014,.028,.044)+float3(.032,.067,.098)*rim+
                       float3(.15,.26,.34)*reflection;
        float shellAlpha = v.appearance.x*(.88+.12*rim)*smoothstep(0.,.09,facing);
        float2 grid = (panel-v.bounds.xy)/(v.bounds.zw-v.bounds.xy)*float2(v.grid.xy);
        float core = 0., halo = 0., shape = 0.;
        if ((v.shape.w>0. || hit.z>0.) && all(grid > -1.) && all(grid < float2(v.grid.xy)+1.)) {
            int2 cell = int2(floor(grid));
            float2 g = fract(grid)-.5;
            float aa = clamp(max(fwidth(grid.x),fwidth(grid.y))*.57,.018,.27);
            float rounded = length(max(abs(g)-.27,0.))-.075+min(max(abs(g.x)-.27,abs(g.y)-.27),0.);
            float level = visorLED(cover,cell,v);
            // Only a lit LED occludes the halo; unlit cells stay glowing.
            shape = level > 0. ? 1-smoothstep(-aa,aa,rounded) : 0.;
            core = shape*level;
            if (v.channels.w>0.) {
                // Matches the flat face's libass glow (a blurred outline in the
                // face colour): a Gaussian falloff from each lit LED's rounded
                // edge, merged like a blurred union so neighbouring halos fill
                // the gaps between LEDs. Units are LED pitches.
                float merged = 0.;
                for (int j=-2;j<=2;++j) for (int i=-2;i<=2;++i) {
                    float level = visorLED(cover,cell+int2(i,j),v);
                    if (level<=0.) continue;
                    float2 q = abs(g-float2(i,j))-.27;
                    float outside = max(0.,length(max(q,0.))-.075);
                    merged += level*exp(-outside*outside*GLOW_FALLOFF);
                }
                halo = GLOW_STRENGTH*(1.-exp(-merged));
            }
        }
        core *= .72+.28*facing;
        // Like the flat outline glow, the halo surrounds the LED, never shows through it.
        halo *= (.68+.32*facing)*(1.-shape);
        float3 led = mix(f.color.rgb,f.color.brg,max(0.,v.channels.z));
        led = mix(led,f.color.gbr,max(0.,-v.channels.z));
        float3 emissive = led;
        float intensity = clamp(core+halo,0.,1.);
        float alpha = intensity + (1.-intensity)*shellAlpha;
        return float4((emissive*core+led*halo+shell*shellAlpha*(1.-intensity))/max(.001,alpha),alpha);
    }
    """
}
