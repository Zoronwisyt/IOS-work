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
    float angle;
    float axis;
    float crop;
    float zdist;
    bool solid;
    vec4 solidColor;
    float thickness;
    bool enableLight;
    float lightIntensity;
    vec4 lightColor;
    float light;
    float lightDepth;

        vec3 safeInv(vec3 v) {
            return 1.0 / vec3(
                abs(v.x) < 1e-6 ? (v.x < 0.0 ? -1e-6 : 1e-6) : v.x,
                abs(v.y) < 1e-6 ? (v.y < 0.0 ? -1e-6 : 1e-6) : v.y,
                abs(v.z) < 1e-6 ? (v.z < 0.0 ? -1e-6 : 1e-6) : v.z
            );
        }

        // Exact ray-AABB intersection for |p| <= b.
        // Returns vec4(tHit, nx, ny, nz). tHit >= 1000.0 on miss, tHit < 0.0 if origin inside.
        vec4 intersectBoxL(vec3 ro, vec3 rd, vec3 b) {
            vec3 inv = safeInv(rd);
            vec3 n = ro * inv;
            vec3 k = abs(inv) * b;
            vec3 t1 = -n - k;
            vec3 t2 = -n + k;
            float tN = max(max(t1.x, t1.y), t1.z);
            float tF = min(min(t2.x, t2.y), t2.z);
            if (tN > tF || tF < 0.0 || tN >= 30.0) return vec4(1000.0, 0.0, 0.0, 0.0);
            if (tN < 0.0) return vec4(-1.0, 0.0, 0.0, 1.0);
            vec3 nor;
            if (t1.x >= t1.y && t1.x >= t1.z) nor = vec3(inv.x < 0.0 ? 1.0 : -1.0, 0.0, 0.0);
            else if (t1.y >= t1.z) nor = vec3(0.0, inv.y < 0.0 ? 1.0 : -1.0, 0.0);
            else nor = vec3(0.0, 0.0, inv.z < 0.0 ? 1.0 : -1.0);
            return vec4(tN, nor);
        }

        // Exact ray-AABB bounds [tNear, tFar] for [bMin, bMax]. Returns vec2(1.0, -1.0) on miss.
        vec2 boxBoundsL(vec3 ro, vec3 rd, vec3 bMin, vec3 bMax) {
            vec3 inv = safeInv(rd);
            vec3 t1 = (bMin - ro) * inv;
            vec3 t2 = (bMax - ro) * inv;
            vec3 tMin = min(t1, t2);
            vec3 tMax = max(t1, t2);
            float tN = max(0.0, max(tMin.x, max(tMin.y, tMin.z)));
            float tF = min(30.0, min(tMax.x, min(tMax.y, tMax.z)));
            return vec2(tN, tF);
        }

        float sBoxL(vec3 ro, vec3 rd, vec3 rad) {
            vec3 inv = safeInv(rd);
            vec3 n = ro * inv;
            vec3 k = abs(inv) * rad;
            vec3 t1 = -n - k;
            vec3 t2 = -n + k;
            float tN = max(max(t1.x, t1.y), t1.z);
            float tF = min(min(t2.x, t2.y), t2.z);
            return (tN > tF || tF < 0.0) ? -1.0 : tN;
        }

        void main() {
            vec2 st = acLayerNorm - 0.5;
            st.x *= acLayerSize.x / acLayerSize.y;
            float width;
            float height;
            if (acLayerSize.x > acLayerSize.y) {
                width = acLayerSize.x / acLayerSize.y;
                height = 1.0;
            } else {
                height = acLayerSize.y / acLayerSize.x;
                width = 1.0;
            }
            float depth = solid ? max(0.00001, thickness * 0.1) : 0.00001;
            vec3 rd = normalize(vec3(st.x, st.y, -2.0));

            float axisRad = axis * 0.0174532925;
            vec2 uAxis = vec2(-sin(axisRad), cos(axisRad));
            float angRad = angle * 0.0174532925;
            float ca = cos(angRad), sa = sin(angRad), ic = 1.0 - ca;
            vec3 r0 = vec3(uAxis.x * uAxis.x * ic + ca, uAxis.x * uAxis.y * ic, sa * uAxis.y);
            vec3 r1 = vec3(uAxis.x * uAxis.y * ic, uAxis.y * uAxis.y * ic + ca, -sa * uAxis.x);
            vec3 r2 = vec3(-sa * uAxis.y, sa * uAxis.x, ca);

            vec3 roS = vec3(0.0, 0.0, 2.0 + zdist);
            vec3 roL = vec3(dot(r0, roS), dot(r1, roS), dot(r2, roS));
            vec3 rdL = vec3(dot(r0, rd), dot(r1, rd), dot(r2, rd));

            vec3 box = vec3(width * 0.5, height * 0.5, depth * 0.5);
            vec4 hit = intersectBoxL(roL, rdL, box);
            if (hit.x <= 0.0 || hit.x >= 100.0) { gl_FragColor = vec4(0.); return; }

            vec3 opos = roL + rdL * hit.x;
            vec3 onor = hit.yzw;
            vec4 result = vec4(0.);
            if (abs(onor.z) > 0.5) {
                vec4 _sc = vec4(mod(crop * 0.5 * opos.xy / box.xy + 0.5, 1.0), 0.0, 1.0) * acLayerToScreen;
                result = texture2DCv(inputImg.texture, _sc.xy / _sc.w);
            }
            if (solid) {
                result = solidColor * (1.0 - result.a) + result;
            }
            if (enableLight) {
                float lightAngle = light * 0.0174533;
                vec3 lig = normalize(vec3(cos(lightAngle), -sin(lightAngle), lightDepth));
                vec3 ligL = vec3(dot(r0, lig), dot(r1, lig), dot(r2, lig));
                float norY = r0.y * onor.x + r1.y * onor.y + r2.y * onor.z;
                float occ = 0.6 + 0.4 * norY;
                float dif = clamp(dot(onor, ligL), 0.0, 1.0);
                if (dif > 0.0) dif *= step(sBoxL(opos + 0.01 * onor, ligL, box), 0.0);
                vec3 col = lightColor.rgb * lightIntensity * (occ * 3.0 + 1.5 * dif);
                result.rgb *= col;
            }
            gl_FragColor = result;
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
