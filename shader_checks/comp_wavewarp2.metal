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
    float phase;
    float a1d;
    float m1;
    float m2;
    float a2d;
    float damping;
    float dampingSpace;
    float dampingOrigin;
    bool screenSpace;
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
};

        
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
) {
    float4 gl_FragColor = float4(0.0);
    AC_ImageInfo inputImg = { tex_inputImg, float2(1080, 1350) };
    float phase = _acP.phase;
    float a1d = _acP.a1d;
    float m1 = _acP.m1;
    float m2 = _acP.m2;
    float a2d = _acP.a2d;
    float damping = _acP.damping;
    float dampingSpace = _acP.dampingSpace;
    float dampingOrigin = _acP.dampingOrigin;
    bool screenSpace = _acP.screenSpace;
    float2 acScreenNorm = ac.screenNorm; float2 acLayerNorm = ac.layerNorm; float2 acScreenSize = ac.screenSize; float2 acPreviewSize = ac.previewSize; float2 acLayerSize = ac.layerSize; float2 acLayerCenter = ac.layerCenter; float2 acLayerCenterNorm = ac.layerCenterNorm; float2 acLayerPivot = ac.layerPivot; float2 acVelocity = ac.velocity; float acAngularVelocity = ac.angularVelocity; float acScaleVelocity = ac.scaleVelocity; int32_t acPass = ac.pass; float4x4 acLayerToScreen = ac.layerToScreen; float4x4 acScreenToLayer = ac.screenToLayer;
    (void)acScreenNorm; (void)acLayerNorm; (void)acScreenSize; (void)acPreviewSize; (void)acLayerSize; (void)acLayerCenter; (void)acLayerCenterNorm; (void)acLayerPivot; (void)acVelocity; (void)acAngularVelocity; (void)acScaleVelocity; (void)acPass; (void)acLayerToScreen; (void)acScreenToLayer;

            if (abs(m2) < 1e-6) {
                gl_FragColor = texture2DCv(inputImg.texture, acScreenNorm);
                return gl_FragColor;
            }
            float a1 = a1d * 0.0174533;
            float a2 = (a1d + a2d) * 0.0174533;

            vec2 st = screenSpace ? acScreenNorm : acLayerNorm;
            vec2 raw_v = vec2(cos(a1), -sin(a1));
            float raw_p = dot(st, raw_v);

            float space_damp = 1.0;
            if (dampingSpace < 0.0) {
                space_damp = 1.0 + clamp(abs(raw_p - dampingOrigin), 0.0, 1.0) * dampingSpace;
            } else if (dampingSpace > 0.0) {
                space_damp = 1.0 - (1.0 - clamp(abs(raw_p - dampingOrigin), 0.0, 1.0)) * dampingSpace;
            }

            float p = raw_p * (m1 * space_damp);
            float ddist = abs(raw_p);

            float damp = 1.0;
            if (damping < 0.0) {
                damp = 1.0 + clamp(abs(ddist - dampingOrigin), 0.0, 1.0) * damping;
            } else if (damping > 0.0) {
                damp = 1.0 - (1.0 - clamp(abs(ddist - dampingOrigin), 0.0, 1.0)) * damping;
            }

            vec2 offs = vec2(cos(a2), -sin(a2)) * ((m2 * damp * 0.01) * sin(p + phase * 6.28318));
            gl_FragColor = texture2DCv(inputImg.texture, acScreenNorm + offs);
        
    return gl_FragColor;
}
