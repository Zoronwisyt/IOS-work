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
    float radius;
    float thickness;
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
    bool texStretch;
    float texRepeatX;
    float texRepeatY;
    float texAngle;
    float texCrop;
    float texTwirl;
    vec2 texOffset;
    float MAX_ITER;

        #define OBJECT_CENTER (position/100.)

        float sdCappedCylinder(vec3 p, float h, float r) {
            vec2 d = abs(vec2(length(p.xz), p.y)) - vec2(h, r);
            return min(max(d.x, d.y), 0.0) + length(max(d, 0.0));
        }

        float opSmoothSubtraction(float d1, float d2, float k) {
            if (k <= 1e-6) return max(-d1, d2);
            float h = clamp(0.5 - 0.5 * (d2 + d1) / k, 0.0, 1.0);
            return mix(d2, -d1, h) + k * h * (1.0 - h);
        }

        float distL(vec3 p) {
            float outer = sdCappedCylinder(p, radius - smooth, height - smooth) - smooth;
            float inner = sdCappedCylinder(p, radius - thickness, height + 0.1);
            return opSmoothSubtraction(inner, outer, smooth);
        }

        float marchL(vec3 roL, vec3 rdL, float tStart, float tEnd) {
            float d = tStart;
            for (int i = 0; i < int(MAX_ITER); i++) {
                float dd = distL(roL + rdL * d);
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
                float ds = max(radius,height)*2.5;
                float dd = 1.0 - ((d - OBJECT_CENTER.z + ds*0.5) / ds);
                return vec4(dd, dd, dd, 1.0) * a;
            } else if (shadingType == 4) {
                return vec4(n * 0.5 + 0.5, 1.0) * a;
            } else if (shadingType == 5) {
                float ds = max(radius,height)*2.5;
                float dd = 1.0 - ((d - OBJECT_CENTER.z + ds*0.5) / ds);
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
                texCoord = abs(mod(texCoord - vec2(1.0, 1.0), vec2(2.0, 2.0)) - vec2(1.0, 1.0));
            } else {
                texCoord = mod(texCoord, vec2(1.0, 1.0));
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

            // Tight bounding cylinder (outer radius = radius, half-height = height)
            float safeY = abs(rdL.y) < 1e-6 ? (rdL.y < 0.0 ? -1e-6 : 1e-6) : rdL.y;
            float invY = 1.0 / safeY;
            float ty1 = (-height - roL.y) * invY;
            float ty2 = (height - roL.y) * invY;
            float tNy = min(ty1, ty2);
            float tFy = max(ty1, ty2);

            float qa = dot(rdL.xz, rdL.xz);
            float qb = dot(roL.xz, rdL.xz);
            float qc = dot(roL.xz, roL.xz) - radius * radius;
            float tNc = -1e9;
            float tFc = 1e9;
            if (qa < 1e-10) {
                if (qc > 0.0) { gl_FragColor = vec4(0.); return; }
            } else {
                float ch = qb * qb - qa * qc;
                if (ch < 0.0) { gl_FragColor = vec4(0.); return; }
                float sch = sqrt(ch);
                tNc = (-qb - sch) / qa;
                tFc = (-qb + sch) / qa;
            }
            float tN = max(tNy, tNc);
            float tF = min(tFy, tFc);
            if (tN > tF || tF < 0.0 || tN >= 30.0) { gl_FragColor = vec4(0.); return; }

            float d = 1000.0;
            vec3 n = vec3(0., 0., -1.);
            if (smooth <= 0.0001 && tN >= 0.0) {
                float rIn = radius - thickness;
                if (rIn <= 0.0) {
                    d = tN;
                    if (tNy > tNc) n = vec3(0.0, invY < 0.0 ? 1.0 : -1.0, 0.0);
                    else { vec3 ph = roL + rdL * d; n = normalize(vec3(ph.x, 0.0, ph.z)); }
                } else {
                    vec3 pEntry = roL + rdL * tN;
                    if (dot(pEntry.xz, pEntry.xz) >= rIn * rIn) {
                        d = tN;
                        if (tNy > tNc) n = vec3(0.0, invY < 0.0 ? 1.0 : -1.0, 0.0);
                        else n = normalize(vec3(pEntry.x, 0.0, pEntry.z));
                    } else if (qa >= 1e-10) {
                        float qci = dot(roL.xz, roL.xz) - rIn * rIn;
                        float chi = qb * qb - qa * qci;
                        if (chi >= 0.0) {
                            float tFi = (-qb + sqrt(chi)) / qa;
                            if (tFi >= tN && tFi <= tF && tFi < 30.0) {
                                d = tFi;
                                vec3 ph = roL + rdL * d;
                                n = -normalize(vec3(ph.x, 0.0, ph.z));
                            }
                        }
                    }
                    if (d >= 30.0) { gl_FragColor = vec4(0.); return; }
                }
            } else {
                d = marchL(roL, rdL, max(0.0, tN), min(30.0, tF + 0.02));
                if (d >= 30.0) { gl_FragColor = vec4(0.); return; }
                n = calcNormalL(roL + rdL * d);
            }

            vec3 p = ro + rd * d;
            vec3 nn = normalize((orient * vec4(n, 0.)).xyz);
            if (nn.z >= 0.3) { gl_FragColor = vec4(0.); return; }

            vec4 texColor = vec4(0.);
            if (shadingType < 3) {
                vec3 pL = roL + rdL * d;
                vec3 pp = pL;
                if (texStretch) pp.y /= height;
                float aa = atan(pp.x, pp.z) / 6.2831 + 0.5;
                if (!texStretch) aa *= radius * 3.14159;
                vec2 texCoordOutside = vec2(1.0 - mod(aa + 0.5, 1.0), pp.y * 0.5 + 0.5);
                vec2 texCoordEnds = (pL.xz / (radius / 1.5) + 1.0) * 0.5;
                texCoordEnds.y = (n.y < 0.0) ? (1.0 - texCoordEnds.y) : texCoordEnds.y;
                vec2 texCoord = mapTexture(mix(texCoordOutside, texCoordEnds, abs(n.y)));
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
