// Written by portable/examples/stage_shaders.rs from portable/src/stage/*.wgsl. Change those, not this file.

/// The stage's shaders, and what each effect takes, in the order of its values.
enum StageShaders {
    struct Pass { let out: String?, scale: Float, inputs: [String] }
    struct Effect { let source: String, params: [(String, Float)], passes: [Pass], particles: Int }

    static let places = 48, events = 24, colours = 24

    static let begin = #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_4 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_4 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_5 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_5, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_5 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct beginInput {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct beginOutput {
    metal::float4 member_1 [[color(0)]];
};
fragment beginOutput begin(
  beginInput varyings_1 [[stage_in]]
, metal::float4 at [[position]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> art [[texture(1)]]
) {
    const Screen i_1 = { at, varyings_1.uv };
    metal::float4 _e3 = tex(art, i_1.uv, clampy);
    metal::float3 _e5 = linear(_e3.xyz);
    return beginOutput { metal::float4(_e5, 1.0) };
}
"""#

    static let finish = #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v_1
) {
    return metal::select(metal::pow((v_1 + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v_1 / metal::float3(12.92), v_1 <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_2
) {
    return metal::dot(v_2, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_3,
    float r
) {
    float s_1 = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_3.x) - (s_1 * v_3.y), (s_1 * v_3.x) + (q * v_3.y));
}

uint pcg(
    uint v_4
) {
    uint s_2 = (v_4 * 747796405u) + 2891336453u;
    uint w = ((s_2 >> ((s_2 >> 28u) + 4u)) ^ s_2) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_4 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_4 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_5 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_5, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_5 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}

metal::uint2 naga_f2u32(metal::float2 value) {
    return static_cast<metal::uint2>(metal::clamp(value, 0.0, 4294967000.0));
}


struct finishInput {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct finishOutput {
    metal::float4 member_1 [[color(0)]];
};
fragment finishOutput finish(
  finishInput varyings_1 [[stage_in]]
, metal::float4 at [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
, metal::texture2d<float, metal::access::sample> art [[texture(1)]]
, metal::texture2d<float, metal::access::sample> lyric [[texture(6)]]
) {
    const Screen i_1 = { at, varyings_1.uv };
    metal::float3 v = {};
    metal::float3 s = {};
    metal::float4 _e3 = tex(src, i_1.uv, clampy);
    v = metal::max(_e3.xyz, metal::float3(0.0));
    float _e10 = v.x;
    float _e12 = v.y;
    float _e14 = v.z;
    float top = metal::max(_e10, metal::max(_e12, _e14));
    if (top > 1.0) {
        float over = 1.0 - (1.0 / top);
        metal::float3 _e23 = v;
        v = metal::mix(_e23 / metal::float3(top), metal::float3(1.0), over * over);
    }
    metal::float3 _e30 = v;
    metal::float3 _e39 = v;
    metal::float3 _e42 = v;
    s = metal::select((1.055 * metal::pow(_e30, metal::float3(0.41666666))) - metal::float3(0.055), _e39 * 12.92, _e42 <= metal::float3(0.0031308));
    metal::float2 _e51 = u.full;
    metal::uint2 cell = naga_f2u32(i_1.uv * _e51);
    float _e60 = rnd(cell.x + (4096u * cell.y), 1u);
    float _e67 = rnd(cell.x + (4096u * cell.y), 2u);
    metal::float3 _e73 = v;
    float _e74 = luma(_e73);
    metal::float4 _e77 = tex(art, i_1.uv, clampy);
    metal::float3 _e79 = linear(_e77.xyz);
    float _e80 = luma(_e79);
    metal::float3 _e86 = s;
    s = _e86 + metal::float3((((_e60 - _e67) * 0.5) / 255.0) * metal::step(0.0005, metal::abs(_e74 - _e80)));
    metal::float4 _e91 = tex(lyric, i_1.uv, clampy);
    metal::float3 _e92 = s;
    return finishOutput { metal::float4(metal::clamp((_e92 * (1.0 - _e91.w)) + _e91.xyz, metal::float3(0.0), metal::float3(1.0)), 1.0) };
}
"""#

    static let effects: [String: Effect] = [
        "velvet": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_4 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_4 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_5 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_5, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_5 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

metal::float4 pass0_(
    metal::float2 uv_5,
    constant Stage& u,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 _e1 = centred(uv_5, u);
    float _e6 = u.p.inner[0].y;
    metal::float2 q_2 = _e1 - metal::float2(_e6 * 0.55, -0.16);
    float g = metal::exp(-(metal::dot(q_2, q_2)) * 1.6);
    metal::float4 _e20 = u.pal.inner[12];
    metal::float4 _e25 = u.pal.inner[13];
    metal::float3 c0_ = metal::mix(_e20.xyz, _e25.xyz, metal::smoothstep(-1.0, 1.0, q_2.x));
    float _e36 = u.time;
    metal::float4 _e41 = wave4_((_e1 * 0.11) + metal::float2(_e36 * 0.007), noise);
    float dust = _e41.x;
    float _e55 = u.p.inner[0].z;
    float _e63 = u.p.inner[0].x;
    metal::float3 v_4 = ((((0.12 + g) * c0_) * (0.34 + (0.5 * dust))) * (0.19 + _e55)) * (1.0 - (_e63 * 0.83));
    return metal::float4(v_4, 1.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct stage0_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage0_Output {
    metal::float4 member_1 [[color(0)]];
};
fragment stage0_Output stage0_(
  stage0_Input varyings_1 [[stage_in]]
, metal::float4 at [[position]]
, constant Stage& u [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> noise [[texture(4)]]
) {
    const Screen i_1 = { at, varyings_1.uv };
    metal::float4 _e2 = pass0_(i_1.uv, u, noise);
    return stage0_Output { _e2 };
}
"""#,
            params: [("dim", 0.0), ("turn", 0.0), ("wash", 0.0)],
            passes: [Pass(out: nil, scale: 1.0, inputs: [])], particles: 0),
        "ribbons": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};
struct Spark {
    metal::float2 at;
    metal::float2 axis;
    float wide;
    char _pad3[12];
    metal::float4 colour;
    float extra;
    char _pad5[12];
};
struct Dot {
    metal::float4 at;
    metal::float2 local;
    char _pad2[8];
    metal::float4 colour;
    float extra;
    char _pad4[4];
    metal::float2 uv;
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_5 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_5 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_5) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_5) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_5) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_6 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_6, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_6 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

metal::float3 curve(
    float t_2,
    float fibre,
    constant Stage& u
) {
    float edge = (2.0 * t_2) - 1.0;
    float bell = 1.0 - (edge * edge);
    float _e13 = u.p.inner[3].w;
    float _e18 = u.p.inner[5].y;
    float phase = _e13 + (0.51 * _e18);
    float wave = metal::sin(phase - (3.8 * edge)) + (0.28 * metal::sin((0.5 * phase) + (2.6 * edge)));
    float _e39 = u.p.inner[0].w;
    float sweep = (0.062 + (0.157 * _e39)) * wave;
    float _e50 = u.p.inner[0].y;
    float softWings = (edge * edge) * (_e50 + (0.07 * metal::sin((0.43 * phase) + (edge * 1.6))));
    float _e65 = u.p.inner[4].x;
    float pitchLift = _e65 * (0.124 + (0.052 * metal::cos(3.14 * edge)));
    float _e78 = u.p.inner[5].x;
    metal::float2 local_1 = metal::float2(edge * _e78, (((0.042 * bell) + sweep) - softWings) - pitchLift);
    float _e90 = u.p.inner[0].z;
    float _e95 = u.p.inner[0].x;
    float depth_1 = _e90 + ((0.078 + (0.063 * _e95)) * metal::sin((0.49 * phase) + (2.7 * edge)));
    float _e112 = u.p.inner[5].z;
    float twist = (_e112 + (1.75 * edge)) + (0.37 * metal::sin((phase * 0.47) - (edge * 2.0)));
    float _e129 = u.p.inner[0].w;
    float width = (0.025 + (0.046 * _e129)) * (0.53 + (0.47 * bell));
    float _e143 = u.p.inner[3].x;
    metal::float2 _e144 = turn(local_1, _e143);
    float _e149 = u.p.inner[3].y;
    float _e154 = u.p.inner[3].z;
    float _e159 = u.p.inner[4].w;
    metal::float2 ribbon = (_e144 + metal::float2(_e149, _e154 + _e159)) + ((width * fibre) * metal::float2(0.28 * metal::sin(twist), metal::cos(twist)));
    return metal::float3(ribbon / metal::float2(1.0 - (0.24 * depth_1)), depth_1);
}

uint naga_div(uint lhs, uint rhs) {
    return lhs / metal::select(rhs, 1u, rhs == 0u);
}

Spark spark(
    uint n_1,
    constant Stage& u
) {
    metal::float3 clearing = metal::float3(0.0);
    uint i_4 = 0u;
    float t_3 = static_cast<float>(naga_mod(n_1, 220u)) / 220.0;
    float fibre_1 = (static_cast<float>(naga_div(n_1, 220u)) / 6.0) - 1.0;
    metal::float3 _e13 = curve(t_3, fibre_1, u);
    metal::float3 _e16 = curve(t_3 + 0.0045454544, fibre_1, u);
    float hem = metal::pow(metal::abs(fibre_1), 10.0);
    float end = metal::smoothstep(0.0, 0.067, metal::min(t_3, 1.0 - t_3));
    float _e33 = u.p.inner[5].y;
    metal::float4 _e39 = u.pal.inner[6u + naga_mod(naga_f2u32(_e33), 6u)];
    metal::float3 dye = _e39.xyz;
    uint2 loop_bound = uint2(4294967295u);
    bool loop_init = true;
    while(true) {
        if (metal::all(loop_bound == uint2(0u))) { break; }
        loop_bound -= uint2(loop_bound.y == 0u, 1u);
        if (!loop_init) {
            uint _e125 = i_4;
            i_4 = _e125 + 1u;
        }
        loop_init = false;
        uint _e46 = i_4;
        if (_e46 < 4u) {
        } else {
            break;
        }
        {
            uint _e51 = i_4;
            metal::float4 event = u.ev.inner[_e51];
            float _e56 = u.time;
            float age = metal::max(0.0, _e56 - event.x);
            float speed = metal::abs(event.w);
            float pos = (event.w < 0.0) ? (1.0 - t_3) : t_3;
            float wave_1 = pos - (speed * age);
            float entry = metal::smoothstep(0.0, 0.13, age);
            float decay = metal::exp(-(age) * (0.66 + (0.19 * metal::abs(event.z))));
            float core = metal::exp((-(wave_1) * wave_1) * 402.0);
            float wake = metal::exp(-(metal::pow((wave_1 + 0.045) * 14.0, 2.0))) * 0.19;
            metal::float3 hue = (event.z >= 0.0) ? metal::float3(0.4, 0.74, 1.0) : metal::float3(1.0, 0.51, 0.2);
            metal::float3 pearl = metal::mix(dye, metal::mix(hue, metal::float3(1.0), 0.61), 0.65);
            metal::float3 _e122 = clearing;
            clearing = _e122 + (((((core + wake) * entry) * decay) * event.y) * pearl);
        }
    }
    float _e131 = u.p.inner[0].w;
    metal::float3 base = ((0.064 + (0.54 * _e131)) * (0.25 + (1.53 * hem))) * dye;
    metal::float3 _e142 = clearing;
    float _e160 = u.p.inner[2].y;
    metal::float3 lit = (((base + (_e142 * (0.85 + (0.52 * hem)))) * end) * (1.0 + (_e13.z * 0.37))) * _e160;
    return Spark {0.5 * (_e13.xy + _e16.xy), 0.5 * (_e16.xy - _e13.xy), 0.0042 + (0.0013 * hem), {}, metal::float4(lit, 0.0), _e13.z};
}

metal::float4 shade(
    metal::float2 local,
    metal::float4 color,
    float depth,
    metal::float2 uv_5,
    constant Stage& u
) {
    float _e8 = u.p.inner[1].w;
    float _e13 = u.p.inner[2].z;
    float _e19 = u.p.inner[2].x;
    float _e24 = u.p.inner[2].w;
    float _e32 = u.p.inner[1].z;
    float _e37 = u.p.inner[1].y;
    metal::float2 head = (uv_5 - metal::float2(_e8 + _e13, _e19 + _e24)) / metal::float2(_e32, _e37);
    float _e44 = u.p.inner[1].x;
    float proximity = _e44 * metal::exp(-1.32 * metal::dot(head, head));
    float underFace = 1.0 - (proximity * metal::mix(0.83, 0.57, metal::smoothstep(-0.5, 0.5, depth)));
    float _e63 = u.p.inner[4].z;
    float _e68 = u.p.inner[4].z;
    float _e79 = u.p.inner[4].y;
    float _e84 = u.p.inner[4].y;
    float lyricSpace = 1.0 - ((0.81 * metal::smoothstep(_e63, _e68 + 0.13, uv_5.y)) * (1.0 - metal::smoothstep(_e79, _e84 + 0.13, uv_5.y)));
    float fibre_2 = metal::exp((-3.2 * local.y) * local.y) * (1.0 - metal::smoothstep(0.51, 1.0, metal::abs(local.x)));
    return metal::float4(((color.xyz * fibre_2) * underFace) * lyricSpace, 0.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct dotsInput {
};
struct dotsOutput {
    metal::float4 at [[position]];
    metal::float2 local [[user(loc0), center_perspective]];
    metal::float4 colour [[user(loc1), flat]];
    float extra [[user(loc2), flat]];
    metal::float2 uv [[user(loc3), center_perspective]];
};
vertex dotsOutput dots(
  uint i_1 [[vertex_id]]
, uint n [[instance_id]]
, constant Stage& u [[buffer(0)]]
) {
    Spark _e2 = spark(n, u);
    metal::float2 q_2 = (metal::float2(static_cast<float>(i_1 & 1u), static_cast<float>(i_1 >> 1u)) * 2.0) - metal::float2(1.0);
    float len = metal::length(_e2.axis);
    metal::float2 dir = (len > 0.000001) ? (_e2.axis / metal::float2(metal::max(len, 0.000001))) : metal::float2(1.0, 0.0);
    metal::float2 side = metal::float2(-(dir.y), dir.x);
    metal::float2 p_2 = (_e2.at + ((dir * q_2.x) * (len + _e2.wide))) + ((side * q_2.y) * _e2.wide);
    float _e44 = aspect(u);
    metal::float2 clip = p_2 / metal::float2(_e44, 1.0);
    float _e54 = luma(_e2.colour.xyz);
    if ((_e2.colour.w <= 0.0) && (_e54 <= 0.0)) {
        const auto _tmp = Dot {metal::float4(2.0, 2.0, 2.0, 1.0), q_2, {}, metal::float4(0.0), 0.0, {}, metal::float2(0.0)};
        return dotsOutput { _tmp.at, _tmp.local, _tmp.colour, _tmp.extra, _tmp.uv };
    }
    const auto _tmp = Dot {metal::float4(clip.x, -(clip.y), 0.0, 1.0), q_2, {}, _e2.colour, _e2.extra, {}, (clip * 0.5) + metal::float2(0.5)};
    return dotsOutput { _tmp.at, _tmp.local, _tmp.colour, _tmp.extra, _tmp.uv };
}


struct dottedInput {
    metal::float2 local [[user(loc0), center_perspective]];
    metal::float4 colour [[user(loc1), flat]];
    float extra [[user(loc2), flat]];
    metal::float2 uv [[user(loc3), center_perspective]];
};
struct dottedOutput {
    metal::float4 member_2 [[color(0)]];
};
fragment dottedOutput dotted(
  dottedInput varyings_2 [[stage_in]]
, metal::float4 at [[position]]
, constant Stage& u [[buffer(0)]]
) {
    const Dot d = { at, varyings_2.local, {}, varyings_2.colour, varyings_2.extra, {}, varyings_2.uv };
    metal::float4 _e5 = shade(d.local, d.colour, d.extra, d.uv, u);
    return dottedOutput { _e5 };
}
"""#,
            params: [("activity", 0.0), ("arch", 0.0), ("depth", 0.0), ("energy", 0.0), ("face", 1.0), ("faceH", 0.219), ("faceW", 0.246), ("faceX", 0.5), ("faceY", 0.34), ("gain", 1.0), ("headx", 0.0), ("heady", 0.0), ("lean", 0.0), ("orbitX", 0.0), ("orbitY", 0.0), ("phase", 0.0), ("pitch", 0.0), ("quietEnd", 2.0), ("quietTop", 0.662), ("shift", 0.0), ("span", 0.0), ("tint", 0.0), ("twist", 0.0)],
            passes: [], particles: 2860),
        "towers": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};
struct type_10 {
    float inner[10];
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_4 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_4 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_5 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_5, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_5 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

metal::float4 pass0_(
    metal::float2 uv_5,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> src
) {
    float _e5 = u.p.inner[0].z;
    float _e10 = u.p.inner[0].w;
    float _e15 = u.p.inner[1].x;
    float _e20 = u.p.inner[1].y;
    float _e25 = u.p.inner[1].z;
    float _e30 = u.p.inner[1].w;
    float _e35 = u.p.inner[2].x;
    float _e40 = u.p.inner[2].y;
    float _e45 = u.p.inner[2].z;
    float _e50 = u.p.inner[2].w;
    type_10 bands = type_10 {_e5, _e10, _e15, _e20, _e25, _e30, _e35, _e40, _e45, _e50};
    float _e56 = u.p.inner[4].y;
    float _e61 = u.p.inner[4].z;
    float _e66 = u.p.inner[4].w;
    float _e71 = u.p.inner[5].x;
    float _e76 = u.p.inner[5].y;
    float _e81 = u.p.inner[5].z;
    float _e86 = u.p.inner[5].w;
    float _e91 = u.p.inner[6].x;
    float _e96 = u.p.inner[6].y;
    float _e101 = u.p.inner[6].z;
    type_10 peaks = type_10 {_e56, _e61, _e66, _e71, _e76, _e81, _e86, _e91, _e96, _e101};
    float _e107 = u.p.inner[7].x;
    bool right = _e107 > 0.5;
    float side = right ? 1.0 : -1.0;
    float x_1 = side * (uv_5.x - 0.5);
    float _e121 = u.p.inner[3].y;
    float _e126 = u.p.inner[0].x;
    float floorY = _e121 + ((_e126 * 0.014) * metal::sin((x_1 - 0.25) * 11.0));
    float _e140 = u.p.inner[7].z;
    float w_2 = _e140 * 0.25;
    float _e147 = u.p.inner[6].w;
    float inner = 0.256 - (0.032 * _e147);
    float height = floorY - uv_5.y;
    float _e160 = u.p.inner[0].x;
    float arch = (0.038 * metal::sin((height * 4.2) + (0.53 * _e160))) * metal::smoothstep(0.0, 0.28, metal::abs(height));
    float _e176 = u.p.inner[7].y;
    float _e183 = u.p.inner[0].x;
    float splay = ((0.077 * _e176) + ((0.35 * _e183) * (x_1 - 0.35))) * metal::min(metal::abs(height), 0.74);
    float t_2 = (((x_1 - inner) - arch) + splay) / w_2;
    uint band = naga_f2u32(metal::clamp(metal::floor(10.0 * t_2), 0.0, 9.0));
    float _e211 = u.p.inner[0].y;
    float sideGain = 0.92 + ((side * 0.1) * _e211);
    float _e219 = u.p.inner[6].w;
    float gain = sideGain * (0.78 + (0.22 * _e219));
    float bar = metal::min(1.0, bands.inner[band]);
    float peak = peaks.inner[band];
    float _e233 = u.p.inner[3].x;
    float _e239 = u.p.inner[3].w;
    float extent = (gain * _e233) * _e239;
    float _e245 = u.p.inner[4].x;
    float _e250 = u.p.inner[3].w;
    float tall = metal::min(_e245 * _e250, extent * metal::pow(bar, 0.94));
    float _e260 = u.p.inner[4].x;
    float _e265 = u.p.inner[3].w;
    float tip = metal::min(_e260 * _e265, extent * metal::pow(peak, 0.94));
    float reflected = metal::abs(height);
    float columns = 1.0 - metal::smoothstep(0.35, 0.47, metal::abs(metal::fract(10.0 * t_2) - 0.5));
    float grille = 0.66 + (0.34 * metal::smoothstep(0.04, 0.12, metal::abs(metal::fract(reflected * 87.0) - 0.5)));
    float barLight = (metal::smoothstep(0.0, 0.008, tall - reflected) * grille) * (0.2 + (0.8 * bar));
    float peakLight = metal::exp(-(metal::pow((reflected - tip) / 0.003, 2.0))) * metal::smoothstep(0.025, 0.24, peak);
    float reflect = (height >= 0.0) ? 1.0 : (0.17 * metal::exp(10.0 * height));
    metal::float4 _e329 = u.pal.inner[14];
    metal::float4 _e334 = u.pal.inner[15];
    float _e340 = u.p.inner[7].x;
    metal::float3 hue = metal::mix(_e329.xyz, _e334.xyz, _e340);
    metal::float3 white = metal::mix(hue, metal::float3(0.92, 0.97, 1.0), 0.38);
    float n = ((t_2 >= 0.0) && (t_2 < 1.0)) ? 1.0 : 0.0;
    float rays = metal::mix(0.13, 0.96, metal::smoothstep(0.0, 0.76, bar));
    metal::float3 light = ((((n * columns) * reflect) * rays) * metal::smoothstep(0.191, 0.245, x_1)) * (((hue * barLight) * 0.81) + ((white * peakLight) * 0.73));
    metal::float3 haze = (metal::exp(-(metal::pow((x_1 - 0.422) / 0.137, 2.0)) - metal::pow((height - 0.14) / 0.52, 2.0)) * hue) * (0.023 + (0.063 * gain));
    float shaft = (((n * reflect) * metal::exp(-7.3 * metal::pow(metal::fract(10.0 * t_2) - 0.5, 2.0))) * metal::smoothstep(0.0, 0.09, tall - reflected)) * rays;
    metal::float4 _e417 = tex(src, uv_5, clampy);
    float _e428 = u.p.inner[3].z;
    return metal::float4(_e417.xyz + (((light + haze) + ((hue * shaft) * 0.075)) * _e428), 1.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct stage0_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage0_Output {
    metal::float4 member_1 [[color(0)]];
};
fragment stage0_Output stage0_(
  stage0_Input varyings_1 [[stage_in]]
, metal::float4 at [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
) {
    const Screen i_1 = { at, varyings_1.uv };
    metal::float4 _e2 = pass0_(i_1.uv, u, clampy, src);
    return stage0_Output { _e2 };
}
"""#,
            params: [("arc", 0.0), ("balance", 0.0), ("band0", 0.0), ("band1", 0.0), ("band2", 0.0), ("band3", 0.0), ("band4", 0.0), ("band5", 0.0), ("band6", 0.0), ("band7", 0.0), ("band8", 0.0), ("band9", 0.0), ("barHeight", 0.48), ("baseline", 0.661), ("gain", 1.0), ("grow", 1.0), ("maxReach", 0.351), ("peak0", 0.0), ("peak1", 0.0), ("peak2", 0.0), ("peak3", 0.0), ("peak4", 0.0), ("peak5", 0.0), ("peak6", 0.0), ("peak7", 0.0), ("peak8", 0.0), ("peak9", 0.0), ("rise", 0.0), ("side", 0.0), ("stagger", 0.0), ("width", 0.0)],
            passes: [Pass(out: nil, scale: 1.0, inputs: [])], particles: 0),
        "cast": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_4 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_4 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_5 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_5, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_5 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

metal::float4 pass0_(
    metal::float2 uv_5,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> src,
    metal::texture2d<float, metal::access::sample> face
) {
    metal::float4 _e2 = tex(face, uv_5, clampy);
    metal::float3 _e14 = linear(metal::clamp(_e2.xyz / metal::float3(metal::max(_e2.w, 0.001)), metal::float3(0.0), metal::float3(1.0)));
    metal::float4 _e16 = tex(src, uv_5, clampy);
    float _e28 = u.p.inner[0].x;
    return metal::float4((_e16.xyz * (1.0 - _e2.w)) + ((_e2.w * _e14) * _e28), 1.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct stage0_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage0_Output {
    metal::float4 member_1 [[color(0)]];
};
fragment stage0_Output stage0_(
  stage0_Input varyings_1 [[stage_in]]
, metal::float4 at [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
, metal::texture2d<float, metal::access::sample> face [[texture(5)]]
) {
    const Screen i_1 = { at, varyings_1.uv };
    metal::float4 _e2 = pass0_(i_1.uv, u, clampy, src, face);
    return stage0_Output { _e2 };
}
"""#,
            params: [("light", 1.0)],
            passes: [Pass(out: nil, scale: 1.0, inputs: [])], particles: 0),
        "illustration": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_4 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_4 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_5 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_5, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_5 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

metal::float2 displacement(
    metal::float2 uv_5,
    metal::float2 pivot,
    float bob,
    float lean,
    float zoom,
    float elastic,
    constant Stage& u
) {
    float _e6 = aspect(u);
    metal::float2 ratio = metal::float2(_e6, 1.0);
    metal::float2 p_1 = (uv_5 - pivot) * ratio;
    metal::float2 _e12 = turn(p_1, -(lean));
    metal::float2 transformed = _e12 / metal::float2(1.0 + zoom);
    metal::float2 bend = (elastic * p_1.y) * metal::float2(0.19 * metal::sin(8.0 * p_1.y), 0.16 * metal::sin(p_1.x * 7.0));
    return (((transformed - p_1) + bend) / ratio) - metal::float2(0.0, bob);
}

metal::float4 pass0_(
    metal::float2 uv_6,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> art,
    metal::texture2d<float, metal::access::sample> plate
) {
    metal::float4 _e2 = tex(plate, uv_6, clampy);
    float _e7 = u.p.inner[1].z;
    float _e12 = u.p.inner[2].x;
    float _e18 = u.p.inner[0].x;
    float _e23 = u.p.inner[1].x;
    float _e28 = u.p.inner[2].z;
    float _e33 = u.p.inner[0].z;
    metal::float2 _e34 = displacement(uv_6, metal::float2(_e7, _e12), _e18, _e23, _e28, _e33, u);
    float _e39 = u.p.inner[1].w;
    float _e44 = u.p.inner[2].y;
    float _e50 = u.p.inner[0].y;
    float _e55 = u.p.inner[1].y;
    float _e60 = u.p.inner[2].w;
    float _e65 = u.p.inner[0].w;
    metal::float2 _e66 = displacement(uv_6, metal::float2(_e39, _e44), _e50, _e55, _e60, _e65, u);
    metal::float2 shifted = (uv_6 + (_e2.x * _e34)) + (_e2.y * _e66);
    metal::float4 _e74 = tex(art, shifted, clampy);
    metal::float3 _e76 = linear(_e74.xyz);
    return metal::float4(_e76, 1.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_2 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_2.x * 2.0) - 1.0, 1.0 - (p_2.y * 2.0), 0.0, 1.0), p_2};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct stage0_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage0_Output {
    metal::float4 member_1 [[color(0)]];
};
fragment stage0_Output stage0_(
  stage0_Input varyings_1 [[stage_in]]
, metal::float4 at [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> art [[texture(1)]]
, metal::texture2d<float, metal::access::sample> plate [[texture(2)]]
) {
    const Screen i_1 = { at, varyings_1.uv };
    metal::float4 _e2 = pass0_(i_1.uv, u, clampy, art, plate);
    return stage0_Output { _e2 };
}
"""#,
            params: [("bounce0", 0.0), ("bounce1", 0.0), ("elastic0", 0.0), ("elastic1", 0.0), ("lean0", 0.0), ("lean1", 0.0), ("x0", 0.0), ("x1", 0.0), ("y0", 0.0), ("y1", 0.0), ("zoom0", 0.0), ("zoom1", 0.0)],
            passes: [Pass(out: nil, scale: 1.0, inputs: [])], particles: 0),
        "window": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_4 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_4 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_5 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_5, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_5 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

metal::float3 layer_normal(
    metal::float3 base,
    metal::float3 source,
    float coverage
) {
    return metal::mix(base, source, metal::clamp(coverage, 0.0, 1.0));
}

metal::float3 layer_add(
    metal::float3 base_1,
    metal::float3 emission,
    float gain
) {
    return base_1 + (metal::max(emission, metal::float3(0.0)) * metal::max(gain, 0.0));
}

metal::float3 layer_screen(
    metal::float3 base_2,
    metal::float3 light,
    float gain_1
) {
    return base_2 + (metal::max(metal::float3(1.0) - base_2, metal::float3(0.0)) * (metal::float3(1.0) - metal::exp(-(metal::max(light * gain_1, metal::float3(0.0))))));
}

metal::float3 layer_multiply(
    metal::float3 base_3,
    metal::float3 transmission,
    float amount
) {
    return metal::mix(base_3, base_3 * metal::clamp(transmission, metal::float3(0.0), metal::float3(1.0)), metal::clamp(amount, 0.0, 1.0));
}

metal::float3 layer_overlay(
    metal::float3 base_4,
    metal::float3 source_1,
    float amount_1
) {
    metal::float3 b_1 = metal::clamp(base_4, metal::float3(0.0), metal::float3(1.0));
    metal::float3 f_2 = metal::clamp(source_1, metal::float3(0.0), metal::float3(1.0));
    metal::float3 value = metal::select((2.0 * b_1) * f_2, metal::float3(1.0) - ((2.0 * (metal::float3(1.0) - b_1)) * (metal::float3(1.0) - f_2)), b_1 > metal::float3(0.5));
    return base_4 + ((value - b_1) * metal::clamp(amount_1, 0.0, 1.0));
}

metal::float3 layer_soft_light(
    metal::float3 base_5,
    metal::float3 source_2,
    float amount_2
) {
    metal::float3 b_2 = metal::clamp(base_5, metal::float3(0.0), metal::float3(1.0));
    metal::float3 f_3 = metal::clamp(source_2, metal::float3(0.0), metal::float3(1.0));
    metal::float3 lift = metal::select(((((16.0 * b_2) - metal::float3(12.0)) * b_2) + metal::float3(4.0)) * b_2, metal::sqrt(b_2), b_2 > metal::float3(0.25));
    metal::float3 value_1 = metal::select(b_2 - (((metal::float3(1.0) - (2.0 * f_3)) * b_2) * (metal::float3(1.0) - b_2)), b_2 + (((2.0 * f_3) - metal::float3(1.0)) * (lift - b_2)), f_3 > metal::float3(0.5));
    return base_5 + ((value_1 - b_2) * metal::clamp(amount_2, 0.0, 1.0));
}

metal::float3 layer_color(
    metal::float3 base_6,
    metal::float3 tint,
    float amount_3
) {
    float _e3 = luma(tint);
    metal::float3 ratio = tint / metal::float3(metal::max(_e3, 0.01));
    float _e8 = luma(base_6);
    metal::float3 chroma = _e8 * (ratio - metal::float3(1.0));
    float strength = metal::min(metal::clamp(amount_3, 0.0, 1.0), metal::min(base_6.x / metal::max(-(chroma.x), 0.0001), metal::min(base_6.y / metal::max(-(chroma.y), 0.0001), base_6.z / metal::max(-(chroma.z), 0.0001))));
    return base_6 + (chroma * strength);
}

float pool(
    metal::float2 uv_5,
    metal::float2 at,
    metal::float2 width
) {
    metal::float2 q_2 = (uv_5 - at) / width;
    return metal::exp(-(metal::dot(q_2, q_2)));
}

metal::float4 pass0_(
    metal::float2 uv_6,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> src,
    metal::texture2d<float, metal::access::sample> art,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float3 c0_ = {};
    metal::float4 _e2 = tex(src, uv_6, clampy);
    metal::float3 base_7 = _e2.xyz;
    float _e8 = u.p.inner[4].x;
    float _e13 = u.p.inner[4].z;
    metal::float2 keyAt = metal::float2(_e8, _e13);
    float _e19 = u.p.inner[4].y;
    float _e24 = u.p.inner[4].w;
    metal::float2 fillAt = metal::float2(_e19, _e24);
    metal::float4 _e29 = u.pal.inner[16];
    metal::float3 amber = _e29.xyz;
    metal::float4 _e32 = tex(matte, uv_6, clampy);
    float surface = _e32.z;
    float _e38 = u.p.inner[2].x;
    float _e43 = u.p.inner[2].z;
    float _e48 = u.p.inner[2].y;
    float _e50 = pool(uv_6, keyAt, metal::float2(_e43, _e48));
    float cabin = _e38 * _e50;
    float _e56 = u.p.inner[0].z;
    float _e63 = u.p.inner[1].x;
    float _e68 = u.p.inner[0].w;
    float _e70 = pool(uv_6, fillAt, metal::float2(_e63, _e68));
    float lantern = (_e56 * 0.77) * _e70;
    float _e76 = u.p.inner[2].x;
    float _e84 = pool(uv_6, keyAt + metal::float2(0.065, 0.13), metal::float2(0.29, 0.5));
    float wash = _e76 * _e84;
    metal::float2 offset = metal::normalize((keyAt - uv_6) + metal::float2(0.0001)) * 0.012;
    metal::float4 _e95 = tex(matte, uv_6 + offset, clampy);
    float near = _e95.z;
    float depthSlope = metal::clamp((near - surface) * 2.0, -0.3, 0.3);
    metal::float4 _e105 = tex(art, uv_6 + offset, clampy);
    metal::float3 _e107 = linear(_e105.xyz);
    float _e108 = luma(_e107);
    float _e109 = luma(base_7);
    float relief = metal::clamp((_e108 - _e109) * 0.3, -0.1, 0.1);
    float _e127 = u.p.inner[3].y;
    float reflected = (((0.58 + ((depthSlope * surface) * 0.38)) + relief) * wash) * _e127;
    float _e137 = u.p.inner[2].w;
    float _e142 = u.p.inner[0].y;
    metal::float3 _e146 = layer_multiply(base_7, metal::float3(0.68, 0.72, 0.82), _e137 + (0.52 * _e142));
    metal::float4 _e150 = u.pal.inner[17];
    metal::float3 _e154 = layer_soft_light(_e146, _e150.xyz, metal::min(0.68, reflected));
    float _e159 = u.p.inner[3].y;
    metal::float3 spill = amber * (((lantern * _e159) * 0.83) + (reflected * 0.49));
    metal::float3 _e168 = layer_screen(_e154, spill, 0.86);
    c0_ = _e168;
    metal::float3 _e170 = c0_;
    float _e176 = u.p.inner[3].y;
    metal::float3 _e181 = layer_screen(_e170, ((amber * cabin) * _e176) * 0.83, 0.86);
    metal::float3 _e182 = c0_;
    metal::float3 windowLight = _e181 - _e182;
    metal::float3 _e184 = c0_;
    float _e189 = u.p.inner[3].w;
    metal::float3 exposed = _e184 + (windowLight * _e189);
    float shoulder = metal::smoothstep(0.68, 0.99, metal::max(exposed.x, metal::max(exposed.y, exposed.z)));
    float _e204 = u.p.inner[3].w;
    float _e210 = u.p.inner[3].z;
    metal::float3 _e214 = c0_;
    c0_ = _e214 + ((windowLight * _e204) * metal::mix(1.0, _e210, shoulder));
    metal::float3 _e216 = c0_;
    metal::float3 _e222 = layer_color(_e216, amber, 0.11 * metal::clamp(reflected, 0.0, 1.0));
    c0_ = _e222;
    float _e227 = u.p.inner[1].z;
    float _e232 = u.p.inner[0].x;
    float _e243 = u.p.inner[1].w;
    float _e248 = u.p.inner[3].x;
    float _e253 = u.p.inner[0].x;
    metal::float2 flare = metal::float2(_e227 + (0.014 * metal::sin(7.0 * _e232)), _e243 - (_e248 * _e253));
    float _e260 = pool(uv_6, flare, metal::float2(0.004, 0.009));
    float spark = _e260 * 3.8;
    float _e270 = pool(uv_6, flare + metal::float2(0.0, 0.05), metal::float2(0.004, 0.066));
    float tail = _e270 * metal::smoothstep(0.0, 0.014, uv_6.y - flare.y);
    float _e282 = u.p.inner[1].y;
    metal::float4 _e290 = u.pal.inner[22];
    float _e293 = subject(uv_6, clampy, matte);
    metal::float3 distant = ((_e282 * (spark + (0.72 * tail))) * _e290.xyz) * (1.0 - _e293);
    metal::float3 _e297 = c0_;
    metal::float3 _e299 = layer_add(_e297, distant, 1.0);
    return metal::float4(_e299, 1.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct stage0_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage0_Output {
    metal::float4 member_1 [[color(0)]];
};
fragment stage0_Output stage0_(
  stage0_Input varyings_1 [[stage_in]]
, metal::float4 at_1 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
, metal::texture2d<float, metal::access::sample> art [[texture(1)]]
, metal::texture2d<float, metal::access::sample> matte [[texture(3)]]
) {
    const Screen i_1 = { at_1, varyings_1.uv };
    metal::float4 _e2 = pass0_(i_1.uv, u, clampy, src, art, matte);
    return stage0_Output { _e2 };
}
"""#,
            params: [("climb", 0.0), ("dim", 0.0), ("fillGain", 1.0), ("fillH", 0.102), ("fillW", 0.053), ("fuse", 0.0), ("fx", 0.0), ("fy", 0.0), ("keyGain", 1.0), ("keyH", 0.173), ("keyW", 0.078), ("night", 0.4), ("span", 0.0), ("warm", 0.0), ("windowBloom", 0.51), ("windowEmission", 0.63), ("x0", 0.0), ("x1", 0.0), ("y0", 0.0), ("y1", 0.0)],
            passes: [Pass(out: nil, scale: 1.0, inputs: [])], particles: 0),
        "fountains": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};
struct Spark {
    metal::float2 at;
    metal::float2 axis;
    float wide;
    char _pad3[12];
    metal::float4 colour;
    float extra;
    char _pad5[12];
};
struct Dot {
    metal::float4 at;
    metal::float2 local;
    char _pad2[8];
    metal::float4 colour;
    float extra;
    char _pad4[4];
    metal::float2 uv;
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_4 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_4 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_5 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_5, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_5 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

uint naga_div(uint lhs, uint rhs) {
    return lhs / metal::select(rhs, 1u, rhs == 0u);
}

Spark spark(
    uint n_1,
    constant Stage& u
) {
    metal::float4 e = u.ev.inner[naga_div(n_1, 896u)];
    uint j = naga_mod(n_1, 896u);
    float f_2 = static_cast<float>(naga_mod(j, 14u)) / 14.0;
    float _e16 = u.time;
    float age = (_e16 - e.x) - (0.32 * f_2);
    if ((age < 0.0) || (age > 1.8)) {
        return Spark {metal::float2(3.0), metal::float2(0.0), 0.0, {}, metal::float4(0.0), 0.0};
    }
    bool right = e.z > 0.5;
    float _e43 = u.p.inner[0].z;
    float _e48 = u.p.inner[0].y;
    float _e54 = u.p.inner[0].w;
    float _e59 = u.p.inner[0].y;
    metal::float2 _e62 = centred(right ? metal::float2(_e54, _e59) : metal::float2(_e43, _e48), u);
    metal::float2 _e69 = rnd2_(naga_div(j, 14u), naga_f2u32(111.0 * e.w));
    float theta = (_e69.x - 0.5) * 2.53;
    float speed = (0.48 + (_e69.y * 0.69)) * e.y;
    metal::float2 vel = metal::float2(metal::sin(theta), -(metal::cos(theta))) * speed;
    float drag = 1.0 - metal::exp(-1.32 * age);
    metal::float2 at = (_e62 + ((vel * drag) / metal::float2(1.32))) + metal::float2(0.031 * age, (0.29 * age) * age);
    metal::float2 tangent = (vel * (1.0 - drag)) + metal::float2(0.031, 0.58 * age);
    metal::float4 _e115 = u.pal.inner[20];
    metal::float4 _e120 = u.pal.inner[21];
    metal::float4 _e126 = u.pal.inner[5];
    metal::float3 rgb = metal::mix(right ? _e120.xyz : _e115.xyz, _e126.xyz, _e69.y * _e69.y);
    float _e136 = u.p.inner[0].x;
    float power = ((_e136 * (1.0 - f_2)) * (1.0 - metal::smoothstep(0.42, 1.52, age))) * metal::smoothstep(0.0, 0.14, age);
    return Spark {at, tangent * 0.015, 0.005, {}, metal::float4(rgb * power, 0.0), 0.0};
}

metal::float4 shade(
    metal::float2 l,
    metal::float4 c0_,
    float d_1,
    metal::float2 uv_5,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    float _e10 = subject(uv_5, clampy, matte);
    return metal::float4((c0_.xyz * metal::exp(-2.6 * metal::dot(l, l))) * (1.0 - _e10), 0.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct dotsInput {
};
struct dotsOutput {
    metal::float4 at [[position]];
    metal::float2 local [[user(loc0), center_perspective]];
    metal::float4 colour [[user(loc1), flat]];
    float extra [[user(loc2), flat]];
    metal::float2 uv [[user(loc3), center_perspective]];
};
vertex dotsOutput dots(
  uint i_1 [[vertex_id]]
, uint n [[instance_id]]
, constant Stage& u [[buffer(0)]]
) {
    Spark _e2 = spark(n, u);
    metal::float2 q_2 = (metal::float2(static_cast<float>(i_1 & 1u), static_cast<float>(i_1 >> 1u)) * 2.0) - metal::float2(1.0);
    float len = metal::length(_e2.axis);
    metal::float2 dir = (len > 0.000001) ? (_e2.axis / metal::float2(metal::max(len, 0.000001))) : metal::float2(1.0, 0.0);
    metal::float2 side = metal::float2(-(dir.y), dir.x);
    metal::float2 p_2 = (_e2.at + ((dir * q_2.x) * (len + _e2.wide))) + ((side * q_2.y) * _e2.wide);
    float _e44 = aspect(u);
    metal::float2 clip = p_2 / metal::float2(_e44, 1.0);
    float _e54 = luma(_e2.colour.xyz);
    if ((_e2.colour.w <= 0.0) && (_e54 <= 0.0)) {
        const auto _tmp = Dot {metal::float4(2.0, 2.0, 2.0, 1.0), q_2, {}, metal::float4(0.0), 0.0, {}, metal::float2(0.0)};
        return dotsOutput { _tmp.at, _tmp.local, _tmp.colour, _tmp.extra, _tmp.uv };
    }
    const auto _tmp = Dot {metal::float4(clip.x, -(clip.y), 0.0, 1.0), q_2, {}, _e2.colour, _e2.extra, {}, (clip * 0.5) + metal::float2(0.5)};
    return dotsOutput { _tmp.at, _tmp.local, _tmp.colour, _tmp.extra, _tmp.uv };
}


struct dottedInput {
    metal::float2 local [[user(loc0), center_perspective]];
    metal::float4 colour [[user(loc1), flat]];
    float extra [[user(loc2), flat]];
    metal::float2 uv [[user(loc3), center_perspective]];
};
struct dottedOutput {
    metal::float4 member_2 [[color(0)]];
};
fragment dottedOutput dotted(
  dottedInput varyings_2 [[stage_in]]
, metal::float4 at_1 [[position]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> matte [[texture(3)]]
) {
    const Dot d = { at_1, varyings_2.local, {}, varyings_2.colour, varyings_2.extra, {}, varyings_2.uv };
    metal::float4 _e5 = shade(d.local, d.colour, d.extra, d.uv, clampy, matte);
    return dottedOutput { _e5 };
}
"""#,
            params: [("gain", 0.0), ("height", 0.0), ("x0", 0.0), ("x1", 0.0)],
            passes: [], particles: 2688),
        "motes": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};
struct Spark {
    metal::float2 at;
    metal::float2 axis;
    float wide;
    char _pad3[12];
    metal::float4 colour;
    float extra;
    char _pad5[12];
};
struct Dot {
    metal::float4 at;
    metal::float2 local;
    char _pad2[8];
    metal::float4 colour;
    float extra;
    char _pad4[4];
    metal::float2 uv;
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_4 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_4 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x_1 = metal::fract(t_1) * 5.0;
    uint i_5 = naga_f2u32(x_1);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x_1));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_5, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_5 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

Spark spark(
    uint n_1,
    constant Stage& u,
    metal::texture2d<float, metal::access::sample> noise
) {
    float y = {};
    float x = {};
    float i_6 = static_cast<float>(n_1);
    float _e5 = u.seed;
    uint who = n_1 + (7919u * naga_f2u32(_e5));
    metal::float2 _e10 = rnd2_(who, 0u);
    float _e12 = rnd(who, 2u);
    float _e14 = rnd(who, 3u);
    float _e19 = u.p.inner[1].y;
    if (_e14 > _e19) {
        return Spark {metal::float2(9.0), metal::float2(0.0), 0.0, {}, metal::float4(0.0), 0.0};
    }
    float near_1 = metal::mix(0.25, 1.0, _e12 * _e12);
    float _e39 = u.p.inner[0].w;
    y = metal::fract(_e10.y + (_e39 * (0.05 + (0.12 * near_1))));
    float _e53 = u.p.inner[2].y;
    x = metal::fract(_e10.x + (_e53 * (0.02 + (0.05 * near_1))));
    float _e69 = u.p.inner[0].w;
    float _e80 = u.p.inner[2].y;
    metal::float4 _e85 = wave4_(metal::float2((_e10.x * 7.0) + (_e69 * 0.013), (_e10.y * 5.0) + (_e80 * 0.01)), noise);
    metal::float2 sway = (_e85.xy * 2.0) - metal::float2(1.0);
    float _e92 = x;
    float _e97 = aspect(u);
    float _e99 = y;
    float _e109 = u.p.inner[1].w;
    metal::float2 at = metal::float2(((_e92 * 2.3) - 1.15) * _e97, (_e99 * 2.3) - 1.15) + (((sway * _e109) * 0.22) * near_1);
    float _e119 = u.p.inner[1].z;
    float wide = _e119 * metal::mix(0.003, 0.011, near_1 * near_1);
    float _e132 = u.p.inner[1].z;
    float big = (static_cast<float>(_e12 > 0.965) * _e132) * 0.02;
    float _e144 = u.p.inner[0].z;
    metal::float3 _e149 = palette(_e144 + (_e10.x * 0.3), u);
    float _e154 = u.p.inner[2].x;
    metal::float3 c0_1 = metal::mix(metal::float3(0.9, 0.95, 1.0), _e149, _e154);
    float _e160 = u.p.inner[1].x;
    float _e167 = u.p.inner[0].w;
    float wink = 1.0 + (_e160 * metal::pow(0.5 + (0.5 * metal::sin((i_6 * 12.9) + (_e167 * 9.0))), 8.0));
    float _e188 = u.p.inner[0].x;
    return Spark {at, metal::float2(0.0), wide + big, {}, metal::float4((((c0_1 * _e188) * metal::mix(0.3, 0.95, near_1)) * wink) * ((big > 0.0) ? 0.16 : 1.0), 0.0), near_1 + big};
}

metal::float4 shade(
    metal::float2 l,
    metal::float4 c0_,
    float near,
    metal::float2 uv_5,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    float d_1 = metal::dot(l, l);
    float soft = metal::exp(-(d_1) * 3.2) * metal::step(d_1, 1.0);
    float _e16 = u.p.inner[0].y;
    float _e17 = subject(uv_5, clampy, matte);
    float hide = (near < 0.6) ? (1.0 - (_e16 * _e17)) : 1.0;
    float _e28 = protect(uv_5, clampy, matte);
    return metal::float4(((c0_.xyz * soft) * hide) * (1.0 - (0.6 * _e28)), 0.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct dotsInput {
};
struct dotsOutput {
    metal::float4 at [[position]];
    metal::float2 local [[user(loc0), center_perspective]];
    metal::float4 colour [[user(loc1), flat]];
    float extra [[user(loc2), flat]];
    metal::float2 uv [[user(loc3), center_perspective]];
};
vertex dotsOutput dots(
  uint i_1 [[vertex_id]]
, uint n [[instance_id]]
, constant Stage& u [[buffer(0)]]
, metal::texture2d<float, metal::access::sample> noise [[texture(4)]]
) {
    Spark _e2 = spark(n, u, noise);
    metal::float2 q_2 = (metal::float2(static_cast<float>(i_1 & 1u), static_cast<float>(i_1 >> 1u)) * 2.0) - metal::float2(1.0);
    float len = metal::length(_e2.axis);
    metal::float2 dir = (len > 0.000001) ? (_e2.axis / metal::float2(metal::max(len, 0.000001))) : metal::float2(1.0, 0.0);
    metal::float2 side = metal::float2(-(dir.y), dir.x);
    metal::float2 p_2 = (_e2.at + ((dir * q_2.x) * (len + _e2.wide))) + ((side * q_2.y) * _e2.wide);
    float _e44 = aspect(u);
    metal::float2 clip = p_2 / metal::float2(_e44, 1.0);
    float _e54 = luma(_e2.colour.xyz);
    if ((_e2.colour.w <= 0.0) && (_e54 <= 0.0)) {
        const auto _tmp = Dot {metal::float4(2.0, 2.0, 2.0, 1.0), q_2, {}, metal::float4(0.0), 0.0, {}, metal::float2(0.0)};
        return dotsOutput { _tmp.at, _tmp.local, _tmp.colour, _tmp.extra, _tmp.uv };
    }
    const auto _tmp = Dot {metal::float4(clip.x, -(clip.y), 0.0, 1.0), q_2, {}, _e2.colour, _e2.extra, {}, (clip * 0.5) + metal::float2(0.5)};
    return dotsOutput { _tmp.at, _tmp.local, _tmp.colour, _tmp.extra, _tmp.uv };
}


struct dottedInput {
    metal::float2 local [[user(loc0), center_perspective]];
    metal::float4 colour [[user(loc1), flat]];
    float extra [[user(loc2), flat]];
    metal::float2 uv [[user(loc3), center_perspective]];
};
struct dottedOutput {
    metal::float4 member_2 [[color(0)]];
};
fragment dottedOutput dotted(
  dottedInput varyings_2 [[stage_in]]
, metal::float4 at_1 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> matte [[texture(3)]]
) {
    const Dot d = { at_1, varyings_2.local, {}, varyings_2.colour, varyings_2.extra, {}, varyings_2.uv };
    metal::float4 _e5 = shade(d.local, d.colour, d.extra, d.uv, u, clampy, matte);
    return dottedOutput { _e5 };
}
"""#,
            params: [("amount", 0.6), ("behind", 1.0), ("colour", 0.0), ("fall", 0.0), ("glint", 0.0), ("share", 0.6), ("size", 1.0), ("swirl", 0.5), ("tint", 0.15), ("wind", 0.0)],
            passes: [], particles: 900),
        "atmosphere": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_5 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_5 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_5) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_5) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_5) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_6 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_6, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_6 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

metal::float3 layer_normal(
    metal::float3 base,
    metal::float3 source,
    float coverage
) {
    return metal::mix(base, source, metal::clamp(coverage, 0.0, 1.0));
}

metal::float3 layer_add(
    metal::float3 base_1,
    metal::float3 emission,
    float gain
) {
    return base_1 + (metal::max(emission, metal::float3(0.0)) * metal::max(gain, 0.0));
}

metal::float3 layer_screen(
    metal::float3 base_2,
    metal::float3 light,
    float gain_1
) {
    return base_2 + (metal::max(metal::float3(1.0) - base_2, metal::float3(0.0)) * (metal::float3(1.0) - metal::exp(-(metal::max(light * gain_1, metal::float3(0.0))))));
}

metal::float3 layer_multiply(
    metal::float3 base_3,
    metal::float3 transmission,
    float amount
) {
    return metal::mix(base_3, base_3 * metal::clamp(transmission, metal::float3(0.0), metal::float3(1.0)), metal::clamp(amount, 0.0, 1.0));
}

metal::float3 layer_overlay(
    metal::float3 base_4,
    metal::float3 source_1,
    float amount_1
) {
    metal::float3 b_1 = metal::clamp(base_4, metal::float3(0.0), metal::float3(1.0));
    metal::float3 f_2 = metal::clamp(source_1, metal::float3(0.0), metal::float3(1.0));
    metal::float3 value = metal::select((2.0 * b_1) * f_2, metal::float3(1.0) - ((2.0 * (metal::float3(1.0) - b_1)) * (metal::float3(1.0) - f_2)), b_1 > metal::float3(0.5));
    return base_4 + ((value - b_1) * metal::clamp(amount_1, 0.0, 1.0));
}

metal::float3 layer_soft_light(
    metal::float3 base_5,
    metal::float3 source_2,
    float amount_2
) {
    metal::float3 b_2 = metal::clamp(base_5, metal::float3(0.0), metal::float3(1.0));
    metal::float3 f_3 = metal::clamp(source_2, metal::float3(0.0), metal::float3(1.0));
    metal::float3 lift = metal::select(((((16.0 * b_2) - metal::float3(12.0)) * b_2) + metal::float3(4.0)) * b_2, metal::sqrt(b_2), b_2 > metal::float3(0.25));
    metal::float3 value_1 = metal::select(b_2 - (((metal::float3(1.0) - (2.0 * f_3)) * b_2) * (metal::float3(1.0) - b_2)), b_2 + (((2.0 * f_3) - metal::float3(1.0)) * (lift - b_2)), f_3 > metal::float3(0.5));
    return base_5 + ((value_1 - b_2) * metal::clamp(amount_2, 0.0, 1.0));
}

metal::float3 layer_color(
    metal::float3 base_6,
    metal::float3 tint,
    float amount_3
) {
    float _e3 = luma(tint);
    metal::float3 ratio = tint / metal::float3(metal::max(_e3, 0.01));
    float _e8 = luma(base_6);
    metal::float3 chroma = _e8 * (ratio - metal::float3(1.0));
    float strength = metal::min(metal::clamp(amount_3, 0.0, 1.0), metal::min(base_6.x / metal::max(-(chroma.x), 0.0001), metal::min(base_6.y / metal::max(-(chroma.y), 0.0001), base_6.z / metal::max(-(chroma.z), 0.0001))));
    return base_6 + (chroma * strength);
}

float pool(
    metal::float2 uv_5,
    metal::float2 at,
    metal::float2 width
) {
    metal::float2 q_2 = (uv_5 - at) / width;
    return metal::exp(-(metal::dot(q_2, q_2)));
}

metal::float4 pass0_(
    metal::float2 uv_6,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> src,
    metal::texture2d<float, metal::access::sample> plate,
    metal::texture2d<float, metal::access::sample> matte,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float3 light_1 = {};
    metal::float3 glare = metal::float3(0.0);
    uint i_4 = 0u;
    metal::float4 _e2 = tex(src, uv_6, clampy);
    metal::float3 base_7 = _e2.xyz;
    metal::float4 _e7 = u.pal.inner[18];
    metal::float3 ice = _e7.xyz;
    metal::float4 _e10 = tex(matte, uv_6, clampy);
    float depth = _e10.z;
    metal::float4 _e17 = tex(plate, uv_6, clampy);
    float allowance = (1.0 - (0.17 * depth)) * (0.76 + (0.24 * _e17.z));
    float _e28 = u.p.inner[0].z;
    float _e40 = pool(uv_6, metal::float2(0.75, 0.35), metal::float2(0.44, 0.55));
    float _e46 = u.p.inner[0].x;
    light_1 = ((ice * (0.028 + (0.047 * _e28))) * _e40) * _e46;
    uint2 loop_bound = uint2(4294967295u);
    bool loop_init = true;
    while(true) {
        if (metal::all(loop_bound == uint2(0u))) { break; }
        loop_bound -= uint2(loop_bound.y == 0u, 1u);
        if (!loop_init) {
            uint _e155 = i_4;
            i_4 = _e155 + 1u;
        }
        loop_init = false;
        uint _e54 = i_4;
        if (_e54 < 4u) {
        } else {
            break;
        }
        {
            uint _e59 = i_4;
            metal::float4 e = u.ev.inner[_e59];
            float _e64 = u.time;
            float age = _e64 - e.x;
            float _e71 = u.p.inner[2].y;
            float _e76 = u.p.inner[2].z;
            float x_1 = (e.z > 0.5) ? _e76 : _e71;
            float _e85 = u.p.inner[2].w;
            metal::float2 source_3 = metal::float2(x_1, _e85 - 0.08);
            float timing = metal::smoothstep(0.015, 0.2, age) * metal::exp(-(metal::max(age - 0.14, 0.0)) * 2.35);
            float _e109 = u.p.inner[0].w;
            float pulse = (metal::min(e.y, 1.0) * timing) * _e109;
            metal::float4 _e114 = u.pal.inner[19];
            metal::float3 hue = (e.z > 0.5) ? ice : _e114.xyz;
            float _e124 = pool(uv_6, source_3, metal::float2(0.29, 0.47));
            float _e130 = pool(uv_6, source_3, metal::float2(0.62, 0.85));
            metal::float3 _e135 = light_1;
            light_1 = _e135 + ((hue * pulse) * ((0.3 * _e124) + (0.103 * _e130)));
            float _e140 = pool(uv_6, source_3, metal::float2(0.07, 0.17));
            float core = 0.06 * _e140;
            float _e146 = pool(uv_6, source_3, metal::float2(0.27, 0.064));
            float streak = 0.035 * _e146;
            metal::float3 _e152 = glare;
            glare = _e152 + ((hue * pulse) * (core + streak));
        }
    }
    float _e161 = u.p.inner[1].y;
    float _e166 = u.p.inner[1].z;
    float _e171 = u.p.inner[3].x;
    float _e176 = u.p.inner[0].y;
    metal::float2 ascend = metal::float2(_e161, _e166 - (_e171 * _e176));
    metal::float4 _e183 = u.pal.inner[23];
    float _e191 = u.p.inner[1].x;
    float _e196 = pool(uv_6, ascend, metal::float2(0.16, 0.27));
    metal::float3 _e198 = light_1;
    light_1 = _e198 + (((_e183.xyz * 0.14) * _e191) * _e196);
    metal::float3 _e200 = light_1;
    metal::float3 _e201 = light_1;
    metal::float3 spill = _e200 / (metal::float3(1.0) + (1.8 * _e201));
    metal::float3 _e210 = layer_screen(base_7, spill * allowance, 0.78);
    float _e217 = u.time;
    float _e224 = u.p.inner[2].x;
    metal::float4 _e229 = wave4_((uv_6 * metal::float2(0.21, 0.17)) + metal::float2((-0.009 * _e217) * _e224, 0.0), noise);
    float grain = _e229.y;
    float _e237 = pool(uv_6, metal::float2(0.56, 0.64), metal::float2(0.72, 0.31));
    float _e242 = u.p.inner[1].w;
    float fog = (_e242 * _e237) * (0.29 + (0.71 * grain));
    metal::float3 _e253 = light_1;
    metal::float3 scatter = metal::float3(0.16, 0.2, 0.33) + (_e253 * 0.33);
    metal::float3 _e262 = layer_normal(_e210, scatter + (0.36 * _e210), fog * 0.145);
    metal::float3 _e263 = glare;
    metal::float3 _e266 = layer_add(_e262, _e263 * allowance, 0.63);
    return metal::float4(_e266, 1.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct stage0_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage0_Output {
    metal::float4 member_1 [[color(0)]];
};
fragment stage0_Output stage0_(
  stage0_Input varyings_1 [[stage_in]]
, metal::float4 at_1 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
, metal::texture2d<float, metal::access::sample> plate [[texture(2)]]
, metal::texture2d<float, metal::access::sample> matte [[texture(3)]]
, metal::texture2d<float, metal::access::sample> noise [[texture(4)]]
) {
    const Screen i_1 = { at_1, varyings_1.uv };
    metal::float4 _e2 = pass0_(i_1.uv, u, clampy, src, plate, matte, noise);
    return stage0_Output { _e2 };
}
"""#,
            params: [("ambient", 1.0), ("climb", 0.0), ("cool", 0.0), ("flash", 1.0), ("fuse", 0.0), ("fx", 0.0), ("fy", 0.0), ("mist", 0.0), ("motion", 1.0), ("sky0", 0.0), ("sky1", 0.0), ("skyY", 0.0), ("span", 0.0)],
            passes: [Pass(out: nil, scale: 1.0, inputs: [])], particles: 0),
        "bloom": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_11,
    uint k
) {
    uint _e2 = pcg(i_11);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_12,
    uint k_1
) {
    float _e2 = rnd(i_12, k_1);
    float _e5 = rnd(i_12, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_16 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_16 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_16) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_16) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_16) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_17 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_17, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_17 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

metal::float3 bright(
    metal::float3 v_4,
    constant Stage& u
) {
    float m = metal::max(v_4.x, metal::max(v_4.y, v_4.z));
    float _e10 = u.p.inner[0].w;
    float _e16 = u.p.inner[0].y;
    float _e22 = u.p.inner[0].y;
    float soft = metal::clamp((m - _e10) + _e16, 0.0, 2.0 * _e22);
    float _e32 = u.p.inner[0].y;
    float _e40 = u.p.inner[0].w;
    return (v_4 * metal::max((soft * soft) / (4.0 * _e32), m - _e40)) / metal::float3(metal::max(m, 0.0001));
}

int naga_abs(int val) {
    return metal::select(as_type<int>(-as_type<uint>(val)), val, val >= 0);
}

metal::float4 down(
    metal::texture2d<float, metal::access::sample> t_2,
    metal::float2 uv_5,
    bool first,
    constant Stage& u,
    metal::sampler clampy
) {
    metal::float3 sum = metal::float3(0.0);
    float total = 0.0;
    int j = -1;
    int i_13 = {};
    metal::float3 v_5 = {};
    int j_1 = 0;
    int i_14 = {};
    metal::float3 v_6 = {};
    metal::float2 d = metal::float2(1.0) / static_cast<metal::float2>(metal::uint2(t_2.get_width(), t_2.get_height()));
    uint2 loop_bound = uint2(4294967295u);
    bool loop_init = true;
    while(true) {
        if (metal::all(loop_bound == uint2(0u))) { break; }
        loop_bound -= uint2(loop_bound.y == 0u, 1u);
        if (!loop_init) {
            int _e70 = j;
            j = as_type<int>(as_type<uint>(_e70) + as_type<uint>(1));
        }
        loop_init = false;
        int _e15 = j;
        if (_e15 <= 1) {
        } else {
            break;
        }
        {
            i_13 = -1;
            uint2 loop_bound_1 = uint2(4294967295u);
            bool loop_init_1 = true;
            while(true) {
                if (metal::all(loop_bound_1 == uint2(0u))) { break; }
                loop_bound_1 -= uint2(loop_bound_1.y == 0u, 1u);
                if (!loop_init_1) {
                    int _e67 = i_13;
                    i_13 = as_type<int>(as_type<uint>(_e67) + as_type<uint>(1));
                }
                loop_init_1 = false;
                int _e20 = i_13;
                if (_e20 <= 1) {
                } else {
                    break;
                }
                {
                    int _e23 = i_13;
                    int _e25 = j;
                    metal::float4 _e32 = tex(t_2, uv_5 + ((metal::float2(static_cast<float>(_e23), static_cast<float>(_e25)) * 2.0) * d), clampy);
                    v_5 = _e32.xyz;
                    int _e35 = i_13;
                    int _e39 = j;
                    float w_2 = 0.125 / static_cast<float>(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(1) + as_type<uint>(naga_abs(_e35)))) * as_type<uint>(as_type<int>(as_type<uint>(1) + as_type<uint>(naga_abs(_e39))))));
                    if (first) {
                        metal::float3 _e47 = v_5;
                        metal::float3 _e48 = bright(_e47, u);
                        v_5 = _e48;
                        metal::float3 _e49 = v_5;
                        float _e50 = luma(_e49);
                        float k_2 = w_2 / (1.0 + _e50);
                        metal::float3 _e54 = v_5;
                        metal::float3 _e56 = sum;
                        sum = _e56 + (_e54 * k_2);
                        float _e58 = total;
                        total = _e58 + k_2;
                    } else {
                        metal::float3 _e60 = v_5;
                        metal::float3 _e62 = sum;
                        sum = _e62 + (_e60 * w_2);
                        float _e64 = total;
                        total = _e64 + w_2;
                    }
                }
            }
        }
    }
    uint2 loop_bound_2 = uint2(4294967295u);
    bool loop_init_2 = true;
    while(true) {
        if (metal::all(loop_bound_2 == uint2(0u))) { break; }
        loop_bound_2 -= uint2(loop_bound_2.y == 0u, 1u);
        if (!loop_init_2) {
            int _e121 = j_1;
            j_1 = as_type<int>(as_type<uint>(_e121) + as_type<uint>(1));
        }
        loop_init_2 = false;
        int _e74 = j_1;
        if (_e74 <= 1) {
        } else {
            break;
        }
        {
            i_14 = 0;
            uint2 loop_bound_3 = uint2(4294967295u);
            bool loop_init_3 = true;
            while(true) {
                if (metal::all(loop_bound_3 == uint2(0u))) { break; }
                loop_bound_3 -= uint2(loop_bound_3.y == 0u, 1u);
                if (!loop_init_3) {
                    int _e118 = i_14;
                    i_14 = as_type<int>(as_type<uint>(_e118) + as_type<uint>(1));
                }
                loop_init_3 = false;
                int _e79 = i_14;
                if (_e79 <= 1) {
                } else {
                    break;
                }
                {
                    int _e82 = i_14;
                    int _e84 = j_1;
                    metal::float4 _e94 = tex(t_2, uv_5 + (((metal::float2(static_cast<float>(_e82), static_cast<float>(_e84)) * 2.0) - metal::float2(1.0)) * d), clampy);
                    v_6 = _e94.xyz;
                    if (first) {
                        metal::float3 _e98 = v_6;
                        metal::float3 _e99 = bright(_e98, u);
                        v_6 = _e99;
                        metal::float3 _e100 = v_6;
                        float _e101 = luma(_e100);
                        float k_3 = 0.125 / (1.0 + _e101);
                        metal::float3 _e105 = v_6;
                        metal::float3 _e107 = sum;
                        sum = _e107 + (_e105 * k_3);
                        float _e109 = total;
                        total = _e109 + k_3;
                    } else {
                        metal::float3 _e111 = v_6;
                        metal::float3 _e113 = sum;
                        sum = _e113 + (_e111 * 0.125);
                        float _e115 = total;
                        total = _e115 + 0.125;
                    }
                }
            }
        }
    }
    metal::float3 _e123 = sum;
    float _e124 = total;
    return metal::float4(_e123 / metal::float3(_e124), 1.0);
}

metal::float4 up(
    metal::texture2d<float, metal::access::sample> low,
    metal::texture2d<float, metal::access::sample> same,
    metal::float2 uv_6,
    constant Stage& u,
    metal::sampler clampy
) {
    metal::float3 sum_1 = metal::float3(0.0);
    int j_2 = -1;
    int i_15 = {};
    metal::float2 d_1 = metal::float2(1.0) / static_cast<metal::float2>(metal::uint2(low.get_width(), low.get_height()));
    uint2 loop_bound_4 = uint2(4294967295u);
    bool loop_init_4 = true;
    while(true) {
        if (metal::all(loop_bound_4 == uint2(0u))) { break; }
        loop_bound_4 -= uint2(loop_bound_4.y == 0u, 1u);
        if (!loop_init_4) {
            int _e50 = j_2;
            j_2 = as_type<int>(as_type<uint>(_e50) + as_type<uint>(1));
        }
        loop_init_4 = false;
        int _e13 = j_2;
        if (_e13 <= 1) {
        } else {
            break;
        }
        {
            i_15 = -1;
            uint2 loop_bound_5 = uint2(4294967295u);
            bool loop_init_5 = true;
            while(true) {
                if (metal::all(loop_bound_5 == uint2(0u))) { break; }
                loop_bound_5 -= uint2(loop_bound_5.y == 0u, 1u);
                if (!loop_init_5) {
                    int _e47 = i_15;
                    i_15 = as_type<int>(as_type<uint>(_e47) + as_type<uint>(1));
                }
                loop_init_5 = false;
                int _e18 = i_15;
                if (_e18 <= 1) {
                } else {
                    break;
                }
                {
                    int _e21 = i_15;
                    int _e23 = j_2;
                    metal::float4 _e28 = tex(low, uv_6 + (metal::float2(static_cast<float>(_e21), static_cast<float>(_e23)) * d_1), clampy);
                    int _e30 = i_15;
                    int _e34 = j_2;
                    metal::float3 _e44 = sum_1;
                    sum_1 = _e44 + ((_e28.xyz / metal::float3(static_cast<float>(as_type<int>(as_type<uint>(as_type<int>(as_type<uint>(1) + as_type<uint>(naga_abs(_e30)))) * as_type<uint>(as_type<int>(as_type<uint>(1) + as_type<uint>(naga_abs(_e34)))))))) * 0.25);
                }
            }
        }
    }
    metal::float4 _e52 = tex(same, uv_6, clampy);
    metal::float3 _e54 = sum_1;
    float _e59 = u.p.inner[0].z;
    return metal::float4(metal::mix(_e52.xyz, _e54, _e59), 1.0);
}

metal::float4 pass0_(
    metal::float2 uv_7,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> src
) {
    metal::float4 _e3 = down(src, uv_7, true, u, clampy);
    return _e3;
}

metal::float4 pass1_(
    metal::float2 uv_8,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> a
) {
    metal::float4 _e3 = down(a, uv_8, false, u, clampy);
    return _e3;
}

metal::float4 pass2_(
    metal::float2 uv_9,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> a
) {
    metal::float4 _e3 = down(a, uv_9, false, u, clampy);
    return _e3;
}

metal::float4 pass3_(
    metal::float2 uv_10,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> a
) {
    metal::float4 _e3 = down(a, uv_10, false, u, clampy);
    return _e3;
}

metal::float4 pass4_(
    metal::float2 uv_11,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> a
) {
    metal::float4 _e3 = down(a, uv_11, false, u, clampy);
    return _e3;
}

metal::float4 pass5_(
    metal::float2 uv_12,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> a,
    metal::texture2d<float, metal::access::sample> b
) {
    metal::float4 _e3 = up(a, b, uv_12, u, clampy);
    return _e3;
}

metal::float4 pass6_(
    metal::float2 uv_13,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> a,
    metal::texture2d<float, metal::access::sample> b
) {
    metal::float4 _e3 = up(a, b, uv_13, u, clampy);
    return _e3;
}

metal::float4 pass7_(
    metal::float2 uv_14,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> a,
    metal::texture2d<float, metal::access::sample> b
) {
    metal::float4 _e3 = up(a, b, uv_14, u, clampy);
    return _e3;
}

metal::float4 pass8_(
    metal::float2 uv_15,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> a,
    metal::texture2d<float, metal::access::sample> b
) {
    metal::float4 _e3 = up(a, b, uv_15, u, clampy);
    return _e3;
}

metal::float4 pass9_(
    metal::float2 uv_16,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> src,
    metal::texture2d<float, metal::access::sample> a
) {
    metal::float4 _e2 = tex(a, uv_16, clampy);
    float _e8 = u.p.inner[0].x;
    float _e14 = u.p.inner[1].x;
    float _e23 = u.p.inner[1].x;
    metal::float3 g = (_e2.xyz * _e8) * metal::float3(1.0 + (0.25 * _e14), 1.0, 1.0 - (0.25 * _e23));
    metal::float4 _e32 = tex(src, uv_16, clampy);
    return metal::float4(_e32.xyz + g, 1.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct stage0_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage0_Output {
    metal::float4 member_1 [[color(0)]];
};
fragment stage0_Output stage0_(
  stage0_Input varyings_1 [[stage_in]]
, metal::float4 at [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
) {
    const Screen i_1 = { at, varyings_1.uv };
    metal::float4 _e2 = pass0_(i_1.uv, u, clampy, src);
    return stage0_Output { _e2 };
}


struct stage1_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage1_Output {
    metal::float4 member_2 [[color(0)]];
};
fragment stage1_Output stage1_(
  stage1_Input varyings_2 [[stage_in]]
, metal::float4 at_1 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> a [[texture(7)]]
) {
    const Screen i_2 = { at_1, varyings_2.uv };
    metal::float4 _e2 = pass1_(i_2.uv, u, clampy, a);
    return stage1_Output { _e2 };
}


struct stage2_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage2_Output {
    metal::float4 member_3 [[color(0)]];
};
fragment stage2_Output stage2_(
  stage2_Input varyings_3 [[stage_in]]
, metal::float4 at_2 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> a [[texture(7)]]
) {
    const Screen i_3 = { at_2, varyings_3.uv };
    metal::float4 _e2 = pass2_(i_3.uv, u, clampy, a);
    return stage2_Output { _e2 };
}


struct stage3_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage3_Output {
    metal::float4 member_4 [[color(0)]];
};
fragment stage3_Output stage3_(
  stage3_Input varyings_4 [[stage_in]]
, metal::float4 at_3 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> a [[texture(7)]]
) {
    const Screen i_4 = { at_3, varyings_4.uv };
    metal::float4 _e2 = pass3_(i_4.uv, u, clampy, a);
    return stage3_Output { _e2 };
}


struct stage4_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage4_Output {
    metal::float4 member_5 [[color(0)]];
};
fragment stage4_Output stage4_(
  stage4_Input varyings_5 [[stage_in]]
, metal::float4 at_4 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> a [[texture(7)]]
) {
    const Screen i_5 = { at_4, varyings_5.uv };
    metal::float4 _e2 = pass4_(i_5.uv, u, clampy, a);
    return stage4_Output { _e2 };
}


struct stage5_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage5_Output {
    metal::float4 member_6 [[color(0)]];
};
fragment stage5_Output stage5_(
  stage5_Input varyings_6 [[stage_in]]
, metal::float4 at_5 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> a [[texture(7)]]
, metal::texture2d<float, metal::access::sample> b [[texture(8)]]
) {
    const Screen i_6 = { at_5, varyings_6.uv };
    metal::float4 _e2 = pass5_(i_6.uv, u, clampy, a, b);
    return stage5_Output { _e2 };
}


struct stage6_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage6_Output {
    metal::float4 member_7 [[color(0)]];
};
fragment stage6_Output stage6_(
  stage6_Input varyings_7 [[stage_in]]
, metal::float4 at_6 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> a [[texture(7)]]
, metal::texture2d<float, metal::access::sample> b [[texture(8)]]
) {
    const Screen i_7 = { at_6, varyings_7.uv };
    metal::float4 _e2 = pass6_(i_7.uv, u, clampy, a, b);
    return stage6_Output { _e2 };
}


struct stage7_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage7_Output {
    metal::float4 member_8 [[color(0)]];
};
fragment stage7_Output stage7_(
  stage7_Input varyings_8 [[stage_in]]
, metal::float4 at_7 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> a [[texture(7)]]
, metal::texture2d<float, metal::access::sample> b [[texture(8)]]
) {
    const Screen i_8 = { at_7, varyings_8.uv };
    metal::float4 _e2 = pass7_(i_8.uv, u, clampy, a, b);
    return stage7_Output { _e2 };
}


struct stage8_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage8_Output {
    metal::float4 member_9 [[color(0)]];
};
fragment stage8_Output stage8_(
  stage8_Input varyings_9 [[stage_in]]
, metal::float4 at_8 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> a [[texture(7)]]
, metal::texture2d<float, metal::access::sample> b [[texture(8)]]
) {
    const Screen i_9 = { at_8, varyings_9.uv };
    metal::float4 _e2 = pass8_(i_9.uv, u, clampy, a, b);
    return stage8_Output { _e2 };
}


struct stage9_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage9_Output {
    metal::float4 member_10 [[color(0)]];
};
fragment stage9_Output stage9_(
  stage9_Input varyings_10 [[stage_in]]
, metal::float4 at_9 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
, metal::texture2d<float, metal::access::sample> a [[texture(7)]]
) {
    const Screen i_10 = { at_9, varyings_10.uv };
    metal::float4 _e2 = pass9_(i_10.uv, u, clampy, src, a);
    return stage9_Output { _e2 };
}
"""#,
            params: [("amount", 0.35), ("knee", 0.35), ("radius", 0.7), ("threshold", 0.75), ("warmth", 0.0)],
            passes: [Pass(out: "d1", scale: 0.5, inputs: []), Pass(out: "d2", scale: 0.25, inputs: ["d1"]), Pass(out: "d3", scale: 0.125, inputs: ["d2"]), Pass(out: "d4", scale: 0.0625, inputs: ["d3"]), Pass(out: "d5", scale: 0.03125, inputs: ["d4"]), Pass(out: "u4", scale: 0.0625, inputs: ["d5", "d4"]), Pass(out: "u3", scale: 0.125, inputs: ["u4", "d3"]), Pass(out: "u2", scale: 0.25, inputs: ["u3", "d2"]), Pass(out: "u1", scale: 0.5, inputs: ["u2", "d1"]), Pass(out: nil, scale: 1.0, inputs: ["u1"])], particles: 0),
        "quietlyrics": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w_1 = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w_1 >> 22u) ^ w_1;
}

float rnd(
    uint i_4,
    uint k
) {
    uint _e2 = pcg(i_4);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_5,
    uint k_1
) {
    float _e2 = rnd(i_5, k_1);
    float _e5 = rnd(i_5, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_7 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_2 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_7 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_7) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_7) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_7) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_2.x), metal::mix(v01_, v11_, w_2.x), w_2.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_8 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_8, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_8 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

float soft(
    metal::texture2d<float, metal::access::sample> t_2,
    metal::float2 uv_5,
    metal::float2 d,
    int ch,
    metal::sampler clampy
) {
    float v_4 = 0.0;
    float w = 0.0;
    int i_6 = -7;
    uint2 loop_bound = uint2(4294967295u);
    bool loop_init = true;
    while(true) {
        if (metal::all(loop_bound == uint2(0u))) { break; }
        loop_bound -= uint2(loop_bound.y == 0u, 1u);
        if (!loop_init) {
            int _e33 = i_6;
            i_6 = as_type<int>(as_type<uint>(_e33) + as_type<uint>(1));
        }
        loop_init = false;
        int _e10 = i_6;
        if (_e10 <= 7) {
        } else {
            break;
        }
        {
            int _e13 = i_6;
            int _e14 = i_6;
            float k_2 = metal::exp(-(static_cast<float>(as_type<int>(as_type<uint>(_e13) * as_type<uint>(_e14)))) / 18.0);
            int _e21 = i_6;
            metal::float4 _e25 = tex(t_2, uv_5 + (d * static_cast<float>(_e21)), clampy);
            float _e28 = v_4;
            v_4 = _e28 + (_e25[ch] * k_2);
            float _e30 = w;
            w = _e30 + k_2;
        }
    }
    float _e35 = v_4;
    float _e36 = w;
    return _e35 / _e36;
}

metal::float4 pass0_(
    metal::float2 uv_6,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> lyric
) {
    float _e6 = soft(lyric, uv_6, metal::float2(0.011, 0.0), 3, clampy);
    return metal::float4(_e6, 0.0, 0.0, 1.0);
}

metal::float4 pass1_(
    metal::float2 uv_7,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> a
) {
    float _e6 = soft(a, uv_7, metal::float2(0.0, 0.014), 0, clampy);
    return metal::float4(metal::clamp(_e6 * 3.0, 0.0, 1.0), 0.0, 0.0, 1.0);
}

metal::float4 pass2_(
    metal::float2 uv_8,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> src,
    metal::texture2d<float, metal::access::sample> a
) {
    metal::float4 _e2 = tex(src, uv_8, clampy);
    metal::float3 v_5 = _e2.xyz;
    metal::float4 _e5 = tex(a, uv_8, clampy);
    float _e11 = u.p.inner[0].x;
    float k_3 = _e5.x * _e11;
    float _e13 = luma(v_5);
    float _e18 = u.p.inner[0].y;
    float _e23 = u.p.inner[0].y;
    metal::float3 held = v_5 * metal::min(1.0, (_e18 + (0.25 * metal::max(_e13 - _e23, 0.0))) / metal::max(_e13, 0.0001));
    return metal::float4(metal::mix(v_5, held, k_3), 1.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct stage0_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage0_Output {
    metal::float4 member_1 [[color(0)]];
};
fragment stage0_Output stage0_(
  stage0_Input varyings_1 [[stage_in]]
, metal::float4 at [[position]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> lyric [[texture(6)]]
) {
    const Screen i_1 = { at, varyings_1.uv };
    metal::float4 _e2 = pass0_(i_1.uv, clampy, lyric);
    return stage0_Output { _e2 };
}


struct stage1_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage1_Output {
    metal::float4 member_2 [[color(0)]];
};
fragment stage1_Output stage1_(
  stage1_Input varyings_2 [[stage_in]]
, metal::float4 at_1 [[position]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> a [[texture(7)]]
) {
    const Screen i_2 = { at_1, varyings_2.uv };
    metal::float4 _e2 = pass1_(i_2.uv, clampy, a);
    return stage1_Output { _e2 };
}


struct stage2_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage2_Output {
    metal::float4 member_3 [[color(0)]];
};
fragment stage2_Output stage2_(
  stage2_Input varyings_3 [[stage_in]]
, metal::float4 at_2 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
, metal::texture2d<float, metal::access::sample> a [[texture(7)]]
) {
    const Screen i_3 = { at_2, varyings_3.uv };
    metal::float4 _e2 = pass2_(i_3.uv, u, clampy, src, a);
    return stage2_Output { _e2 };
}
"""#,
            params: [("amount", 0.6), ("level", 0.16)],
            passes: [Pass(out: "s1", scale: 0.0625, inputs: []), Pass(out: "s2", scale: 0.0625, inputs: ["s1"]), Pass(out: nil, scale: 1.0, inputs: ["s2"])], particles: 0),
        "motion": Effect(source: #"""
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_3 {
    metal::float4 inner[24];
};
struct type_4 {
    metal::float4 inner[12];
};
struct Stage {
    metal::float2 size;
    float time;
    float seed;
    metal::float2 full;
    float frame;
    float beat;
    type_3 pal;
    type_4 p;
    type_3 ev;
};
struct Screen {
    metal::float4 at;
    metal::float2 uv;
    char _pad2[8];
};
struct type_10 {
    float inner[6];
};

metal::float4 tex(
    metal::texture2d<float, metal::access::sample> t,
    metal::float2 uv,
    metal::sampler clampy
) {
    metal::float4 _e4 = t.sample(clampy, uv, metal::level(0.0));
    return _e4;
}

float aspect(
    constant Stage& u
) {
    float _e3 = u.full.x;
    float _e7 = u.full.y;
    return _e3 / _e7;
}

metal::float2 centred(
    metal::float2 uv_1,
    constant Stage& u
) {
    float _e6 = aspect(u);
    return ((uv_1 * 2.0) - metal::float2(1.0)) * metal::float2(_e6, 1.0);
}

metal::float3 linear(
    metal::float3 v
) {
    return metal::select(metal::pow((v + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), v / metal::float3(12.92), v <= metal::float3(0.04045));
}

float luma(
    metal::float3 v_1
) {
    return metal::dot(v_1, metal::float3(0.2126, 0.7152, 0.0722));
}

metal::float2 turn(
    metal::float2 v_2,
    float r
) {
    float s = metal::sin(r);
    float q = metal::cos(r);
    return metal::float2((q * v_2.x) - (s * v_2.y), (s * v_2.x) + (q * v_2.y));
}

uint pcg(
    uint v_3
) {
    uint s_1 = (v_3 * 747796405u) + 2891336453u;
    uint w = ((s_1 >> ((s_1 >> 28u) + 4u)) ^ s_1) * 277803737u;
    return (w >> 22u) ^ w;
}

float rnd(
    uint i_2,
    uint k
) {
    uint _e2 = pcg(i_2);
    uint _e4 = pcg(_e2 + k);
    return static_cast<float>(_e4 >> 8u) / 16777216.0;
}

metal::float2 rnd2_(
    uint i_3,
    uint k_1
) {
    float _e2 = rnd(i_3, k_1);
    float _e5 = rnd(i_3, k_1 + 1u);
    return metal::float2(_e2, _e5);
}

metal::int2 naga_f2i32(metal::float2 value) {
    return static_cast<metal::int2>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

metal::float4 wave4_(
    metal::float2 p,
    metal::texture2d<float, metal::access::sample> noise
) {
    metal::float2 q_1 = p * 16.0;
    metal::int2 i_4 = naga_f2i32(metal::floor(q_1));
    metal::float2 f = q_1 - metal::floor(q_1);
    metal::float2 w_1 = ((f * f) * f) * ((f * ((f * 6.0) - metal::float2(15.0))) + metal::float2(10.0));
    metal::float4 v00_ = noise.read(metal::uint2(i_4 & metal::int2(15)), 0);
    metal::float4 v10_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 0))) & metal::int2(15)), 0);
    metal::float4 v01_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(0, 1))) & metal::int2(15)), 0);
    metal::float4 v11_ = noise.read(metal::uint2(as_type<metal::int2>(as_type<metal::uint2>(i_4) + as_type<metal::uint2>(metal::int2(1, 1))) & metal::int2(15)), 0);
    return metal::mix(metal::mix(v00_, v10_, w_1.x), metal::mix(v01_, v11_, w_1.x), w_1.y);
}

