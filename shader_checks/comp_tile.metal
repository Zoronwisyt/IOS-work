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
    float scale;
    float phase;
    bool mirror;
    bool vertoffs;
    float angle;
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
};
struct ShaderEnv {
    constant AC_FragShaderInput &ac;
    constant AC_ShaderParams &_acP;
    AC_ImageInfo inputImg;
    float4 gl_FragColor;
    float scale;
    float phase;
    bool mirror;
    bool vertoffs;
    float angle;
    float2 acScreenNorm; float2 acLayerNorm; float2 acScreenSize; float2 acPreviewSize; float2 acLayerSize; float2 acLayerCenter; float2 acLayerCenterNorm; float2 acLayerPivot; float2 acVelocity; float acAngularVelocity; float acScaleVelocity; int32_t acPass; float4x4 acLayerToScreen; float4x4 acScreenToLayer;

        vec2 tileL2S(vec2 v) {
            vec4 p = vec4(v, 0.0, 1.0) * acLayerToScreen;
            return (abs(_acP.w) > 1e-4) ? (_acP.xy / _acP.w) : _acP.xy;
        }

        vec2 tileS2L(vec2 v) {
            vec4 p = vec4(v, 0.0, 1.0) * acScreenToLayer;
            return (abs(_acP.w) > 1e-4) ? (_acP.xy / _acP.w) : _acP.xy;
        }

        vec2 tileTransform(vec2 coord, vec2 invScale, bool doRot, mat2 rot, float aspect, float invAspect) {
            vec2 tiledCoord = coord;
            if (abs(phase) >= 1e-6) {
                if (vertoffs) {
                    tiledCoord.y += step(1.0, mod(tiledCoord.x, 2.0)) * phase;
                } else {
                    tiledCoord.x += step(1.0, mod(tiledCoord.y, 2.0)) * phase;
                }
            }
            if (mirror) {
                tiledCoord = abs(mod(tiledCoord - vec2(1.0), vec2(2.0)) - vec2(1.0));
            } else {
                tiledCoord = mod(tiledCoord, vec2(1.0));
            }
            vec2 scaledCoord = (tiledCoord - vec2(0.5)) * invScale;
            if (doRot) {
                scaledCoord.x *= aspect;
                scaledCoord *= rot;
                scaledCoord.x *= invAspect;
            }
            return scaledCoord + vec2(0.5);
        }

        
    void run() {

            vec2 pixelSize = 1.0 / getTexSize(inputImg.size);
            vec2 invScale = 1.0 / (scale + pixelSize * 4.0);
            bool doRot = (abs(angle) >= 1e-5);
            mat2 rot = mat2(1.0, 0.0, 0.0, 1.0);
            float aspect = 1.0;
            float invAspect = 1.0;
            if (doRot) {
                float a = angle * 0.0174533;
                float ca = cos(a);
                float sa = sin(a);
                rot = mat2(ca, -sa, sa, ca);
                aspect = acLayerSize.x / acLayerSize.y;
                invAspect = acLayerSize.y / acLayerSize.x;
            }

            vec2 c0 = tileS2L(vec2(0.0, 0.0));
            vec2 c1 = tileS2L(vec2(1.0, 0.0));
            vec2 c2 = tileS2L(vec2(0.0, 1.0));
            vec2 c3 = tileS2L(vec2(1.0, 1.0));
            vec2 scrMin = min(min(c0, c1), min(c2, c3));
            vec2 scrMax = max(max(c0, c1), max(c2, c3));
            vec2 visMin = clamp(scrMin, vec2(0.0), vec2(1.0));
            vec2 visMax = clamp(scrMax, vec2(0.0), vec2(1.0));
            vec2 visSize = visMax - visMin;

            bool clippedX = (visMin.x > 0.002 || visMax.x < 0.998);
            bool clippedY = (visMin.y > 0.002 || visMax.y < 0.998);
            bool useVisWrap = false;

            if ((clippedX || clippedY) && visSize.x > 1e-4 && visSize.y > 1e-4) {
                float probeA = 0.0;
                if (visMin.x > 0.002) {
                    float px = visMin.x - min(visMin.x * 0.5, 0.02);
                    probeA = texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.50)))).a;
                    if (probeA < 0.001) probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.25)))).a);
                    if (probeA < 0.001) probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.75)))).a);
                } else if (visMax.x < 0.998) {
                    float px = visMax.x + min((1.0 - visMax.x) * 0.5, 0.02);
                    probeA = texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.50)))).a;
                    if (probeA < 0.001) probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.25)))).a);
                    if (probeA < 0.001) probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.75)))).a);
                }
                if (probeA < 0.001) {
                    if (visMin.y > 0.002) {
                        float py = visMin.y - min(visMin.y * 0.5, 0.02);
                        probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.50), py))).a);
                        if (probeA < 0.001) probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.25), py))).a);
                        if (probeA < 0.001) probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.75), py))).a);
                    } else if (visMax.y < 0.998) {
                        float py = visMax.y + min((1.0 - visMax.y) * 0.5, 0.02);
                        probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.50), py))).a);
                        if (probeA < 0.001) probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.25), py))).a);
                        if (probeA < 0.001) probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.75), py))).a);
                    }
                }
                useVisWrap = (probeA < 0.001);
            }

            if (useVisWrap) {
                vec2 visCoord = (acLayerNorm - visMin) / visSize;
                vec2 scaledVis = tileTransform(visCoord, invScale, doRot, rot, aspect, invAspect);
                vec2 fbLayer = mix(visMin, visMax, clamp(scaledVis, vec2(0.0), vec2(1.0)));
                vec2 fbUV = clamp(tileL2S(fbLayer), pixelSize, vec2(1.0) - pixelSize);
                gl_FragColor = texture2DCv(inputImg.texture, fbUV);
                return;
            }

            vec2 scaledCoord = tileTransform(acLayerNorm, invScale, doRot, rot, aspect, invAspect);
            vec2 sampleUV = tileL2S(scaledCoord);
            vec4 col = texture2DCv(inputImg.texture, sampleUV);

            if (col.a < 0.001 && (sampleUV.x < 0.0 || sampleUV.x > 1.0 || sampleUV.y < 0.0 || sampleUV.y > 1.0) && visSize.x > 1e-4 && visSize.y > 1e-4) {
                vec2 visCoord = (acLayerNorm - visMin) / visSize;
                vec2 scaledVis = tileTransform(visCoord, invScale, doRot, rot, aspect, invAspect);
                vec2 fbLayer = mix(visMin, visMax, clamp(scaledVis, vec2(0.0), vec2(1.0)));
                vec2 fbUV = clamp(tileL2S(fbLayer), pixelSize, vec2(1.0) - pixelSize);
                col = texture2DCv(inputImg.texture, fbUV);
            }

            gl_FragColor = col;
        
    }
};
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
) {
    ShaderEnv env = { ac, _acP, { tex_inputImg, float2(1080, 1350) }, float4(0.0), _acP.scale, _acP.phase, _acP.mirror, _acP.vertoffs, _acP.angle, ac.screenNorm, ac.layerNorm, ac.screenSize, ac.previewSize, ac.layerSize, ac.layerCenter, ac.layerCenterNorm, ac.layerPivot, ac.velocity, ac.angularVelocity, ac.scaleVelocity, ac.pass, ac.layerToScreen, ac.screenToLayer };
    env.run();
    return env.gl_FragColor;
}
