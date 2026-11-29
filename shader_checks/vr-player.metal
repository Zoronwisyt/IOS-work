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
    vec4 texture2D(texture2d<half> texture, vec2 position) {
        return vec4(texture.sample(textureSampler, position));
    }
    vec4 texture2DCv(texture2d<half> texture, vec2 position) {
        vec4 r = vec4(position.x, 1. - position.y, 0, 1) * ac__u->vToRSpace;
        return r.w > 1e-4 ? vec4(texture.sample(textureSampler, r.xy / r.w)) : vec4(0.);
    }
    AC_ImageInfo inputImg;
    mat4 orient;
    vec3 rotate;
    float dist;
    int aspectRatio;
    float scale;

        mat4 rotationAxisAngle(vec3 v, float angle) {
            float s = sin(angle);
            float c = cos(angle);
            float ic = 1.0 - c;
            return mat4(v.x*v.x*ic + c,     v.y*v.x*ic - s*v.z, v.z*v.x*ic + s*v.y, 0.0,
                        v.x*v.y*ic + s*v.z, v.y*v.y*ic + c,     v.z*v.y*ic - s*v.x, 0.0,
                        v.x*v.z*ic - s*v.y, v.y*v.z*ic + s*v.x, v.z*v.z*ic + c,     0.0,
                        0.0,                0.0,                0.0,                1.0);
        }

        vec2 l2s(vec2 v) {
            vec4 s = vec4(v, 0., 1.) * acLayerToScreen;
            return s.xy / s.w;
        }

        #define M_PI 3.14159265358979323846

        void main() {
            if (scale <= 1e-5) { gl_FragColor = vec4(0.); return; }
            vec2 st = (vec2(1.0 - acLayerNorm.x, acLayerNorm.y) - 0.5) / scale + 0.5;
            vec2 uv = st * 2.0 - 1.0;

            float width = 9.0, height = 16.0;
            if (aspectRatio == 0)      { width = 16.0; height = 9.0; }
            else if (aspectRatio == 1) { width = 4.0;  height = 3.0; }
            else if (aspectRatio == 2) { width = 1.0;  height = 1.0; }
            else if (aspectRatio == 3) { width = 3.0;  height = 4.0; }
            else if (aspectRatio == 4) { width = 4.0;  height = 5.0; }

            float inS = acLayerSize.x;
            float fitH = height * inS / width;
            vec2 clipDimens = ((fitH >= inS) ? vec2(width * inS / height, inS) : vec2(inS, fitH)) / acLayerSize;
            if (abs(uv.x) > clipDimens.x || abs(uv.y) > clipDimens.y) {
                gl_FragColor = vec4(0.);
                return;
            }

            // tan(60 deg) = 1.7320508, tan(30 deg) = 0.57735027
            vec3 camDir = normalize(vec3(uv * vec2(1.7320508, 0.57735027), 1.0 / dist));
            vec3 r = rotate * 0.0174533;
            mat4 rotM = orient;
            if (r.z != 0.0) rotM = rotM * rotationAxisAngle(vec3(0., 0., 1.), r.z);
            if (r.x != 0.0) rotM = rotM * rotationAxisAngle(vec3(1., 0., 0.), r.x);
            if (r.y != 0.0) rotM = rotM * rotationAxisAngle(vec3(0., 1., 0.), r.y);

            vec3 rd = (vec4(camDir, 0.0) * rotM).xyz;
            vec2 conv_uv = vec2(atan(rd.z, rd.x) + M_PI, acos(clamp(-rd.y, -1.0, 1.0))) / vec2(2.0 * M_PI, M_PI);
            vec2 eps = 1.0 / acLayerSize;
            conv_uv = clamp(conv_uv, eps, 1.0 - eps);
            gl_FragColor = texture2DCv(inputImg.texture, l2s(conv_uv));
        }
    
};

#undef acScreenToLayer
#undef acLayerToScreen
#undef acScreenNorm
#undef acLayerNorm
#undef acScreenSize
#undef acPreviewSize
#undef acLayerSize
#undef acShowGuides
#undef acLayerCenter
#undef acLayerCenterNorm
#undef acLayerPivot
#undef acVelocity
#undef acAngularVelocity
#undef acScaleVelocity
#undef acTime
#undef acPass
#undef gl_FragCoord
#undef const
#undef in
#undef discard

fragment half4 effect_fragment(VertexOut in [[stage_in]],
    constant AC_FragShaderInput *shaderInUniforms [[buffer(1)]],
    texture2d<half> t0 [[texture(0)]],
    texture2d<half> t1 [[texture(1)]])
{
    AC_ShaderWrapper wrapper;
    wrapper.ac__u = shaderInUniforms;
    wrapper.ac__sn = in.texCoord;
    float4 _l = float4(in.texCoord, 0, 1) * shaderInUniforms->screenToLayer;
    wrapper.ac__ln = (_l.w > 1e-4) ? (_l.xy / _l.w) : float2(-10.);
    wrapper.inputImg.texture = t0;
    wrapper.main();
    return half4(wrapper.gl_FragColor);
}