uint naga_f2u32(float value) {
    return static_cast<uint>(metal::clamp(value, 0.0, 4294967000.0));
}

uint naga_mod(uint lhs, uint rhs) {
    return lhs % metal::select(rhs, 1u, rhs == 0u);
}

metal::float3 palette(
    float t_1,
    constant Stage& u
) {
    float x = metal::fract(t_1) * 5.0;
    uint i_5 = naga_f2u32(x);
    float f_1 = metal::smoothstep(0.0, 1.0, metal::fract(x));
    metal::float4 _e14 = u.pal.inner[naga_mod(i_5, 5u)];
    metal::float4 _e23 = u.pal.inner[naga_mod(i_5 + 1u, 5u)];
    return metal::mix(_e14.xyz, _e23.xyz, f_1);
}

float protect(
    metal::float2 uv_2,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_2, clampy);
    return _e2.y;
}

float written(
    metal::float2 uv_3,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float4 _e2 = tex(letters, uv_3, clampy);
    return _e2.x;
}

float subject(
    metal::float2 uv_4,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> matte
) {
    metal::float4 _e2 = tex(matte, uv_4, clampy);
    return _e2.x;
}

metal::float3 stored(
    metal::float3 v_4
) {
    metal::float3 c_1 = metal::max(v_4, metal::float3(0.0));
    return metal::select((1.055 * metal::pow(c_1, metal::float3(0.41666666))) - metal::float3(0.055), c_1 * 12.92, c_1 <= metal::float3(0.0031308));
}

