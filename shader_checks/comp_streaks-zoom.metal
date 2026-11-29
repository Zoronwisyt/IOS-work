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
    float alpha;
    float bias;
    bool adaptive;
    int32_t rmode;
    int32_t gmode;
    int32_t bmode;
    int32_t amode;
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
    float alpha = _acP.alpha;
    float bias = _acP.bias;
    bool adaptive = _acP.adaptive;
    int32_t rmode = _acP.rmode;
    int32_t gmode = _acP.gmode;
    int32_t bmode = _acP.bmode;
    int32_t amode = _acP.amode;
    float2 acScreenNorm = ac.screenNorm; float2 acLayerNorm = ac.layerNorm; float2 acScreenSize = ac.screenSize; float2 acPreviewSize = ac.previewSize; float2 acLayerSize = ac.layerSize; float2 acLayerCenter = ac.layerCenter; float2 acLayerCenterNorm = ac.layerCenterNorm; float2 acLayerPivot = ac.layerPivot; float2 acVelocity = ac.velocity; float acAngularVelocity = ac.angularVelocity; float acScaleVelocity = ac.scaleVelocity; int32_t acPass = ac.pass; float4x4 acLayerToScreen = ac.layerToScreen; float4x4 acScreenToLayer = ac.screenToLayer;
    (void)acScreenNorm; (void)acLayerNorm; (void)acScreenSize; (void)acPreviewSize; (void)acLayerSize; (void)acLayerCenter; (void)acLayerCenterNorm; (void)acLayerPivot; (void)acVelocity; (void)acAngularVelocity; (void)acScaleVelocity; (void)acPass; (void)acLayerToScreen; (void)acScreenToLayer;

            vec4 originalColor = texture2DCv(inputImg.texture, acScreenNorm.xy);
            if (strength <= 0.0 || alpha <= 0.0) {
                gl_FragColor = originalColor;
                return gl_FragColor;
            }
            vec2 texelSize = 1.0 / getTexSize(inputImg.size);
            vec2 center = vec2(0.5 + centerPoint.x * 0.002, 0.5 - centerPoint.y * 0.002);
            vec2 v = acScreenNorm.xy - (vec4(center, 0.0, 1.0) * acLayerToScreen).xy;
            float vLenSq = dot(v, v);
            if (vLenSq < 1e-12) {
                gl_FragColor = originalColor;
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
                gl_FragColor = originalColor;
                return gl_FragColor;
            }

            vec2 vnorm = v * (inversesqrt(vLenSq) * speed) * texelSize;
            if (acScreenSize.y > acScreenSize.x) {
                vnorm.x *= acScreenSize.x / acScreenSize.y;
            } else {
                vnorm.y *= acScreenSize.y / acScreenSize.x;
            }
            vec2 stepVec = vnorm / float(nSamples - 1);
            vec2 coord = acScreenNorm.xy + vnorm * (0.5 + bias * 0.5) - stepVec;

            vec4 outColor = originalColor;
            outColor.rgb = outColor.a > 0.0 ? outColor.rgb / outColor.a : outColor.rgb;

            if (rmode == 1 && gmode == 1 && bmode == 1 && amode == 1) {
                for (int i = 1; i < nSamples; i++) {
                    vec4 c = texture2DCv(inputImg.texture, coord);
                    c.rgb = c.a > 0.0 ? c.rgb / c.a : c.rgb;
                    outColor = max(outColor, c);
                    coord -= stepVec;
                }
            } else if (rmode == 0 && gmode == 0 && bmode == 0 && amode == 0) {
                for (int i = 1; i < nSamples; i++) {
                    vec4 c = texture2DCv(inputImg.texture, coord);
                    c.rgb = c.a > 0.0 ? c.rgb / c.a : c.rgb;
                    outColor = min(outColor, c);
                    coord -= stepVec;
                }
            } else if (rmode == 3 && gmode == 3 && bmode == 3 && amode == 3) {
                for (int i = 1; i < nSamples; i++) {
                    vec4 c = texture2DCv(inputImg.texture, coord);
                    c.rgb = c.a > 0.0 ? c.rgb / c.a : c.rgb;
                    outColor += c;
                    coord -= stepVec;
                }
                outColor /= float(nSamples);
            } else {
                for (int i = 1; i < nSamples; i++) {
                    vec4 c = texture2DCv(inputImg.texture, coord);
                    c.rgb = c.a > 0.0 ? c.rgb / c.a : c.rgb;
                    float r = (rmode == 0) ? min(outColor.r, c.r) : ((rmode == 1) ? max(outColor.r, c.r) : ((rmode == 3) ? (outColor.r + c.r) : outColor.r));
                    float g = (gmode == 0) ? min(outColor.g, c.g) : ((gmode == 1) ? max(outColor.g, c.g) : ((gmode == 3) ? (outColor.g + c.g) : outColor.g));
                    float b = (bmode == 0) ? min(outColor.b, c.b) : ((bmode == 1) ? max(outColor.b, c.b) : ((bmode == 3) ? (outColor.b + c.b) : outColor.b));
                    float a = (amode == 0) ? min(outColor.a, c.a) : ((amode == 1) ? max(outColor.a, c.a) : ((amode == 3) ? (outColor.a + c.a) : outColor.a));
                    outColor = vec4(r, g, b, a);
                    coord -= stepVec;
                }
                outColor = outColor / vec4(
                    rmode == 3 ? float(nSamples) : 1.0,
                    gmode == 3 ? float(nSamples) : 1.0,
                    bmode == 3 ? float(nSamples) : 1.0,
                    amode == 3 ? float(nSamples) : 1.0
                );
            }
            outColor.rgb *= outColor.a;
            gl_FragColor = mix(originalColor, outColor, alpha);
        
    return gl_FragColor;
}
