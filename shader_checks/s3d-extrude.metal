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
    mat4 orient;
    vec3 rotate;
    float widthRatio;
    float heightRatio;
    float depth;
    float strength;
    vec3 position;
    float scale;
    vec4 interiorColor;
    float interiorBlend;
    vec4 fadeColor;
    float fadeBlend;
    int shadingType;
    float lightIntensity;
    float shine;
    float spec;
    float ambient;
    vec4 lightColor;
    vec2 lightDir;
    float lightDepth;
    float MAX_ITER;

        #define OBJECT_CENTER (position/100.)
        #define width (widthRatio*0.5*acLayerSize.x/max(acLayerSize.x,acLayerSize.y))
        #define height (heightRatio*0.5*acLayerSize.y/max(acLayerSize.x,acLayerSize.y))

        float sdBox(vec3 p, vec3 b) {
            vec3 d = abs(p) - b;
            return length(max(d, 0.0)) + min(max(d.x, max(d.y, d.z)), 0.0);
        }

        vec2 l2s(vec2 v) {
            vec4 s = vec4(v, 0., 1.) * acLayerToScreen;
            return s.xy / s.w;
        }

        vec2 sdExtrudeL(vec3 p, vec2 invRxy, float invRz, vec3 rBox, float stepScale) {
            vec2 st = p.xy * invRxy + 0.5;
            vec2 uv = l2s(st);
            float t = texture2DCv(inputImg.texture, uv).a;
            if (t < 0.999) {
                float ba = texture2DCv(blurBuf.texture, uv).a;
                t = max(saturate(ba * 2.0), t);
            }
            float z = p.z * invRz + 0.5;
            float td = (1.0 - t) * stepScale;
            return vec2(max(td, sdBox(p, rBox)), z);
        }

        vec2 marchL(vec3 roL, vec3 rdL, vec2 invRxy, float invRz, vec3 rBox, float stepScale, float tStart, float tEnd) {
            float d = tStart;
            float dz = -1.0;
            for (int i = 0; i < int(MAX_ITER); i++) {
                vec2 dinf = sdExtrudeL(roL + rdL * d, invRxy, invRz, rBox, stepScale);
                float dd = dinf.x;
                d += dd;
                if (dd < 0.0001) return vec2(d, dinf.y);
                if (d > tEnd) return vec2(10000.0, -1.0);
            }
            return vec2(d, dz);
        }

        vec3 calcNormalL(vec3 pL, vec2 invRxy, float invRz, vec3 rBox, float stepScale) {
            float d = sdExtrudeL(pL, invRxy, invRz, rBox, stepScale).x;
            vec2 e = vec2(0.01, 0.0);
            return normalize(d - vec3(
                sdExtrudeL(pL - e.xyy, invRxy, invRz, rBox, stepScale).x,
                sdExtrudeL(pL - e.yxy, invRxy, invRz, rBox, stepScale).x,
                sdExtrudeL(pL - e.yyx, invRxy, invRz, rBox, stepScale).x));
        }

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


        float lighting(vec3 p, vec3 n) {
            vec3 lightPos = vec3(lightDir.x*0.5, -lightDir.y*0.5, -lightDepth*2.0);
            return dot(n, normalize(lightPos - p));
        }

        float directionalLighting(vec3 n) {
            vec3 lightPos = vec3(lightDir.x*0.5, -lightDir.y*0.5, -lightDepth*2.0);
            return dot(n, normalize(lightPos));
        }


        vec4 applyShading(vec4 texColor, vec3 p, vec3 n, float d) {
            float a = smoothstep(30.0, 9.0, d);
            a *= smoothstep(0.3, 0.2, n.z);
            if (a <= 0.0) return vec4(0.);
            if (shadingType == 0) {
                return texColor * a;
            } else if (shadingType == 1 || shadingType == 2) {
                vec3 tc = texColor.rgb;
                float l = (shadingType == 1) ? lighting(p, n) : directionalLighting(n);
                vec3 surface = (tc * ambient + tc * lightColor.rgb * l * (1.0 - ambient)) * lightIntensity;
                float s = (shine > 0.0 && l > 0.0) ? pow(l, spec) : 0.0;
                surface = mix(surface * (1.0 - shine * 0.1), vec3(1.0), shine * s);
                return vec4(surface, texColor.a) * a;
            } else if (shadingType == 3) {
                float ds = max(max(width,height),depth)*2.5;
                float dd = 1.0 - ((d - OBJECT_CENTER.z + ds*0.5) / ds);
                return vec4(dd, dd, dd, 1.0) * a;
            } else if (shadingType == 4) {
                return vec4(n * 0.5 + 0.5, 1.0) * a;
            } else if (shadingType == 5) {
                float ds = max(max(width,height),depth)*2.5;
                float dd = 1.0 - ((d - OBJECT_CENTER.z + ds*0.5) / ds);
                return vec4((n * 0.5 + 0.5) * dd, 1.0) * a;
            }
            return vec4(0.);
        }

        void main() {
            if (scale <= 1e-5) { gl_FragColor = vec4(0.); return; }
            vec2 st = acLayerNorm - 0.5;
            if (acLayerSize.x < acLayerSize.y) st.x *= acLayerSize.x / acLayerSize.y;
            else st.y *= acLayerSize.y / acLayerSize.x;
            st /= (scale * 5.8);

            vec3 ro = vec3(0., 1., -1.);
            vec3 rd = normalize(vec3(st, 1.));
            vec3 rExt = vec3(width, height, depth);
            vec3 rBox = rExt * vec3(2., 2., 1.);
            vec3 extBox = rBox + vec3(0.02);
            vec3 roL = (vec4(ro - OBJECT_CENTER, 1.) * orient).xyz;
            vec3 rdL = (vec4(rd, 0.) * orient).xyz;

            vec2 tb = boxBoundsL(roL, rdL, -extBox, extBox);
            if (tb.x > tb.y) { gl_FragColor = vec4(0.); return; }

            vec2 invRxy = 0.5 / max(rExt.xy, vec2(1e-5));
            float invRz = 0.5 / max(rExt.z, 1e-5);
            float stepScale = (length(rExt) * 2.0 * (1.0 + strength)) / MAX_ITER;
            vec2 dinf = marchL(roL, rdL, invRxy, invRz, rBox, stepScale, tb.x, min(30.0, tb.y + 0.05));
            float d = dinf.x;
            float dz = dinf.y;
            if (d >= 30.0) { gl_FragColor = vec4(0.); return; }

            vec3 p = ro + rd * d;
            vec3 pL = roL + rdL * d;
            vec3 n = calcNormalL(pL, invRxy, invRz, rBox, stepScale);
            vec3 nn = normalize((orient * vec4(n, 0.)).xyz);
            if (nn.z >= 0.3) { gl_FragColor = vec4(0.); return; }

            float a = (width < 0.0105 || height < 0.0105) ? 0.0 : 1.0;
            if (a <= 0.0) { gl_FragColor = vec4(0.); return; }

            vec4 texColor = vec4(0.);
            if (shadingType < 3) {
                vec2 texCoord = pL.xy * invRxy + 0.5;
                vec2 tc = l2s(texCoord);
                vec4 baseColor = texture2DCv(inputImg.texture, tc);
                vec4 blurColor = texture2DCv(blurBuf.texture, tc);
                if (blurColor.a > baseColor.a && blurColor.a > 0.25) {
                    texColor = blurColor / blurColor.a;
                } else if (baseColor.a > 0.25) {
                    texColor = baseColor / baseColor.a;
                } else {
                    texColor = baseColor;
                }
                if (dz > 0.001 && dz < 0.999) {
                    if (interiorBlend > 0.0) texColor = mix(texColor, interiorColor * texColor.a, interiorBlend);
                    if (fadeBlend > 0.0) texColor = mix(texColor, fadeColor * texColor.a, fadeBlend * dz);
                }
            }
            gl_FragColor = applyShading(texColor, p, nn, d) * a;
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