metal::float2 mirrored(
    metal::float2 uv_5
) {
    metal::float2 t_3 = metal::abs(uv_5) - (2.0 * metal::floor(metal::abs(uv_5) * 0.5));
    return metal::float2(1.0) - metal::abs(metal::float2(1.0) - t_3);
}

metal::float2 bend(
    metal::float2 uv_6,
    constant Stage& u
) {
    metal::float2 d = {};
    metal::float2 q_2 = (uv_6 * 2.0) - metal::float2(1.0);
    float r_1 = metal::length(q_2) / 1.4142135;
    float s_2 = metal::smoothstep(0.0, 1.0, r_1);
    float centre = 1.0 - (0.5 * s_2);
    float rim = 0.52 + (0.48 * s_2);
    float phase = (q_2.x * 2.8) + (q_2.y * 1.9);
    float _e35 = u.p.inner[1].w;
    d = (metal::float2(0.0, 0.024) * rim) * _e35;
    float _e53 = u.p.inner[4].x;
    metal::float2 _e55 = d;
    d = _e55 + ((metal::float2(-(q_2.x) * 0.026, 0.005 - (q_2.y * 0.025)) * centre) * _e53);
    float _e73 = u.p.inner[1].z;
    metal::float2 _e75 = d;
    d = _e75 + ((metal::float2(0.006 - (q_2.x * 0.015), 0.014 - (q_2.y * 0.029)) * centre) * _e73);
    float _e90 = u.p.inner[4].y;
    metal::float2 _e92 = d;
    d = _e92 + ((metal::float2(-(q_2.y) * 0.032, q_2.x * 0.028) * rim) * _e90);
    float _e103 = u.p.inner[7].x;
    float _e110 = u.p.inner[6].w;
    metal::float2 _e114 = d;
    d = _e114 + ((metal::float2(0.009, 0.021) * rim) * ((metal::sin(phase) * _e103) + (metal::cos(phase) * _e110)));
    float _e141 = u.p.inner[5].z;
    metal::float2 _e143 = d;
    d = _e143 + ((metal::float2((q_2.x * (0.75 + (0.25 * q_2.y))) * 0.037, (-(q_2.y) * (0.75 - (0.25 * q_2.x))) * 0.025) * rim) * _e141);
    float _e149 = u.p.inner[2].z;
    float ring = (r_1 - _e149) / 0.32;
    float _e176 = u.p.inner[2].x;
    metal::float2 _e178 = d;
    d = _e178 + ((metal::float2((-0.034 * q_2.x) + 0.007, (-0.028 * q_2.y) + 0.006) * (0.3 + (0.7 * metal::exp(-(ring) * ring)))) * _e176);
    float _e185 = u.p.inner[5].x;
    float one = (q_2.y - _e185) / 0.105;
    float _e194 = u.p.inner[5].x;
    float two = ((q_2.y - _e194) + 0.28) / 0.075;
    float _e216 = u.p.inner[4].w;
    float _e229 = d.x;
    d.x = _e229 + ((((metal::exp(-(one) * one) - (0.68 * metal::exp(-(two) * two))) * 0.066) * _e216) * (0.12 + (0.88 * metal::pow(metal::min(1.0, metal::abs(q_2.x)), 1.55))));
    metal::float2 _e231 = d;
    return _e231;
}

