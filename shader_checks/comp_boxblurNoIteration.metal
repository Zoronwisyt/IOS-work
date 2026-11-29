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
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
    AC_ImageInfo hblur;
};

        
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
    , texture2d<half> tex_hblur [[texture(1)]]
) {
    float4 gl_FragColor = float4(0.0);
    AC_ImageInfo inputImg = { tex_inputImg, float2(1080, 1350) };
    AC_ImageInfo hblur = { tex_hblur, float2(1080, 1350) };
    float strength = _acP.strength;
    float2 acScreenNorm = ac.screenNorm; float2 acLayerNorm = ac.layerNorm; float2 acScreenSize = ac.screenSize; float2 acPreviewSize = ac.previewSize; float2 acLayerSize = ac.layerSize; float2 acLayerCenter = ac.layerCenter; float2 acLayerCenterNorm = ac.layerCenterNorm; float2 acLayerPivot = ac.layerPivot; float2 acVelocity = ac.velocity; float acAngularVelocity = ac.angularVelocity; float acScaleVelocity = ac.scaleVelocity; int32_t acPass = ac.pass; float4x4 acLayerToScreen = ac.layerToScreen; float4x4 acScreenToLayer = ac.screenToLayer;
    (void)acScreenNorm; (void)acLayerNorm; (void)acScreenSize; (void)acPreviewSize; (void)acLayerSize; (void)acLayerCenter; (void)acLayerCenterNorm; (void)acLayerPivot; (void)acVelocity; (void)acAngularVelocity; (void)acScaleVelocity; (void)acPass; (void)acLayerToScreen; (void)acScreenToLayer;

            if (acPass == 0) {
                vec4 outColor = texture2DCv(inputImg.texture, acScreenNorm.xy);
                if (strength <= 0.0) {
                    gl_FragColor = outColor;
                    return gl_FragColor;
                }
                float actualStrength = strength * 0.25;
                float speed = actualStrength * getTexSize(inputImg.size).x;
                int nSamples = int(clamp(speed, 1.01, 100.01));
                if (nSamples <= 1) {
                    gl_FragColor = outColor;
                    return gl_FragColor;
                }
                float stepX = actualStrength / float(nSamples - 1);
                float startX = acScreenNorm.x + actualStrength * 0.5;
                if (speed <= 100.0) {
                    float cx = startX - stepX * 1.5;
                    float step2 = stepX * 2.0;
                    int i = 1;
                    for (; i + 1 < nSamples; i += 2) {
                        outColor += 2.0 * texture2DCv(inputImg.texture, vec2(cx, acScreenNorm.y));
                        cx -= step2;
                    }
                    if (i < nSamples) {
                        outColor += texture2DCv(inputImg.texture, vec2(startX - stepX * float(i), acScreenNorm.y));
                    }
                } else {
                    float cx = startX - stepX;
                    for (int i = 1; i < nSamples; i++) {
                        outColor += texture2DCv(inputImg.texture, vec2(cx, acScreenNorm.y));
                        cx -= stepX;
                    }
                }
                gl_FragColor = outColor / float(nSamples);
            } else {
                vec4 outColor = texture2DCv(hblur.texture, acScreenNorm.xy);
                if (strength <= 0.0) {
                    gl_FragColor = outColor;
                    return gl_FragColor;
                }
                float actualStrength = strength * 0.25;
                float speed = actualStrength * getTexSize(inputImg.size).y;
                int nSamples = int(clamp(speed, 1.01, 100.01));
                if (nSamples <= 1) {
                    gl_FragColor = outColor;
                    return gl_FragColor;
                }
                float stepY = -actualStrength / float(nSamples - 1);
                float startY = acScreenNorm.y - actualStrength * 0.5;
                if (speed <= 100.0) {
                    float cy = startY - stepY * 1.5;
                    float step2 = stepY * 2.0;
                    int i = 1;
                    for (; i + 1 < nSamples; i += 2) {
                        outColor += 2.0 * texture2DCv(hblur.texture, vec2(acScreenNorm.x, cy));
                        cy -= step2;
                    }
                    if (i < nSamples) {
                        outColor += texture2DCv(hblur.texture, vec2(acScreenNorm.x, startY - stepY * float(i)));
                    }
                } else {
                    float cy = startY - stepY;
                    for (int i = 1; i < nSamples; i++) {
                        outColor += texture2DCv(hblur.texture, vec2(acScreenNorm.x, cy));
                        cy -= stepY;
                    }
                }
                gl_FragColor = outColor / float(nSamples);
            }
        
    return gl_FragColor;
}
