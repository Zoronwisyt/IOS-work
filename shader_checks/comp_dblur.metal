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
    float angle;
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
};

        
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
) {
    float4 gl_FragColor = float4(0.0);
    AC_ImageInfo inputImg = { tex_inputImg, float2(1080, 1350) };
    float strength = _acP.strength;
    float angle = _acP.angle;
    float2 acScreenNorm = ac.screenNorm; float2 acLayerNorm = ac.layerNorm; float2 acScreenSize = ac.screenSize; float2 acPreviewSize = ac.previewSize; float2 acLayerSize = ac.layerSize; float2 acLayerCenter = ac.layerCenter; float2 acLayerCenterNorm = ac.layerCenterNorm; float2 acLayerPivot = ac.layerPivot; float2 acVelocity = ac.velocity; float acAngularVelocity = ac.angularVelocity; float acScaleVelocity = ac.scaleVelocity; int32_t acPass = ac.pass; float4x4 acLayerToScreen = ac.layerToScreen; float4x4 acScreenToLayer = ac.screenToLayer;
    (void)acScreenNorm; (void)acLayerNorm; (void)acScreenSize; (void)acPreviewSize; (void)acLayerSize; (void)acLayerCenter; (void)acLayerCenterNorm; (void)acLayerPivot; (void)acVelocity; (void)acAngularVelocity; (void)acScaleVelocity; (void)acPass; (void)acLayerToScreen; (void)acScreenToLayer;

            vec4 outColor = texture2DCv(inputImg.texture, acScreenNorm.xy);
            if (strength <= 0.0) {
                gl_FragColor = outColor;
                return gl_FragColor;
            }
            vec2 texSize = getTexSize(inputImg.size);
            float rad = angle * 0.0174533;
            vec2 velocity = vec2(cos(rad) * strength * (acScreenSize.y / acScreenSize.x), -sin(rad) * strength);
            float speed = length(velocity * texSize);
            int nSamples = int(clamp(speed, 1.01, 100.01));
            if (nSamples <= 1) {
                gl_FragColor = outColor;
                return gl_FragColor;
            }
            float invNm1 = 1.0 / float(nSamples - 1);
            vec2 stepVec = velocity * invNm1;
            vec2 origin = acScreenNorm.xy + velocity * 0.5;

            // Analytic [iMin, iMax] bounds where origin - stepVec * i is inside [0, 1]^2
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

            int iMin = int(ceil(tMin));
            int iMax = int(floor(tMax));
            if (iMin <= iMax) {
                if (speed <= 100.0) {
                    // Step <= 1 texel: hardware bilinear midpoint tap averages pairs losslessly
                    vec2 coord = origin - stepVec * (float(iMin) + 0.5);
                    vec2 step2 = stepVec * 2.0;
                    int i = iMin;
                    for (; i + 1 <= iMax; i += 2) {
                        outColor += 2.0 * texture2DCv(inputImg.texture, coord);
                        coord -= step2;
                    }
                    if (i <= iMax) {
                        outColor += texture2DCv(inputImg.texture, origin - stepVec * float(i));
                    }
                } else {
                    vec2 coord = origin - stepVec * float(iMin);
                    for (int i = iMin; i <= iMax; i++) {
                        outColor += texture2DCv(inputImg.texture, coord);
                        coord -= stepVec;
                    }
                }
            }
            gl_FragColor = outColor / float(nSamples);
        
    return gl_FragColor;
}