metal::float3 graded(
    metal::float2 uv_7,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> src
) {
    metal::float3 v_5 = {};
    metal::float2 _e2 = mirrored(uv_7);
    metal::float4 _e3 = tex(src, _e2, clampy);
    metal::float3 _e5 = stored(_e3.xyz);
    v_5 = _e5;
    float _e11 = u.p.inner[2].w;
    float _e18 = u.p.inner[3].x;
    if ((_e11 != 0.0) || (_e18 != 0.0)) {
        metal::float3 _e22 = v_5;
        float _e23 = luma(_e22);
        metal::float3 _e25 = v_5;
        float _e30 = u.p.inner[3].x;
        v_5 = metal::mix(metal::float3(_e23), _e25, 1.0 + _e30);
        metal::float3 axis = metal::float3(0.57735026);
        float _e40 = u.p.inner[2].w;
        float q_3 = metal::cos(_e40);
        float _e46 = u.p.inner[2].w;
        float s_3 = metal::sin(_e46);
        metal::float3 _e48 = v_5;
        metal::float3 _e50 = v_5;
        metal::float3 _e54 = v_5;
        v_5 = ((_e48 * q_3) + (metal::cross(axis, _e50) * s_3)) + ((axis * metal::dot(axis, _e54)) * (1.0 - q_3));
    }
    metal::float3 _e61 = v_5;
    return _e61;
}

