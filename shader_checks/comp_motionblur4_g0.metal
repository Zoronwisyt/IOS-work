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
    float tune;
    bool usePos;
    bool useScale;
    bool useAngle;
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
};

        
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
) {
    float4 gl_FragColor = float4(0.0);
    AC_ImageInfo inputImg = { tex_inputImg, float2(1080, 1350) };
    float tune = _acP.tune;
    bool usePos = _acP.usePos;
    bool useScale = _acP.useScale;
    bool useAngle = _acP.useAngle;
    float2 acScreenNorm = ac.screenNorm; float2 acLayerNorm = ac.layerNorm; float2 acScreenSize = ac.screenSize; float2 acPreviewSize = ac.previewSize; float2 acLayerSize = ac.layerSize; float2 acLayerCenter = ac.layerCenter; float2 acLayerCenterNorm = ac.layerCenterNorm; float2 acLayerPivot = ac.layerPivot; float2 acVelocity = ac.velocity; float acAngularVelocity = ac.angularVelocity; float acScaleVelocity = ac.scaleVelocity; int32_t acPass = ac.pass; float4x4 acLayerToScreen = ac.layerToScreen; float4x4 acScreenToLayer = ac.screenToLayer;
    (void)acScreenNorm; (void)acLayerNorm; (void)acScreenSize; (void)acPreviewSize; (void)acLayerSize; (void)acLayerCenter; (void)acLayerCenterNorm; (void)acLayerPivot; (void)acVelocity; (void)acAngularVelocity; (void)acScaleVelocity; (void)acPass; (void)acLayerToScreen; (void)acScreenToLayer;

            vec4 outColor = texture2DCv(inputImg.texture, acScreenNorm.xy);
            float angle = abs(acAngularVelocity * tune);
            if (angle < 1e-5) {
                gl_FragColor = outColor;
                return gl_FragColor;
            }
            float cx = 0.5 + acLayerPivot.x / acLayerSize.x;
            float cy = 0.5 - acLayerPivot.y / acLayerSize.y;
            vec2 image_size = getTexSize(inputImg.size);
            float aspectY = image_size.y / image_size.x;
            float invAspectY = image_size.x / image_size.y;
            float maxF = max(acScreenSize.x, acScreenSize.y);
            vec2 center = (vec4(cx, cy, 0.0, 1.0) * acLayerToScreen).xy;
            vec2 v = acScreenNorm.xy - center;
            v.y *= aspectY;
            float r = length(v);
            float a = angle * 0.0174533;
            float speed = (r * a) * maxF;
            int nSamples = int(clamp(speed, 1.01, 100.01));
            if (nSamples <= 1) {
                gl_FragColor = outColor;
                return gl_FragColor;
            }
            float amin = a * 0.5;
            float dAngle = a / float(nSamples);
            float ang0 = -amin + dAngle;
            float s0 = sin(ang0);
            float c0 = cos(ang0);
            float ds = sin(dAngle);
            float dc = cos(dAngle);
            vec2 cur = vec2(v.x * c0 - v.y * s0, v.x * s0 + v.y * c0);
            for (int i = 1; i < nSamples; i++) {
                outColor += texture2DCv(inputImg.texture, center + vec2(cur.x, cur.y * invAspectY));
                cur = vec2(cur.x * dc - cur.y * ds, cur.x * ds + cur.y * dc);
            }
            gl_FragColor = outColor / float(nSamples);
        
    return gl_FragColor;
}
