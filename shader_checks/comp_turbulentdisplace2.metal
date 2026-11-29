#include <metal_stdlib>
using namespace metal;

struct AC_FragShaderInput {
    float4x4 vToRSpace;
    float4x4 screenToLayer;
    float4x4 layerToScreen;
    float2 screenNorm;
    float2 layerNorm;
    float2 screenSize;
    float2 previewSize;
    float2 layerSize;
    float2 layerCenter;
    float2 layerCenterNorm;
    float2 layerPivot;
    float2 velocity;
    float angularVelocity;
    float scaleVelocity;
    float time;
    float4 fragmentCoord;
    int32_t pass;
    bool showGuides;
};

struct AC_ImageInfo {
    texture2d<half> texture;
    float2 size;
};

struct VertexOut {
    float4 pos [[position]];
    float2 texCoord;
};

typedef float4 vec4;
typedef float3 vec3;
typedef float2 vec2;
typedef float2x2 mat2;
typedef float3x3 mat3;
typedef float4x4 mat4;

constexpr sampler textureSampler (mag_filter::linear, min_filter::linear, address::clamp_to_zero);

inline float mod(float x, float y) { return x - y * floor(x / y); }
inline vec2 mod(vec2 x, vec2 y) { return x - y * floor(x / y); }
inline vec2 getTexSize(vec2 s) { return s; }
inline vec4 texture2DCv(texture2d<half> tex, vec2 uv) { return float4(tex.sample(textureSampler, uv)); }
inline float inversesqrt(float x) { return rsqrt(x); }
inline float atan(float y, float x) { return atan2(y, x); }

struct AC_ShaderParams {
    float2 parr;
    float2 position;
    float intensity;
    float evolution;
    int32_t direction;
    float scale;
    float stretch;
    float seed;
    bool singleAxis;
    bool screenSpace;
    float octaves;
    float offs;
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
};
struct ShaderEnv {
    constant AC_FragShaderInput &ac;
    constant AC_ShaderParams &_acP;
    AC_ImageInfo inputImg;
    float4 gl_FragColor;
    float2 parr;
    float2 position;
    float intensity;
    float evolution;
    int32_t direction;
    float scale;
    float stretch;
    float seed;
    bool singleAxis;
    bool screenSpace;
    float octaves;
    float offs;
    float2 acScreenNorm; float2 acLayerNorm; float2 acScreenSize; float2 acPreviewSize; float2 acLayerSize; float2 acLayerCenter; float2 acLayerCenterNorm; float2 acLayerPivot; float2 acVelocity; float acAngularVelocity; float acScaleVelocity; int32_t acPass; float4x4 acLayerToScreen; float4x4 acScreenToLayer;

