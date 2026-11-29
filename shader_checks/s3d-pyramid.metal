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
    float size;
    float height;
    float smooth;
    vec3 position;
    float scale;
    int shadingType;
    float lightIntensity;
    float shine;
    float spec;
    float ambient;
    vec4 lightColor;
    vec2 lightDir;
    float lightDepth;
    bool mirror;
    float texSqueeze;
    float texRepeatX;
    float texRepeatY;
    float texAngle;
    float texCrop;
    float texTwirl;
    vec2 texOffset;
    float MAX_ITER;

        #define OBJECT_CENTER (position/100.)

        float sdOctahedron(vec3 p, float s) {
            p = abs(p);
            float m = p.x + p.y + p.z - s;
            vec3 q;
                 if (3.0 * p.x < m) q = p.xyz;
            else if (3.0 * p.y < m) q = p.yzx;
            else if (3.0 * p.z < m) q = p.zxy;
            else return m * 0.57735027;
            float k = clamp(0.5 * (q.z - q.y + s), 0.0, s);
            return length(vec3(q.x, q.y - s + k, q.z - k));
        }

        float sdBox(vec3 p, vec3 b) {
            vec3 d = abs(p) - b;
            return length(max(d, 0.0)) + min(max(d.x, max(d.y, d.z)), 0.0);
        }

        float opSmoothIntersection(float d1, float d2, float k) {
            if (k <= 1e-6) return max(d1, d2);
            float h = clamp(0.5 - 0.5 * (d2 - d1) / k, 0.0, 1.0);
            return mix(d2, d1, h) + k * h * (1.0 - h);
        }

        float distL(vec3 p) {
            p.y /= height;
            return opSmoothIntersection(
                sdOctahedron(p, size - smooth) - smooth,
                sdBox(p + vec3(0., -2., 0.) * size, vec3(3., 2., 3.) * size),
                smooth) * min(1.0, height);
        }

        float marchL(vec3 roL, vec3 rdL, float tStart, float tEnd) {
            float d = tStart;
            float invH = 1.0 / height;
            float hScale = min(1.0, height);
            float smS = size - smooth;
            vec3 bOff = vec3(0., -2., 0.) * size;
            vec3 bExt = vec3(3., 2., 3.) * size;
            for (int i = 0; i < int(MAX_ITER); i++) {
                vec3 p = roL + rdL * d;
                p.y *= invH;
                float dd = opSmoothIntersection(sdOctahedron(p, smS) - smooth, sdBox(p + bOff, bExt), smooth) * hScale;
                d += dd;
                if (dd < 0.0002) return d;
                if (d > tEnd) return 1000.0;
            }
            return d;
        }

        vec3 calcNormalL(vec3 p) {
            float d = distL(p);
            vec2 e = vec2(0.01, 0.0);
            return normalize(d - vec3(distL(p - e.xyy), distL(p - e.yxy), distL(p - e.yyx)));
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

        vec4 intersectPyramidL(vec3 ro, vec3 rd, float s, float h) {
            float ih = 1.0 / h;
            float tN = -1e9;
            float tF = 1e9;
            vec3 hitN = vec3(0.0, -1.0, 0.0);
            // 5 half-spaces: 4 upper slopes (+-1, ih, +-1).p <= s and bottom (0, -1, 0).p <= 0
            vec3 p0 = vec3(1.0, ih, 1.0);
            vec3 p1 = vec3(1.0, ih, -1.0);
            vec3 p2 = vec3(-1.0, ih, 1.0);
            vec3 p3 = vec3(-1.0, ih, -1.0);
            vec3 p4 = vec3(0.0, -1.0, 0.0);
            for (int i = 0; i < 5; i++) {
                vec3 nm = (i == 0) ? p0 : ((i == 1) ? p1 : ((i == 2) ? p2 : ((i == 3) ? p3 : p4)));
                float lim = (i == 4) ? 0.0 : s;
                float num = lim - dot(nm, ro);
                float den = dot(nm, rd);
                if (abs(den) < 1e-7) {
                    if (num < 0.0) return vec4(1000.0, 0.0, 0.0, 0.0);
                } else {
                    float t = num / den;
                    if (den < 0.0) {
                        if (t > tN) { tN = t; hitN = nm; }
                    } else {
                        tF = min(tF, t);
                    }
                    if (tN > tF) return vec4(1000.0, 0.0, 0.0, 0.0);
                }
            }
            if (tF < 0.0 || tN >= 30.0) return vec4(1000.0, 0.0, 0.0, 0.0);
            if (tN < 0.0) return vec4(-1.0, 0.0, 0.0, 1.0);
            return vec4(tN, normalize(hitN));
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
                float ds = size*2.5;
                float dd = 1.0 - ((d - OBJECT_CENTER.z) / ds);
                return vec4(dd, dd, dd, 1.0) * a;
            } else if (shadingType == 4) {
                return vec4(n * 0.5 + 0.5, 1.0) * a;
            } else if (shadingType == 5) {
                float ds = size*2.5;
                float dd = 1.0 - ((d - OBJECT_CENTER.z) / ds);
                return vec4((n * 0.5 + 0.5) * dd, 1.0) * a;
            }
            return vec4(0.);
        }


        vec2 mapTexture(vec2 texCoord) {
            if (texAngle != 0.0) {
                float r = texAngle * 0.0174533;
                float c = cos(r), s = sin(r);
                texCoord *= mat2(c, -s, s, c);
            }
            texCoord += texOffset * 0.001;
            texCoord *= vec2(texRepeatX, texRepeatY);
            if (mirror) {
                texCoord = abs(mod(texCoord, 2.0) - 1.0);
            } else {
                texCoord = mod(texCoord, 1.0);
            }
            texCoord -= 0.5;
            texCoord *= (1.0 - 5.0 / acScreenSize) * texCrop;
            if (texTwirl != 0.0) {
                float r = texTwirl * 0.0174533;
                float c = cos(r), s = sin(r);
                texCoord *= mat2(c, -s, s, c);
            }
            texCoord += 0.5;
            return texCoord;
        }

        void main() {
            if (scale <= 1e-5) { gl_FragColor = vec4(0.); return; }
            vec2 st = acLayerNorm - 0.5;
            st.x *= acLayerSize.x / acLayerSize.y;
            st /= scale;

            vec3 ro = vec3(0., 1., -1.);
            vec3 rd = normalize(vec3(st, 1.));
            vec3 oc = ro - OBJECT_CENTER;
            vec3 roL = (vec4(oc, 1.) * orient).xyz;
            vec3 rdL = (vec4(rd, 0.) * orient).xyz;

            float d;
            vec3 n;
            if (smooth <= 0.0001) {
                vec4 hit = intersectPyramidL(roL, rdL, size, height);
                if (hit.x >= 30.0) { gl_FragColor = vec4(0.); return; }
                if (hit.x < 0.0) {
                    d = marchL(roL, rdL, 0.0, 30.0);
                    if (d >= 30.0) { gl_FragColor = vec4(0.); return; }
                    n = calcNormalL(roL + rdL * d);
                } else {
                    d = hit.x;
                    n = hit.yzw;
                }
            } else {
                vec2 tb = boxBoundsL(roL, rdL, vec3(-size - 0.02, -0.02, -size - 0.02), vec3(size + 0.02, size * height + 0.02, size + 0.02));
                if (tb.x > tb.y) { gl_FragColor = vec4(0.); return; }
                d = marchL(roL, rdL, tb.x, min(30.0, tb.y + 0.02));
                if (d >= 30.0) { gl_FragColor = vec4(0.); return; }
                n = calcNormalL(roL + rdL * d);
            }

            vec3 p = ro + rd * d;
            vec3 nn = normalize((orient * vec4(n, 0.)).xyz);
            if (nn.z >= 0.3) { gl_FragColor = vec4(0.); return; }

            vec4 texColor = vec4(0.);
            if (shadingType < 3) {
                vec3 pL = roL + rdL * d;
                vec3 pp = abs(pL / vec3(size, size * height, size));
                float rr = max(1.0 - pp.y, 1e-5);
                vec3 xedge = vec3(rr, pp.y, 0.0);
                float xdist = length(pp - xedge) / (1.41421 * rr);
                float adjxdist = (xdist - 0.5) * mix(rr, 1.0, texSqueeze) + 0.5;
                float ydist = length(pp - vec3(0.0, 1.0, 0.0)) * cos(abs(xdist - 0.5) * 1.04719) / 1.41421;
                vec2 texCoord = vec2(adjxdist, 1.0 - ydist);
                // rot(3.926990817): cos=-0.70710678, sin=-0.70710678
                vec2 bottomCoord = pL.xz * mat2(-0.70710678, 0.70710678, -0.70710678, -0.70710678);
                bottomCoord = (bottomCoord / size) * 0.707105 + 0.5;
                bottomCoord.x = 1.0 - bottomCoord.x;
                texCoord = mapTexture(mix(texCoord, bottomCoord, clamp(-n.y, 0.0, 1.0)));
                vec4 _sc = vec4(texCoord, 0.0, 1.0) * acLayerToScreen;
                texColor = texture2DCv(inputImg.texture, _sc.xy / _sc.w);
            }
            gl_FragColor = applyShading(texColor, p, nn, d);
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