metal::float3 rainbow(
    float t_2
) {
    return metal::clamp(metal::abs((metal::fract(metal::float3(t_2) + metal::float3(0.0, 0.6666667, 0.33333334)) * 6.0) - metal::float3(3.0)) - metal::float3(1.0), metal::float3(0.0), metal::float3(1.0));
}

metal::float4 pass0_(
    metal::float2 uv_8,
    constant Stage& u,
    metal::sampler clampy,
    metal::texture2d<float, metal::access::sample> src,
    metal::texture2d<float, metal::access::sample> letters
) {
    metal::float3 wet = {};
    metal::float3 v_6 = {};
    float _e4 = u.full.x;
    float _e8 = u.full.y;
    float short_ = metal::min(_e4, _e8);
    float _e10 = written(uv_8, clampy, letters);
    float _e17 = u.p.inner[3].y;
    float free = metal::mix(1.0, 1.0 - _e10, _e17);
    float edge = metal::min(metal::min(uv_8.x, 1.0 - uv_8.x), metal::min(uv_8.y, 1.0 - uv_8.y));
    float _e38 = u.p.inner[4].z;
    float held = metal::mix(1.0, metal::smoothstep(0.0, 0.22, edge), metal::clamp((_e38 - 1.0) * 0.5, 0.0, 1.0));
    metal::float2 _e48 = bend(uv_8, u);
    float _e53 = u.p.inner[4].z;
    metal::float2 _e60 = u.full;
    metal::float2 at = uv_8 + (((((_e48 * _e53) * free) * held) * short_) / _e60);
    metal::float2 _e64 = mirrored(at);
    metal::float4 _e65 = tex(src, _e64, clampy);
    metal::float3 _e67 = stored(_e65.xyz);
    metal::float3 _e68 = graded(at, u, clampy, src);
    wet = _e68;
    float _e74 = u.p.inner[5].w;
    if (_e74 > 0.0) {
        float _e84 = u.p.inner[5].w;
        metal::float2 _e93 = u.full;
        metal::float2 apart = ((((metal::float2(9.0, -4.0) * _e84) * free) / metal::float2(1080.0)) * short_) / _e93;
        metal::float3 _e96 = graded(at - apart, u, clampy, src);
        float _e99 = wet.y;
        metal::float3 _e101 = graded(at + apart, u, clampy, src);
        wet = metal::float3(_e96.x, _e99, _e101.z);
        metal::float3 _e104 = wet;
        metal::float3 _e105 = wet;
        float _e106 = luma(_e105);
        metal::float3 _e108 = wet;
        float _e123 = u.p.inner[2].y;
        float _e130 = u.p.inner[5].w;
        wet = metal::mix(_e104, (((metal::mix(metal::float3(_e106), _e108, 1.45) - metal::float3(0.5)) * 1.16) + metal::float3(0.5)) + metal::float3(_e123), _e130);
    }
    float _e136 = u.p.inner[5].y;
    if (_e136 > 0.0) {
        float _e143 = u.p.inner[0].x;
        float _e148 = u.p.inner[0].y;
        float _e153 = u.p.inner[0].z;
        float _e158 = u.p.inner[0].w;
        float _e163 = u.p.inner[1].x;
        float _e168 = u.p.inner[1].y;
        type_10 bands = type_10 {_e143, _e148, _e153, _e158, _e163, _e168};
        float y = metal::clamp(1.0 - uv_8.y, 0.0, 1.0) * 5.0;
        uint i_6 = metal::min(naga_f2u32(y), 4u);
        float v_7 = metal::mix(bands.inner[i_6], bands.inner[i_6 + 1u], metal::smoothstep(0.0, 1.0, y - static_cast<float>(i_6)));
        metal::float3 _e191 = wet;
        metal::float3 _e208 = rainbow((0.72 * (1.0 - v_7)) + (0.08 * uv_8.x));
        float _e217 = u.p.inner[5].y;
        wet = metal::float3(1.0) - ((metal::float3(1.0) - metal::clamp(_e191, metal::float3(0.0), metal::float3(1.0))) * (metal::float3(1.0) - ((_e208 * metal::clamp(v_7, 0.0, 1.0)) * _e217)));
    }
    metal::float3 _e226 = wet;
    float _e234 = u.p.inner[3].z;
    v_6 = metal::mix(_e67, metal::max(_e226, metal::float3(0.0)), metal::clamp(_e234, 0.0, 1.0));
    float _e244 = u.p.inner[3].w;
    if (_e244 > 0.0) {
        float spread = (0.32 + (0.68 * (1.0 - uv_8.y))) * (0.36 + (0.64 * metal::exp(-24.0 * metal::max(0.0, edge))));
        metal::float3 _e264 = v_6;
        float _e269 = u.p.inner[6].z;
        float _e274 = u.p.inner[6].y;
        float _e279 = u.p.inner[6].x;
        float _e285 = u.p.inner[3].w;
        v_6 = metal::mix(_e264, metal::float3(_e269, _e274, _e279), metal::clamp(_e285 * spread, 0.0, 0.54));
    }
    metal::float3 _e291 = v_6;
    metal::float3 _e292 = linear(_e291);
    return metal::float4(_e292, 1.0);
}