        vec3 mod289(vec3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
        vec4 mod289(vec4 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
        vec4 permute(vec4 x) { return mod289(((x * 34.0) + 1.0) * x); }
        vec4 taylorInvSqrt(vec4 r) { return 1.79284291400159 - 0.85373472095314 * r; }

        float snoise(vec3 v) {
            const vec2 C = vec2(1.0 / 6.0, 1.0 / 3.0);
            const vec4 D = vec4(0.0, 0.5, 1.0, 2.0);

            vec3 i = floor(v + dot(v, C.yyy));
            vec3 x0 = v - i + dot(i, C.xxx);

            vec3 g = step(x0.yzx, x0.xyz);
            vec3 l = 1.0 - g;
            vec3 i1 = min(g.xyz, l.zxy);
            vec3 i2 = max(g.xyz, l.zxy);

            vec3 x1 = x0 - i1 + C.xxx;
            vec3 x2 = x0 - i2 + C.yyy;
            vec3 x3 = x0 - D.yyy;

            i = mod289(i);
            vec4 p = permute(permute(permute(
                       i.z + vec4(0.0, i1.z, i2.z, 1.0))
                     + i.y + vec4(0.0, i1.y, i2.y, 1.0))
                     + i.x + vec4(0.0, i1.x, i2.x, 1.0));

            float n_ = 0.142857142857;
            vec3 ns = n_ * D.wyz - D.xzx;

            vec4 j = p - 49.0 * floor(p * ns.z * ns.z);
            vec4 x_ = floor(j * ns.z);
            vec4 y_ = floor(j - 7.0 * x_);

            vec4 x = x_ * ns.x + ns.yyyy;
            vec4 y = y_ * ns.x + ns.yyyy;
            vec4 h = 1.0 - abs(x) - abs(y);

            vec4 b0 = vec4(x.xy, y.xy);
            vec4 b1 = vec4(x.zw, y.zw);

            vec4 s0 = floor(b0) * 2.0 + 1.0;
            vec4 s1 = floor(b1) * 2.0 + 1.0;
            vec4 sh = -step(h, vec4(0.0));

            vec4 a0 = b0.xzyw + s0.xzyw * sh.xxyy;
            vec4 a1 = b1.xzyw + s1.xzyw * sh.zzww;

            vec3 p0 = vec3(a0.xy, h.x);
            vec3 p1 = vec3(a0.zw, h.y);
            vec3 p2 = vec3(a1.xy, h.z);
            vec3 p3 = vec3(a1.zw, h.w);

            vec4 norm = taylorInvSqrt(vec4(dot(p0, p0), dot(p1, p1), dot(p2, p2), dot(p3, p3)));
            p0 *= norm.x;
            p1 *= norm.y;
            p2 *= norm.z;
            p3 *= norm.w;

            vec4 m = max(0.6 - vec4(dot(x0, x0), dot(x1, x1), dot(x2, x2), dot(x3, x3)), 0.0);
            m = m * m;
            return 42.0 * dot(m * m, vec4(dot(p0, x0), dot(p1, x1), dot(p2, x2), dot(p3, x3)));
        }

        float turbulence(vec2 st, int OCTAVES, vec2 parallax, float evo) {
            float value = 0.0;
            float amplitude = 0.5;
            for (int i = 0; i < OCTAVES; i++) {
                value += amplitude * abs(snoise(vec3(st, evo)));
                st = st * 2.0 + parallax;
                amplitude *= 0.5;
            }
            return value;
        }

        vec2 l2s(vec2 v) {
            return (vec4(v, 0.0, 1.0) * acLayerToScreen).xy;
        }

        
    void run() {

            if (intensity <= 0.0) {
                gl_FragColor = texture2DCv(inputImg.texture, acScreenNorm);
                return;
            }
            vec2 st;
            if (screenSpace) {
                st = acScreenNorm;
                st.x *= acScreenSize.x / acScreenSize.y;
            } else {
                st = acLayerNorm;
                st.x *= acLayerSize.x / acLayerSize.y;
            }
            st += position * vec2(-0.002, 0.002);
            vec2 parallax = parr * vec2(-0.01, 0.01);

            vec2 scaleVec = (stretch < 0.0) ? vec2(scale - stretch, scale) : vec2(scale, scale + stretch);

            vec2 sampleCoord;
            if (singleAxis) {
                if (direction == 0) {
                    sampleCoord = vec2(0.0, st.y - 0.5);
                } else if (direction == 1) {
                    sampleCoord = vec2(st.x - 0.5, 0.0);
                } else if (direction == 2 || direction == 4) {
                    sampleCoord = st - 0.5;
                } else if (direction == 5) {
                    sampleCoord = vec2(0.0, length(st - 0.5));
                } else {
                    float tt = abs(atan(st.x - 0.5, st.y - 0.5) / 6.28318) * 2.0;
                    sampleCoord = vec2(tt, 0.0);
                }
            } else {
                sampleCoord = st - 0.5;
            }

            int oct = int(octaves);
            float p = (turbulence((sampleCoord - 0.5) * scaleVec + 0.5, oct, parallax, evolution + 7391.935 * seed) + (offs - 0.25)) * (intensity * 2.0);
            vec2 uv = screenSpace ? acScreenNorm : acLayerNorm;

            if (direction == 0) {
                uv.x += p;
            } else if (direction == 1) {
                uv.y += p;
            } else if (direction == 2) {
                float q = (turbulence(sampleCoord * scaleVec + 0.5, oct, parallax, evolution + 3937.7249 * (seed + 6.3379)) + (offs - 0.25)) * (intensity * 2.0);
                uv += vec2(p, q);
            } else if (direction == 4) {
                float q = (turbulence(sampleCoord * scaleVec + 0.5, oct, parallax, evolution + 3937.7249 * (seed + 6.3379)) + (offs - 0.25)) * (intensity * 2.0);
                float cq = cos(q);
                float sq = sin(q);
                vec2 dv = uv - 0.5;
                float d2 = dot(dv, dv);
                if (d2 > 1e-12) uv += dv * (inversesqrt(d2) * p);
                uv *= mat2(cq, sq, -sq, cq);
            } else if (direction == 5) {
                float cq = cos(p);
                float sq = sin(p);
                uv *= mat2(cq, sq, -sq, cq);
            } else {
                vec2 dv = uv - 0.5;
                float d2 = dot(dv, dv);
                if (d2 > 1e-12) uv += dv * (inversesqrt(d2) * p);
            }

            if (!screenSpace) {
                uv = l2s(uv);
            }
            gl_FragColor = texture2DCv(inputImg.texture, uv);
        
    }
};
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
) {
    ShaderEnv env = { ac, _acP, { tex_inputImg, float2(1080, 1350) }, float4(0.0), _acP.parr, _acP.position, _acP.intensity, _acP.evolution, _acP.direction, _acP.scale, _acP.stretch, _acP.seed, _acP.singleAxis, _acP.screenSpace, _acP.octaves, _acP.offs, ac.screenNorm, ac.layerNorm, ac.screenSize, ac.previewSize, ac.layerSize, ac.layerCenter, ac.layerCenterNorm, ac.layerPivot, ac.velocity, ac.angularVelocity, ac.scaleVelocity, ac.pass, ac.layerToScreen, ac.screenToLayer };
    env.run();
    return env.gl_FragColor;
}
