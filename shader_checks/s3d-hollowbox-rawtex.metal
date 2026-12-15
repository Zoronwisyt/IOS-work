#include <metal_stdlib>
using namespace metal;

typedef float2 vec2;
typedef float3 vec3;
typedef float4 vec4;
typedef float4x4 mat4;

struct AC_FragShaderInput {
    float4x4 vToRSpace;
    float4x4 screenToLayer;
    float4x4 layerToScreen;
    float2 screenNorm;
    float2 layerNorm;
    float4 fragmentCoord;
};
struct AC_ShaderParams { int dummy; };
struct AC_ImageInfo { texture2d<half> texture; float2 size; };
struct VertexOut { float4 pos [[position]]; float2 texCoord; };

constexpr sampler textureSampler (mag_filter::linear,
min_filter::linear, address::clamp_to_zero);

struct AC_ShaderWrapper {
    vec4 gl_FragColor;
    AC_FragShaderInput ac__ac;
    texture2d<half> amRawLayerTex;
    AC_ImageInfo inputImg;

    vec4 texture2DCv(texture2d<half> texture, vec2 position) {
        vec4 _r = vec4(position.xy, 0, 1) * ac__ac.vToRSpace;
        if (_r.w <= 1e-4) return vec4(0.0);
        vec2 rSpace = _r.xy / _r.w;
        return vec4(texture.sample(textureSampler, rSpace));
    }

    vec2 hbL2S(vec2 v) {
        vec4 p = vec4(v, 0.0, 1.0) * ac__ac.layerToScreen;
        return (abs(p.w) > 1e-4) ? (p.xy / p.w) : vec2(-10.0);
    }

    vec2 hbS2L(vec2 v) {
        vec4 p = vec4(v, 0.0, 1.0) * ac__ac.screenToLayer;
        return (abs(p.w) > 1e-4) ? (p.xy / p.w) : vec2(0.5);
    }

    vec4 amHollowRawFallback(vec2 tc) {
        return (amRawLayerTex.get_width() > 1) ? vec4(amRawLayerTex.sample(textureSampler, tc)) : vec4(0.0);
    }

    vec4 amSampleHollow(vec2 tc) {
        vec4 _sc = vec4(tc, 0.0, 1.0) * ac__ac.layerToScreen;
        bool wOk = abs(_sc.w) > 1e-4;
        vec2 _uv = wOk ? (_sc.xy / _sc.w) : vec2(-10.0);
        vec4 c = wOk ? texture2DCv(inputImg.texture, _uv) : vec4(0.0);
        if (c.a <= 0.001 && (!wOk || _uv.x < 0.0 || _uv.x > 1.0 || _uv.y < 0.0 || _uv.y > 1.0)) {
            vec4 raw = amHollowRawFallback(tc);
            if (raw.a > 0.001) return raw;
            if (!wOk || _uv.x < -0.99 || _uv.x > 1.99 || _uv.y < -0.99 || _uv.y > 1.99) {
                vec2 c0 = hbS2L(vec2(0.0, 0.0));
                vec2 c1 = hbS2L(vec2(1.0, 0.0));
                vec2 c2 = hbS2L(vec2(0.0, 1.0));
                vec2 c3 = hbS2L(vec2(1.0, 1.0));
                vec2 visMin = clamp(min(min(c0, c1), min(c2, c3)), vec2(0.0), vec2(1.0));
                vec2 visMax = clamp(max(max(c0, c1), max(c2, c3)), vec2(0.0), vec2(1.0));
                vec2 visSize = visMax - visMin;
                if (visSize.x > 1e-4 && visSize.y > 1e-4) {
                    vec2 fbUV = hbL2S(mix(visMin, visMax, clamp(tc, vec2(0.0), vec2(1.0))));
                    c = texture2DCv(inputImg.texture, fbUV);
                }
            }
        }
        return c;
    }

    void main() {
        gl_FragColor = amSampleHollow(ac__ac.layerNorm);
    }
};

fragment half4 effect_fragment(VertexOut in [[stage_in]],
    const device AC_ShaderParams *uniforms [[ buffer(0)]],
    const device AC_FragShaderInput *shaderInUniforms [[ buffer(1)]],
    texture2d<half> amRawLayerTex [[texture(1)]],
    texture2d<half> inputImg [[texture(0)]]
) {
    (void)uniforms;
    AC_ShaderWrapper wrapper;
    wrapper.inputImg.texture = inputImg;
    wrapper.ac__ac = *shaderInUniforms;
    wrapper.ac__ac.screenNorm = in.texCoord;
    float4 _amLN = float4(in.texCoord, 0, 1) * shaderInUniforms->screenToLayer;
    wrapper.ac__ac.layerNorm = _amLN.xy / ((fabs(_amLN.w) > 1e-5f) ? _amLN.w : 1.0f);
    wrapper.amRawLayerTex = amRawLayerTex;
    wrapper.main();
    return half4(wrapper.gl_FragColor);
}
