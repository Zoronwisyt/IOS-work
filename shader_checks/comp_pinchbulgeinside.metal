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
    float feather;
    bool gaussian;
};
struct AC_ImageParams {
    AC_ImageInfo inputImg;
};
struct ShaderEnv {
    constant AC_FragShaderInput &ac;
    constant AC_ShaderParams &_acP;
    AC_ImageInfo inputImg;
    float4 gl_FragColor;
    float2 centerPoint;
    float strength;
    float radius;
    float feather;
    bool gaussian;
    float2 acScreenNorm; float2 acLayerNorm; float2 acScreenSize; float2 acPreviewSize; float2 acLayerSize; float2 acLayerCenter; float2 acLayerCenterNorm; float2 acLayerPivot; float2 acVelocity; float acAngularVelocity; float acScaleVelocity; int32_t acPass; float4x4 acLayerToScreen; float4x4 acScreenToLayer;

        #define l2s(v) ((vec4(v, 0.0, 1.0) * acLayerToScreen).xy)

        float gsmooth(float low, float high, float value) {
            float p = clamp((value - low) / (high - low), 0.0, 1.0) - 1.0;
            return exp(-8.0 * p * p);
        }

        
    void run() {

            if (radius <= 0.0 || abs(strength) < 1e-6 ||
                acLayerNorm.x < 0.0 || acLayerNorm.x > 1.0 ||
                acLayerNorm.y < 0.0 || acLayerNorm.y > 1.0) {
                gl_FragColor = texture2DCv(inputImg.texture, l2s(acLayerNorm));
                return;
            }
            vec2 center = centerPoint * vec2(0.001, -0.001);
            float aspect = acLayerSize.x / acLayerSize.y;
            vec2 st = acLayerNorm - 0.5;
            st.x *= aspect;
            st -= center;

            float distSq = dot(st, st);
            if (distSq >= radius * radius || distSq < 1e-12) {
                gl_FragColor = texture2DCv(inputImg.texture, l2s(acLayerNorm));
                return;
            }

            float damping = smoothstep(0.0, feather, acLayerNorm.x) *
                            smoothstep(0.0, feather, acLayerNorm.y) *
                            smoothstep(1.0, 1.0 - feather, acLayerNorm.x) *
                            smoothstep(1.0, 1.0 - feather, acLayerNorm.y);
            float dist = sqrt(distSq);
            float p = dist / radius;
            float invP = radius / dist;
            vec2 prevSt = st;

            if (strength > 0.0) {
                if (gaussian) {
                    st *= mix(1.0, gsmooth(0.0, invP, p), strength * 0.75);
                } else {
                    st *= mix(1.0, smoothstep(0.0, invP, p), strength * 0.75);
                }
            } else {
                st *= mix(1.0, pow(p, 1.0 + strength * 0.75) * invP, 1.0 - p);
            }

            st = mix(prevSt, st, damping);
            st += center;
            st.x *= (acLayerSize.y / acLayerSize.x);
            st += 0.5;

            gl_FragColor = texture2DCv(inputImg.texture, l2s(st));
        
    }
};
fragment float4 fragment_main(VertexOut in [[stage_in]], constant AC_FragShaderInput &ac [[buffer(0)]], constant AC_ShaderParams &_acP [[buffer(1)]]
    , texture2d<half> tex_inputImg [[texture(0)]]
) {
    ShaderEnv env = { ac, _acP, { tex_inputImg, float2(1080, 1350) }, float4(0.0), _acP.centerPoint, _acP.strength, _acP.radius, _acP.feather, _acP.gaussian, ac.screenNorm, ac.layerNorm, ac.screenSize, ac.previewSize, ac.layerSize, ac.layerCenter, ac.layerCenterNorm, ac.layerPivot, ac.velocity, ac.angularVelocity, ac.scaleVelocity, ac.pass, ac.layerToScreen, ac.screenToLayer };
    env.run();
    return env.gl_FragColor;
}
