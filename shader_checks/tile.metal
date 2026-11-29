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

float mod(float x, float y) { return x - y * floor(x/y); }
vec2 mod(vec2 x, vec2 y) { return x - y * floor(x/y); }
vec3 mod(vec3 x, vec3 y) { return x - y * floor(x/y); }
vec4 mod(vec4 x, vec4 y) { return x - y * floor(x/y); }
float atan(float x, float y) { return atan2(x, y); }

#define acScreenToLayer (ac__u->screenToLayer)
#define acLayerToScreen (ac__u->layerToScreen)
#define acScreenNorm (ac__sn)
#define acLayerNorm (ac__ln)
#define acScreenSize (ac__u->screenSize)
#define acPreviewSize (ac__u->previewSize)
#define acLayerSize (ac__u->layerSize)
#define acLayerCenter (ac__u->layerCenter)
#define acShowGuides (ac__u->showGuides)
#define acLayerCenterNorm (ac__u->layerCenterNorm)
#define acLayerPivot (ac__u->layerPivot)
#define acVelocity (ac__u->velocity)
#define acAngularVelocity (ac__u->angularVelocity)
#define acScaleVelocity (ac__u->scaleVelocity)
#define acTime (ac__u->time)
#define acPass (ac__u->pass)
#define gl_FragCoord (float4(ac__sn, 0., 1.))
#define const
#define in
#define discard { gl_FragColor = vec4(0., 0., 0., 0.); return; };

struct AC_ShaderWrapper {
    vec4 gl_FragColor;
    constant AC_FragShaderInput* ac__u;
    vec2 ac__sn, ac__ln;
    vec2 getTexSize(vec2 sz) { return sz; }
    vec4 texture2D(texture2d<half> texture, vec2 position) {
        return vec4(texture.sample(textureSampler, position));
    }
    vec4 texture2DCv(texture2d<half> texture, vec2 position) {
        vec4 r = vec4(position.x, 1. - position.y, 0, 1) * ac__u->vToRSpace;
        return r.w > 1e-4 ? vec4(texture.sample(textureSampler, r.xy / r.w)) : vec4(0.);
    }
    AC_ImageInfo inputImg;
    float scale;
    float phase;
    bool mirror;
    bool vertoffs;
    float angle;



        vec2 tileL2S(vec2 v) {
            vec4 p = vec4(v, 0.0, 1.0) * acLayerToScreen;
            return (abs(p.w) > 1e-4) ? (p.xy / p.w) : p.xy;
        }

        vec2 tileS2L(vec2 v) {
            vec4 p = vec4(v, 0.0, 1.0) * acScreenToLayer;
            return (abs(p.w) > 1e-4) ? (p.xy / p.w) : p.xy;
        }

        vec2 tileTransform(vec2 coord, vec2 pixelSize, mat2 rot) {
            vec2 tiledCoord = coord;
            if( vertoffs ) {
                tiledCoord.y += step(1., mod(tiledCoord.x,2.0)) * phase;
            } else {
                tiledCoord.x += step(1., mod(tiledCoord.y,2.0)) * phase;
            }
            if(mirror) {
                tiledCoord = abs(mod(tiledCoord-vec2(1.0,1.0),vec2(2.0,2.0))-vec2(1.0,1.0));
            } else {
                tiledCoord = mod(tiledCoord,vec2(1.0,1.0));
            }
            vec2 scaledCoord = tiledCoord;
            scaledCoord -= vec2(0.5,0.5);
            scaledCoord *= vec2(1.0)/(scale+pixelSize*4.0);
            scaledCoord.x *= acLayerSize.x / acLayerSize.y;
            scaledCoord *= rot;
            scaledCoord.x *= acLayerSize.y / acLayerSize.x;
            scaledCoord += vec2(0.5,0.5);
            return scaledCoord;
        }

        void main() {
            vec2 pixelSize = 1.0/getTexSize(inputImg.size);
            float a = angle * 0.0174533;
            mat2 rot = mat2(
                cos(a), -sin(a),
                sin(a), cos(a)
            );

            // Check if layer extends off-screen and inputImg lacks overdraw content there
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
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.25)))).a);
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.50)))).a);
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.75)))).a);
                } else if (visMax.x < 0.998) {
                    float px = visMax.x + min((1.0 - visMax.x) * 0.5, 0.02);
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.25)))).a);
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.50)))).a);
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(px, mix(visMin.y, visMax.y, 0.75)))).a);
                }
                if (visMin.y > 0.002) {
                    float py = visMin.y - min(visMin.y * 0.5, 0.02);
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.25), py))).a);
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.50), py))).a);
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.75), py))).a);
                } else if (visMax.y < 0.998) {
                    float py = visMax.y + min((1.0 - visMax.y) * 0.5, 0.02);
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.25), py))).a);
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.50), py))).a);
                    probeA = max(probeA, texture2DCv(inputImg.texture, tileL2S(vec2(mix(visMin.x, visMax.x, 0.75), py))).a);
                }
                useVisWrap = (probeA < 0.001);
            }

            if (useVisWrap) {
                vec2 visCoord = (acLayerNorm - visMin) / visSize;
                vec2 scaledVis = tileTransform(visCoord, pixelSize, rot);
                vec2 fbLayer = mix(visMin, visMax, clamp(scaledVis, vec2(0.0), vec2(1.0)));
                vec2 fbUV = clamp(tileL2S(fbLayer), pixelSize, vec2(1.0) - pixelSize);
                gl_FragColor = texture2DCv(inputImg.texture, fbUV);
                return;
            }

            vec2 scaledCoord = tileTransform(acLayerNorm, pixelSize, rot);
            vec2 sampleUV = tileL2S(scaledCoord);
            vec4 col = texture2DCv(inputImg.texture, sampleUV);

            // Secondary guard: if moved past overdraw surface (>100% off-screen), wrap into visible span
            if (col.a < 0.001 && (sampleUV.x < 0.0 || sampleUV.x > 1.0 || sampleUV.y < 0.0 || sampleUV.y > 1.0) && visSize.x > 1e-4 && visSize.y > 1e-4) {
                vec2 visCoord = (acLayerNorm - visMin) / visSize;
                vec2 scaledVis = tileTransform(visCoord, pixelSize, rot);
                vec2 fbLayer = mix(visMin, visMax, clamp(scaledVis, vec2(0.0), vec2(1.0)));
                vec2 fbUV = clamp(tileL2S(fbLayer), pixelSize, vec2(1.0) - pixelSize);
                col = texture2DCv(inputImg.texture, fbUV);
            }

            gl_FragColor = col;
        }

    
};

#undef in
fragment half4 effect_fragment(VertexOut vin [[stage_in]], constant AC_FragShaderInput* shaderInUniforms [[buffer(0)]], texture2d<half> tex0 [[texture(0)]]) {
    AC_ShaderWrapper wrapper;
    wrapper.ac__u = shaderInUniforms;
    wrapper.ac__sn = vin.texCoord;
    float4 _l = float4(vin.texCoord, 0, 1) * shaderInUniforms->screenToLayer;
    wrapper.ac__ln = (_l.w > 1e-4) ? (_l.xy / _l.w) : float2(-10.);
    wrapper.inputImg.texture = tex0;
    wrapper.inputImg.size = float2(1080., 1920.);
    wrapper.main();
    return half4(wrapper.gl_FragColor);
}
