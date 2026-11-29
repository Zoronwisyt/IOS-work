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
    float size;
    float angle;
    float4 color;
    float alpha;
    float solidity;
    float fill;
    float fade;
    int32_t fadeType;
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
};

        float projectAndClampDist(vec2 a, vec2 b) {
            return clamp(dot(a, b) / max(dot(b, b), 1e-12), 0.0, 1.0);
        }

        
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
) {
    float4 gl_FragColor = float4(0.0);
    AC_ImageInfo inputImg = { tex_inputImg, float2(1080, 1350) };
    float size = _acP.size;
    float angle = _acP.angle;
    float4 color = _acP.color;
    float alpha = _acP.alpha;
    float solidity = _acP.solidity;
    float fill = _acP.fill;
    float fade = _acP.fade;
    int32_t fadeType = _acP.fadeType;
    float2 acScreenNorm = ac.screenNorm; float2 acLayerNorm = ac.layerNorm; float2 acScreenSize = ac.screenSize; float2 acPreviewSize = ac.previewSize; float2 acLayerSize = ac.layerSize; float2 acLayerCenter = ac.layerCenter; float2 acLayerCenterNorm = ac.layerCenterNorm; float2 acLayerPivot = ac.layerPivot; float2 acVelocity = ac.velocity; float acAngularVelocity = ac.angularVelocity; float acScaleVelocity = ac.scaleVelocity; int32_t acPass = ac.pass; float4x4 acLayerToScreen = ac.layerToScreen; float4x4 acScreenToLayer = ac.screenToLayer;
    (void)acScreenNorm; (void)acLayerNorm; (void)acScreenSize; (void)acPreviewSize; (void)acLayerSize; (void)acLayerCenter; (void)acLayerCenterNorm; (void)acLayerPivot; (void)acVelocity; (void)acAngularVelocity; (void)acScaleVelocity; (void)acPass; (void)acLayerToScreen; (void)acScreenToLayer;

            vec4 baseColor = texture2DCv(inputImg.texture, acScreenNorm.xy);
            float fgMix = baseColor.a * fill;
            if (fgMix >= 0.999 || size <= 0.0 || alpha <= 0.0) {
                gl_FragColor = mix(vec4(0.0), baseColor, fgMix);
                return gl_FragColor;
            }
            vec2 texSize = getTexSize(inputImg.size);
            float rad = angle * 0.0174533;
            vec2 velocity = vec2(cos(rad) * size, -sin(rad) * size);
            if (acScreenSize.y > acScreenSize.x) {
                velocity.y *= acScreenSize.x / acScreenSize.y;
            } else {
                velocity.x *= acScreenSize.y / acScreenSize.x;
            }
            float speed = length(velocity * texSize);
            int nSamples = int(clamp(speed, 1.01, 500.01));
            if (nSamples <= 1) {
                gl_FragColor = mix(vec4(0.0), baseColor, fgMix);
                return gl_FragColor;
            }

            vec2 stepVec = velocity / float(nSamples - 1);
            vec2 origin = acScreenNorm.xy;

            float tMin = 1.0;
            float tMax = float(nSamples - 1);
            if (abs(stepVec.x) > 1e-7) {
                float tx0 = origin.x / stepVec.x;
                float tx1 = (origin.x - 1.0) / stepVec.x;
                tMin = max(tMin, min(tx0, tx1));
                tMax = min(tMax, max(tx0, tx1));
            } else if (origin.x < 0.0 || origin.x > 1.0) {
                tMax = 0.0;
            }
            if (abs(stepVec.y) > 1e-7) {
                float ty0 = origin.y / stepVec.y;
                float ty1 = (origin.y - 1.0) / stepVec.y;
                tMin = max(tMin, min(ty0, ty1));
                tMax = min(tMax, max(ty0, ty1));
            } else if (origin.y < 0.0 || origin.y > 1.0) {
                tMax = 0.0;
            }

            float maxAlpha = 0.0;
            float accumAlpha = 0.0;
            int minDist = nSamples;
            int iMin = int(ceil(tMin));
            int iMax = int(floor(tMax));

            if (iMin <= iMax) {
                vec2 coord = origin - stepVec * float(iMin);
                float solQuarter = solidity * 0.25;
                bool fullSolid = (solidity >= 0.999);
                for (int i = iMin; i <= iMax; i++) {
                    float sampAlpha = texture2DCv(inputImg.texture, coord).a;
                    if (sampAlpha > 0.0) {
                        maxAlpha = max(maxAlpha, sampAlpha);
                        if (sampAlpha > 0.5 && minDist == nSamples) {
                            minDist = i;
                        }
                        if (!fullSolid) {
                            float adjAlpha = sampAlpha * solQuarter;
                            accumAlpha = adjAlpha + accumAlpha * (1.0 - adjAlpha);
                        } else if (maxAlpha >= 0.999 && minDist < nSamples) {
                            break;
                        }
                    }
                    coord -= stepVec;
                }
            }

            float resultAlpha = mix(accumAlpha, maxAlpha, solidity);
            float dist = 0.0;
            if (fadeType == 0) {
                dist = float(minDist) / float(nSamples);
            } else if (fadeType == 1) {
                dist = projectAndClampDist(acScreenNorm - acLayerCenterNorm, velocity);
            } else if (fadeType == 2) {
                dist = abs((acScreenNorm - acLayerCenterNorm).x) / max(abs(velocity.x), 1e-7);
            } else if (fadeType == 3) {
                dist = abs((acScreenNorm - acLayerCenterNorm).y) / max(abs(velocity.y), 1e-7);
            }
            gl_FragColor = mix(color * alpha * (1.0 - dist * fade) * resultAlpha, baseColor, fgMix);
        
    return gl_FragColor;
}
