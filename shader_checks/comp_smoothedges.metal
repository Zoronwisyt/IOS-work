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
    float strength;
    bool maskToLayer;
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
    AC_ImageInfo hblur;
    AC_ImageInfo hstreak;
    AC_ImageInfo vstreak;
};
struct ShaderEnv {
    constant AC_FragShaderInput &ac;
    constant AC_ShaderParams &_acP;
    AC_ImageInfo inputImg;
    AC_ImageInfo hblur;
    AC_ImageInfo hstreak;
    AC_ImageInfo vstreak;
    float4 gl_FragColor;
    float strength;
    bool maskToLayer;
    float2 acScreenNorm; float2 acLayerNorm; float2 acScreenSize; float2 acPreviewSize; float2 acLayerSize; float2 acLayerCenter; float2 acLayerCenterNorm; float2 acLayerPivot; float2 acVelocity; float acAngularVelocity; float acScaleVelocity; int32_t acPass; float4x4 acLayerToScreen; float4x4 acScreenToLayer;

        vec4 xstreak() {
            float dist = strength * 0.05;
            int nSamples = int(clamp(dist * acScreenSize.x, 1.01, 100.01));
            if (nSamples <= 1) return vec4(0.0);
            float stepX = dist / float(nSamples - 1);
            float offset = -0.5 * dist + stepX;
            vec4 c = vec4(0.0);
            for (int i = 1; i < nSamples; i++) {
                if (offset >= 0.0 && c.a >= 0.999) break;
                vec4 tc = texture2DCv(acPass == 1 ? inputImg.texture : hstreak.texture, vec2(acScreenNorm.x + offset, acScreenNorm.y));
                if (offset < 0.0) {
                    c = c * (1.0 - tc.a) + tc;
                } else {
                    c = tc * (1.0 - c.a) + c;
                }
                offset += stepX;
            }
            return c;
        }

        vec4 ystreak() {
            float dist = strength * 0.05;
            int nSamples = int(clamp(dist * acScreenSize.y, 1.01, 100.01));
            if (nSamples <= 1) return vec4(0.0);
            float stepY = dist / float(nSamples - 1);
            float offset = -0.5 * dist + stepY;
            vec4 c = vec4(0.0);
            for (int i = 1; i < nSamples; i++) {
                if (offset >= 0.0 && c.a >= 0.999) break;
                vec4 tc = texture2DCv(acPass == 1 ? inputImg.texture : hstreak.texture, vec2(acScreenNorm.x, acScreenNorm.y + offset));
                if (offset < 0.0) {
                    c = c * (1.0 - tc.a) + tc;
                } else {
                    c = tc * (1.0 - c.a) + c;
                }
                offset += stepY;
            }
            return c;
        }

        vec4 composite(vec4 a, vec4 b) {
            return a * (1.0 - b.a) + b;
        }

        
    void run() {

            if (maskToLayer) {
                if (acPass == 1 || acPass == 2) {
                    gl_FragColor = vec4(0.0);
                } else {
                    vec4 blur = texture2DCv(hblur.texture, acScreenNorm.xy);
                    vec4 base = texture2DCv(inputImg.texture, acScreenNorm.xy);
                    float dd = 0.05 / ((1.0 + strength) * (1.0 + strength));
                    gl_FragColor = base * smoothstep(0.5 - dd, 0.5 + dd, blur.a);
                }
            } else if (acPass == 1 || acPass == 2) {
                vec4 base = texture2DCv(inputImg.texture, acScreenNorm);
                if (strength <= 0.0 || base.a >= 0.999) {
                    gl_FragColor = base;
                    return;
                }
                vec4 c1 = xstreak();
                vec4 c2 = ystreak();
                gl_FragColor = composite(composite(c1, c2), base);
            } else {
                vec4 blur = texture2DCv(hblur.texture, acScreenNorm);
                vec4 base = texture2DCv(vstreak.texture, acScreenNorm);
                float dd = 0.05 / ((1.0 + strength) * (1.0 + strength));
                gl_FragColor = base * smoothstep(0.5 - dd, 0.5 + dd, blur.a);
            }
        
    }
};
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
    , texture2d<half> tex_hblur [[texture(1)]]
    , texture2d<half> tex_hstreak [[texture(2)]]
    , texture2d<half> tex_vstreak [[texture(3)]]
) {
    ShaderEnv env = { ac, _acP, { tex_inputImg, float2(1080, 1350) }, { tex_hblur, float2(1080, 1350) }, { tex_hstreak, float2(1080, 1350) }, { tex_vstreak, float2(1080, 1350) }, float4(0.0), _acP.strength, _acP.maskToLayer, ac.screenNorm, ac.layerNorm, ac.screenSize, ac.previewSize, ac.layerSize, ac.layerCenter, ac.layerCenterNorm, ac.layerPivot, ac.velocity, ac.angularVelocity, ac.scaleVelocity, ac.pass, ac.layerToScreen, ac.screenToLayer };
    env.run();
    return env.gl_FragColor;
}
