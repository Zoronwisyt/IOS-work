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
    float radius;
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
    float radius = _acP.radius;
    float2 acScreenNorm = ac.screenNorm; float2 acLayerNorm = ac.layerNorm; float2 acScreenSize = ac.screenSize; float2 acPreviewSize = ac.previewSize; float2 acLayerSize = ac.layerSize; float2 acLayerCenter = ac.layerCenter; float2 acLayerCenterNorm = ac.layerCenterNorm; float2 acLayerPivot = ac.layerPivot; float2 acVelocity = ac.velocity; float acAngularVelocity = ac.angularVelocity; float acScaleVelocity = ac.scaleVelocity; int32_t acPass = ac.pass; float4x4 acLayerToScreen = ac.layerToScreen; float4x4 acScreenToLayer = ac.screenToLayer;
    (void)acScreenNorm; (void)acLayerNorm; (void)acScreenSize; (void)acPreviewSize; (void)acLayerSize; (void)acLayerCenter; (void)acLayerCenterNorm; (void)acLayerPivot; (void)acVelocity; (void)acAngularVelocity; (void)acScaleVelocity; (void)acPass; (void)acLayerToScreen; (void)acScreenToLayer;

            if (radius <= 0.0 || abs(strength) < 1e-6) {
                gl_FragColor = texture2DCv(inputImg.texture, acScreenNorm);
                return gl_FragColor;
            }
            vec2 CENTER = centerPoint * vec2(-1.0, 1.0);
            vec2 diff1 = acLayerCenter - CENTER;
            diff1.y = acScreenSize.y - diff1.y;
            vec2 diff = diff1 / acScreenSize;

            vec2 UV = acScreenNorm - diff;
            vec2 convRate = vec2(1.0, 1.0);
            vec2 invConvRate = vec2(1.0, 1.0);
            if (acScreenSize.y > acScreenSize.x) {
                convRate.y = acScreenSize.y / acScreenSize.x;
                invConvRate.y = acScreenSize.x / acScreenSize.y;
            } else {
                convRate.x = acScreenSize.x / acScreenSize.y;
                invConvRate.x = acScreenSize.y / acScreenSize.x;
            }
            UV *= convRate;

            float distSq = dot(UV, UV);
            if (distSq < radius * radius) {
                float Dist = sqrt(distSq);
                float Percent = (radius - Dist) / radius;
                float A = (strength <= 0.5) ? (strength * 2.0) : (2.0 - strength * 2.0);
                float Theta = Percent * Percent * A * 25.13272;
                float S = sin(Theta);
                float C = cos(Theta);
                UV = vec2(UV.x * C - UV.y * S, UV.x * S + UV.y * C);
            }

            UV = UV * invConvRate + diff;
            gl_FragColor = texture2DCv(inputImg.texture, UV);
        
    return gl_FragColor;
}
