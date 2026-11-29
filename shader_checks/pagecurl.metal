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
    AC_ImageInfo blurBuf;
    float progress;
    float radius;
    float angle;
    float alpha;
    float strength;
    vec4 backColor;
    float backAlpha;
    int backBlendMode;
    vec4 shineColor;
    float shineAlpha;
    float shineSpec;
    int shineBlendMode;
    vec4 dropShadowColor;
    float dropShadowAlpha;
    bool softDropShadow;
    vec4 frontShadowColor;
    float frontShadowAlpha;
    int frontShadowBlendMode;

        mat2 rot2(float a) {
            float c = cos(a);
            float s = sin(a);
            return mat2(c, s, -s, c);
        }

        vec2 l2s(vec2 v) {
            vec4 s = vec4(v, 0., 1.) * acLayerToScreen;
            return s.xy / s.w;
        }

        vec4 composite(vec4 a, vec4 b) {
            return a * (1.0 - b.a) + b;
        }

        #define M_PI 3.141592
        #define CYL_DIST (cyl.z)

        vec2 curlFun(float t, float maxt, vec3 cyl) {
            if (t < CYL_DIST - radius) return vec2(t, 1.0);
            if (t > CYL_DIST + radius) return vec2(-1.0);
            float a = asin(clamp((t - CYL_DIST) / max(radius, 1e-6), -1.0, 1.0));
            float ca = -a + M_PI;
            float rx = CYL_DIST + ca * radius;
            if (rx < maxt) return vec2(rx, cos(ca));
            if (t < CYL_DIST) return vec2(t, 1.0);
            float fx = CYL_DIST + a * radius;
            return fx < maxt ? vec2(fx, cos(a)) : vec2(-1.0);
        }

        vec2 curlFunFront(float t, float maxt, vec3 cyl) {
            if (t < CYL_DIST - radius) return vec2(t, 1.0);
            if (t > CYL_DIST + radius) return vec2(-1.0);
            if (t < CYL_DIST) return vec2(t, 1.0);
            float a = asin(clamp((t - CYL_DIST) / max(radius, 1e-6), -1.0, 1.0));
            float fx = CYL_DIST + a * radius;
            return fx < maxt ? vec2(fx, cos(a)) : vec2(-1.0);
        }

        vec4 blendColor(vec4 base, vec4 color, int mode, float p) {
            if (mode == 1) {
                vec3 aa = base.rgb / max(base.a, 0.00001);
                vec3 bb = color.rgb / max(color.a, 0.00001);
                vec4 adjColor = vec4(aa * bb, 1.0) * color.a * p;
                return base * (1.0 - adjColor.a) + adjColor;
            } else if (mode == 2) {
                vec3 aa = base.rgb / max(base.a, 0.00001);
                vec3 bb = color.rgb / max(color.a, 0.00001);
                vec4 adjColor = vec4(1.0 - (1.0 - aa) * (1.0 - bb), 1.0) * color.a * p;
                return base * (1.0 - adjColor.a) + adjColor;
            } else {
                vec4 adjColor = color * p;
                return base * (1.0 - adjColor.a) + adjColor;
            }
        }

        void main() {
            vec2 uv = acLayerNorm;
            float angRad = angle * 0.0174533;
            float h = sqrt(tan(M_PI * 0.25 - abs(mod(angRad, M_PI * 0.5) - M_PI * 0.25)) + 1.0);
            float d = 1.0 - ((1.0 - (1.0 - progress) * h) * (1.0 + radius));
            vec2 cd = vec2(cos(angRad), -sin(angRad));
            vec2 iv = step(cd, vec2(0.0));
            uv = iv + uv * (1.0 - iv * 2.0);
            float inside = step(uv.x, 1.0) * step(uv.y, 1.0);
            if (inside <= 0.0) { gl_FragColor = vec4(0.); return; }

            vec3 cyl = vec3(abs(cd), d);
            d = dot(uv, cyl.xy);
            vec2 end = abs((vec2(1.0) - uv) / max(cyl.xy, vec2(1e-6)));
            float maxt = d + min(end.x, end.y);
            vec2 cf = curlFun(d, maxt, cyl);
            float shadow = smoothstep(0.0, radius * 2.0, d - CYL_DIST);

            if (cf.x <= 0.0) {
                vec4 texColor = texture2DCv(inputImg.texture, acScreenNorm);
                if (softDropShadow) {
                    vec4 blurColor = texture2DCv(blurBuf.texture, acScreenNorm);
                    vec2 dc = acLayerNorm - 0.5;
                    float sh = saturate((1.0 - shadow) * 2.0) * (1.0 - dot(dc, dc) * 4.0);
                    gl_FragColor = dropShadowColor * dropShadowAlpha * sh * smoothstep(0.5, 1.0, blurColor.a) * texColor.a;
                } else {
                    gl_FragColor = dropShadowColor * dropShadowAlpha * saturate((1.0 - shadow) * 2.0) * texColor.a;
                }
                return;
            }

            vec2 cff = curlFunFront(d, maxt, cyl);
            vec2 tuvf = iv + (uv + cyl.xy * (cff.x - d)) * (1.0 - iv * 2.0);
            vec4 frontColor = texture2DCv(inputImg.texture, l2s(tuvf));
            vec4 front = blendColor(frontColor, frontShadowColor * frontShadowAlpha * frontColor.a, frontShadowBlendMode, saturate(1.0 - cff.y));

            vec4 texColor = vec4(0.);
            vec4 blurColor = vec4(0.);
            bool needBase = (cf.y <= 0.0) || softDropShadow;
            if (needBase) {
                texColor = texture2DCv(inputImg.texture, acScreenNorm);
                blurColor = texture2DCv(blurBuf.texture, acScreenNorm);
            }

            vec4 result;
            if (cf.y > 0.0) {
                result = front;
            } else {
                vec2 tuv = iv + (uv + cyl.xy * (cf.x - d)) * (1.0 - iv * 2.0);
                vec4 backTex = texture2DCv(inputImg.texture, l2s(tuv));
                float shSpec = (-cf.y > 0.0) ? pow(-cf.y, shineSpec) : 0.0;
                result = blendColor(
                    blendColor(
                        composite(front, mix(texColor * (1.0 - blurColor.a) + blurColor, backTex, alpha)),
                        backColor * backAlpha * backTex.a, backBlendMode, 1.0
                    ),
                    shineColor * shineAlpha * backTex.a, shineBlendMode, shSpec
                );
            }

            if (softDropShadow) {
                vec2 dc = acLayerNorm - 0.5;
                float sh = saturate((1.0 - shadow) * 2.0) * (1.0 - dot(dc, dc) * 4.0);
                vec4 adjShadowColor = dropShadowColor * dropShadowAlpha * sh * smoothstep(0.5, 1.0, blurColor.a) * texColor.a;
                gl_FragColor = composite(adjShadowColor, result);
            } else {
                gl_FragColor = result;
            }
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
    wrapper.blurBuf.texture = t1;
    wrapper.main();
    return half4(wrapper.gl_FragColor);
}