struct screenInput {
};
struct screenOutput {
    metal::float4 at [[position]];
    metal::float2 uv [[user(loc0), center_perspective]];
};
vertex screenOutput screen(
  uint i [[vertex_id]]
) {
    metal::float2 p_1 = metal::float2(static_cast<float>((i << 1u) & 2u), static_cast<float>(i & 2u));
    const auto _tmp = Screen {metal::float4((p_1.x * 2.0) - 1.0, 1.0 - (p_1.y * 2.0), 0.0, 1.0), p_1};
    return screenOutput { _tmp.at, _tmp.uv };
}


struct stage0_Input {
    metal::float2 uv [[user(loc0), center_perspective]];
};
struct stage0_Output {
    metal::float4 member_1 [[color(0)]];
};
fragment stage0_Output stage0_(
  stage0_Input varyings_1 [[stage_in]]
, metal::float4 at_1 [[position]]
, constant Stage& u [[buffer(0)]]
, metal::sampler clampy [[sampler(0)]]
, metal::texture2d<float, metal::access::sample> src [[texture(0)]]
, metal::texture2d<float, metal::access::sample> letters [[texture(10)]]
) {
    const Screen i_1 = { at_1, varyings_1.uv };
    metal::float4 _e2 = pass0_(i_1.uv, u, clampy, src, letters);
    return stage0_Output { _e2 };
}
"""#,
            params: [("band0", 0.0), ("band1", 0.0), ("band2", 0.0), ("band3", 0.0), ("band4", 0.0), ("band5", 0.0), ("bloom", 0.0), ("bounce", 0.0), ("crest", 0.0), ("flash", 0.0), ("front", 0.0), ("hue", 0.0), ("hueBy", 0.0), ("keep", 0.0), ("level", 1.0), ("light", 0.0), ("pulse", 0.0), ("roll", 0.0), ("size", 1.0), ("slip", 0.0), ("slipAt", 0.0), ("spectrum", 0.0), ("stretch", 0.0), ("strobe", 0.0), ("tintB", 1.0), ("tintG", 1.0), ("tintR", 1.0), ("waveCos", 0.0), ("waveSin", 0.0)],
            passes: [Pass(out: nil, scale: 1.0, inputs: [])], particles: 0),
    ]
}
