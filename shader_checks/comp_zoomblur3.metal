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
    float2 centerPoint;
    float strength;
    bool adaptive;
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
};

        
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
) {
    float4 gl_FragColor = float4(0.0);
    AC_ImageInfo inputImg = { tex_inputImg, float2(1080, 1350) };
    float2 centerPoint = _acP.centerPoint;
    float strength = _acP.strength;
    bool adaptive = _acP.adaptive;
    float2 acScreenNorm = ac.screenNorm; float2 acLayerNorm = ac.layerNorm; float2 acScreenSize = ac.screenSize; float2 acPreviewSize = ac.previewSize; float2 acLayerSize = ac.layerSize; float2 acLayerCenter = ac.layerCenter; float2 acLayerCenterNorm = ac.layerCenterNorm; float2 acLayerPivot = ac.layerPivot; float2 acVelocity = ac.velocity; float acAngularVelocity = ac.angularVelocity; float acScaleVelocity = ac.scaleVelocity; int32_t acPass = ac.pass; float4x4 acLayerToScreen = ac.layerToScreen; float4x4 acScreenToLayer = ac.screenToLayer;
    (void)acScreenNorm; (void)acLayerNorm; (void)acScreenSize; (void)acPreviewSize; (void)acLayerSize; (void)acLayerCenter; (void)acLayerCenterNorm; (void)acLayerPivot; (void)acVelocity; (void)acAngularVelocity; (void)acScaleVelocity; (void)acPass; (void)acLayerToScreen; (void)acScreenToLayer;

            vec4 outColor = texture2DCv(inputImg.texture, acScreenNorm.xy);
            if (strength <= 0.0) {
                gl_FragColor = outColor;
                return gl_FragColor;
            }
            vec2 texelSize = 1.0 / getTexSize(inputImg.size);
            vec2 center = vec2(0.5 + centerPoint.x * 0.002, 0.5 - centerPoint.y * 0.002);
            vec2 v = acScreenNorm.xy - (vec4(center, 0.0, 1.0) * acLayerToScreen).xy;
            float vLenSq = dot(v, v);
            if (vLenSq < 1e-12) {
                gl_FragColor = outColor;
                return gl_FragColor;
            }
            float speed = length(strength * 0.5 / texelSize);
            float dCenter = length(acLayerNorm.xy - center);
            if (adaptive)
                speed *= dCenter;
            else
                speed *= smoothstep(0.0, length(texelSize) * 5.0, dCenter);
            int nSamples = int(clamp(speed, 1.01, 100.01));
            if (nSamples <= 1) {
                gl_FragColor = outColor;
                return gl_FragColor;
            }

            vec2 vnorm = v * (inversesqrt(vLenSq) * speed) * texelSize;
            if (acScreenSize.y > acScreenSize.x) {
                vnorm.x *= acScreenSize.x / acScreenSize.y;
            } else {
                vnorm.y *= acScreenSize.y / acScreenSize.x;
            }

            vec2 stepVec = vnorm / float(nSamples - 1);
            vec2 origin = acScreenNorm.xy + vnorm * 0.5;
            if (speed <= 100.0) {
                vec2 coord = origin - stepVec * 1.5;
                vec2 step2 = stepVec * 2.0;
                int i = 1;
                for (; i + 1 < nSamples; i += 2) {
                    outColor += 2.0 * texture2DCv(inputImg.texture, coord);
                    coord -= step2;
                }
                if (i < nSamples) {
                    outColor += texture2DCv(inputImg.texture, origin - stepVec * float(i));
                }
            } else {
                vec2 coord = origin - stepVec;
                for (int i = 1; i < nSamples; i++) {
                    outColor += texture2DCv(inputImg.texture, coord);
                    coord -= stepVec;
                }
            }
            gl_FragColor = outColor / float(nSamples);
        
    return gl_FragColor;
}
