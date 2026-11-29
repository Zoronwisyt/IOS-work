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
    AC_ImageInfo downImg;
    AC_ImageInfo hblur;
    AC_ImageInfo vblur;
};

        vec4 blurInternal(AC_ImageInfo image, vec2 texOffset, vec2 st, float numBlurPixelsPerSide)
        {
            const float PI = 3.14159265;
            float adjSigma = numBlurPixelsPerSide / 2.14596602;
            float g0 = 1.0 / (sqrt(2.0 * PI) * adjSigma);
            float gy = exp(-0.5 / (adjSigma * adjSigma));
            float gz = gy * gy;

            vec4 avgValue = texture2DCv(image.texture, st).rgba * g0;
            float coefficientSum = g0;
            float gx = g0;

            for (float i = 1.0; i <= numBlurPixelsPerSide; i += 2.0) {
                gx *= gy;
                gy *= gz;
                float weight0 = gx;
                gx *= gy;
                gy *= gz;
                float weight1 = gx;
                float weightL = weight0 + weight1;
                coefficientSum += 2.0 * weightL;
                float offsetL = i + weight1 / weightL;
                vec2 delta = offsetL * texOffset;
                vec2 stL = clamp(st - delta, vec2(0.0), vec2(1.0));
                vec2 stR = clamp(st + delta, vec2(0.0), vec2(1.0));
                avgValue += (texture2DCv(image.texture, stL) + texture2DCv(image.texture, stR)) * weightL;
            }

            return avgValue / coefficientSum;
        }
        
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
    , texture2d<half> tex_downImg [[texture(1)]]
    , texture2d<half> tex_hblur [[texture(2)]]
    , texture2d<half> tex_vblur [[texture(3)]]
) {
    float4 gl_FragColor = float4(0.0);
    AC_ImageInfo inputImg = { tex_inputImg, float2(1080, 1350) };
    AC_ImageInfo downImg = { tex_downImg, float2(1080, 1350) };
    AC_ImageInfo hblur = { tex_hblur, float2(1080, 1350) };
    AC_ImageInfo vblur = { tex_vblur, float2(1080, 1350) };
    float strength = _acP.strength;
    float2 acScreenNorm = ac.screenNorm; float2 acLayerNorm = ac.layerNorm; float2 acScreenSize = ac.screenSize; float2 acPreviewSize = ac.previewSize; float2 acLayerSize = ac.layerSize; float2 acLayerCenter = ac.layerCenter; float2 acLayerCenterNorm = ac.layerCenterNorm; float2 acLayerPivot = ac.layerPivot; float2 acVelocity = ac.velocity; float acAngularVelocity = ac.angularVelocity; float acScaleVelocity = ac.scaleVelocity; int32_t acPass = ac.pass; float4x4 acLayerToScreen = ac.layerToScreen; float4x4 acScreenToLayer = ac.screenToLayer;
    (void)acScreenNorm; (void)acLayerNorm; (void)acScreenSize; (void)acPreviewSize; (void)acLayerSize; (void)acLayerCenter; (void)acLayerCenterNorm; (void)acLayerPivot; (void)acVelocity; (void)acAngularVelocity; (void)acScaleVelocity; (void)acPass; (void)acLayerToScreen; (void)acScreenToLayer;

            if (acPass == 0) {
                if (strength <= 0.0) {
                    gl_FragColor = vec4(0.0);
                    return gl_FragColor;
                }
                gl_FragColor = texture2DCv(inputImg.texture, acScreenNorm.xy);
            } else if (acPass == 1) {
                if (strength <= 0.0) {
                    gl_FragColor = vec4(0.0);
                    return gl_FragColor;
                }
                float kernelSize = strength * 0.0475 * length(acPreviewSize);
                vec2 texOffset = vec2(1.0 / downImg.size.x, 0.0);
                gl_FragColor = blurInternal(downImg, texOffset, acScreenNorm.xy, kernelSize);
            } else if (acPass == 2) {
                if (strength <= 0.0) {
                    gl_FragColor = texture2DCv(inputImg.texture, acScreenNorm.xy);
                    return gl_FragColor;
                }
                float kernelSize = strength * 0.0475 * length(acPreviewSize);
                vec2 texOffset = vec2(0.0, 1.0 / hblur.size.y);
                gl_FragColor = blurInternal(hblur, texOffset, acScreenNorm.xy, kernelSize);
            } else {
                gl_FragColor = texture2DCv(vblur.texture, acScreenNorm.xy);
            }
        
    return gl_FragColor;
}
