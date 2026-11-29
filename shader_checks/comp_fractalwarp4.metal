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
    float2 offs;
    float2 parr;
    float mag;
    float scale;
    float intensity;
    bool screenSpace;
    float octaves;
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
};

        float noise(vec2 st) {
            vec2 i = floor(st);
            vec2 f = fract(st);
            float base = dot(i, vec2(12.9898, 78.233));
            vec4 h = fract(sin(base + vec4(0.0, 12.9898, 78.233, 91.2228)) * 43758.5453123);
            vec2 u = f * f * (3.0 - 2.0 * f);
            return mix(mix(h.x, h.y, u.x), mix(h.z, h.w, u.x), u.y);
        }

        vec2 fbm2(vec2 st1, vec2 st2, vec2 parallax, int octaveCount, float intens) {
            vec2 val = vec2(0.0);
            float amplitude = 0.5;
            for (int i = 0; i < octaveCount; i++) {
                val += amplitude * vec2(noise(st1), noise(st2));
                st1 = st1 * 2.0 + parallax;
                st2 = st2 * 2.0 + parallax;
                amplitude *= intens;
            }
            return val;
        }

        vec4 shadeFragment(AC_FragShaderInput ac, AC_ShaderParams p, AC_ImageParams img) {
            if (abs(p.mag) < 1e-6) {
                return texture2DCv(img.inputImg.texture, ac.screenNorm);
            }
            vec2 st;
            if (p.screenSpace) {
                st = ac.screenNorm;
                st.x *= ac.screenSize.x / ac.screenSize.y;
            } else {
                st = ac.layerNorm;
                st.x *= ac.layerSize.x / ac.layerSize.y;
            }
            st += p.offs * vec2(-0.001, 0.001);
            vec2 parallax = p.parr * vec2(-0.005, 0.005);

            float s3 = 3.0 * p.scale;
            vec2 p1 = (st - vec2(0.5)) * s3 + vec2(0.5);
            vec2 p2 = (st + vec2(24.8, 12.4)) * s3 + vec2(0.5);
            vec2 d = fbm2(p1, p2, parallax, int(p.octaves), p.intensity);

            vec2 samplePt = (p.screenSpace ? ac.screenNorm : ac.layerNorm) + (d - vec2(0.5)) * p.mag;
            if (!p.screenSpace) {
                samplePt = (vec4(samplePt, 0.0, 1.0) * ac.layerToScreen).xy;
            }
            return texture2DCv(img.inputImg.texture, samplePt);
        }
    
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &p [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
) {
    AC_ImageParams img = { { tex_inputImg, float2(1080, 1350) } };
    return shadeFragment(ac, p, img);
}
