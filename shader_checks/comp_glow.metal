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
    float radius;
    float alpha;
    float hardness;
    float4 color;
    int32_t blendMode;
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
    AC_ImageInfo comp;
    AC_ImageInfo xDistBuf;
};

        #define MULTISAMPLE 1.0
        #define MAX_RADIUS 16383.0

        vec2 encodeFloat(float v) {
            vec2 enc = fract(vec2(1.0, 255.0) * v);
            enc.x -= enc.y / 255.0;
            return enc;
        }

        float decodeFloat(vec2 v) {
            return dot(v, vec2(1.0, 1.0 / 255.0));
        }

        
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
    , texture2d<half> tex_comp [[texture(1)]]
    , texture2d<half> tex_xDistBuf [[texture(2)]]
) {
    float4 gl_FragColor = float4(0.0);
    AC_ImageInfo inputImg = { tex_inputImg, float2(1080, 1350) };
    AC_ImageInfo comp = { tex_comp, float2(1080, 1350) };
    AC_ImageInfo xDistBuf = { tex_xDistBuf, float2(1080, 1350) };
    float radius = _acP.radius;
    float alpha = _acP.alpha;
    float hardness = _acP.hardness;
    float4 color = _acP.color;
    int32_t blendMode = _acP.blendMode;
    float2 acScreenNorm = ac.screenNorm; float2 acLayerNorm = ac.layerNorm; float2 acScreenSize = ac.screenSize; float2 acPreviewSize = ac.previewSize; float2 acLayerSize = ac.layerSize; float2 acLayerCenter = ac.layerCenter; float2 acLayerCenterNorm = ac.layerCenterNorm; float2 acLayerPivot = ac.layerPivot; float2 acVelocity = ac.velocity; float acAngularVelocity = ac.angularVelocity; float acScaleVelocity = ac.scaleVelocity; int32_t acPass = ac.pass; float4x4 acLayerToScreen = ac.layerToScreen; float4x4 acScreenToLayer = ac.screenToLayer;
    (void)acScreenNorm; (void)acLayerNorm; (void)acScreenSize; (void)acPreviewSize; (void)acLayerSize; (void)acLayerCenter; (void)acLayerCenterNorm; (void)acLayerPivot; (void)acVelocity; (void)acAngularVelocity; (void)acScaleVelocity; (void)acPass; (void)acLayerToScreen; (void)acScreenToLayer;

            float radius2 = radius * length(inputImg.size) / 1448.15468787;
            if (radius2 < 0.5 || alpha <= 0.0) {
                gl_FragColor = texture2DCv(inputImg.texture, acScreenNorm.xy);
                return gl_FragColor;
            }

            float q = max(pow(radius2, 0.24), radius2 * 0.025);
            int halfN = max(1, int(radius2 / q));
            int from = -halfN;
            int to = halfN;

            vec2 imgSize = getTexSize(inputImg.size);
            float px = 1.0 / imgSize.x;
            float py = 1.0 / imgSize.y;

            if (acPass == 0) {
                float fallbackDist = radius2 * 2.0;
                float nearestOutside = fallbackDist;
                float nearestInside = fallbackDist;
                bool foundOut = false;
                bool foundIn = false;

                float a0 = texture2DCv(inputImg.texture, acScreenNorm.xy).a;
                if (a0 > 0.0) { nearestOutside = 0.0; foundOut = true; }
                if (a0 < 0.003) { nearestInside = 0.0; foundIn = true; }

                float stepU = q * px;
                for (int k = 1; k < to; k++) {
                    if (foundOut && foundIn) break;
                    float dist = float(k) * q;
                    float du = float(k) * stepU;
                    float aL = texture2DCv(inputImg.texture, vec2(acScreenNorm.x - du, acScreenNorm.y)).a;
                    float aR = texture2DCv(inputImg.texture, vec2(acScreenNorm.x + du, acScreenNorm.y)).a;
                    if (!foundOut && (aL > 0.0 || aR > 0.0)) { nearestOutside = dist; foundOut = true; }
                    if (!foundIn && (aL < 0.003 || aR < 0.003)) { nearestInside = dist; foundIn = true; }
                }
                if (!(foundOut && foundIn)) {
                    float dist = float(halfN) * q;
                    float aEnd = texture2DCv(inputImg.texture, vec2(acScreenNorm.x - float(halfN) * stepU, acScreenNorm.y)).a;
                    if (!foundOut && aEnd > 0.0) nearestOutside = dist;
                    if (!foundIn && aEnd < 0.003) nearestInside = dist;
                }

                gl_FragColor = vec4(encodeFloat(nearestOutside / MAX_RADIUS), encodeFloat(nearestInside / MAX_RADIUS));
            } else {
                float minOutSq = MAX_RADIUS * MAX_RADIUS;
                float minInSq = MAX_RADIUS * MAX_RADIUS;
                float stepV = q * py;
                float curV = acScreenNorm.y + float(from) * stepV;

                for (int i = from; i < to; i++) {
                    float y = float(i) * q;
                    float y2 = y * y;
                    if (y2 < minOutSq || y2 < minInSq) {
                        vec4 sampleVal = texture2DCv(xDistBuf.texture, vec2(acScreenNorm.x, curV));
                        float xOut = decodeFloat(sampleVal.rg) * MAX_RADIUS;
                        float xIn = decodeFloat(sampleVal.ba) * MAX_RADIUS;
                        minOutSq = min(minOutSq, xOut * xOut + y2);
                        minInSq = min(minInSq, xIn * xIn + y2);
                    }
                    curV += stepV;
                }

                float invR = 1.0 / radius2;
                float p = 0.5 + (sqrt(minInSq) - sqrt(minOutSq)) * invR;
                if (p <= 0.0001)
                    discard_fragment();

                vec4 original = texture2DCv(inputImg.texture, acScreenNorm.xy);
                vec4 blendColor;
                if (blendMode == 0) {
                    blendColor = vec4(color.rgb, 1.0);
                } else {
                    vec4 compColor = texture2DCv(comp.texture, acScreenNorm.xy);
                    if (blendMode == 1) {
                        blendColor = vec4(compColor.rgb * color.rgb, 1.0);
                    } else {
                        blendColor = vec4(1.0 - (1.0 - compColor.rgb) * (1.0 - color.rgb), 1.0);
                    }
                }

                vec4 outColor = mix(blendColor * alpha, vec4(0.0), smoothstep((1.0 - 1.5 * invR) * hardness, 1.0, 1.0 - p));
                vec4 result = (blendMode == 0) ? vec4(outColor.rgb, outColor.a * color.a) : outColor;
                gl_FragColor = original + result * (1.0 - original.a);
            }
        
    return gl_FragColor;
}
