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
    float radius;
    float height;
    float zdist;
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
    float texCrop;
    float texScale;
    float texStretch;
    float texAngle;
    float texTwirl;
    vec2 texOffset;

        #define OBJECT_CENTER vec3(0.,1.,zdist)

        mat4 invOrient;

        mat4 rotationAxisAngle(vec3 v, float angle) {
            float s = sin(angle);
            float c = cos(angle);
            float ic = 1.0 - c;
            return mat4(v.x*v.x*ic + c,     v.y*v.x*ic - s*v.z, v.z*v.x*ic + s*v.y, 0.0,
                        v.x*v.y*ic + s*v.z, v.y*v.y*ic + c,     v.z*v.y*ic - s*v.x, 0.0,
                        v.x*v.z*ic - s*v.y, v.y*v.z*ic + s*v.x, v.z*v.z*ic + c,     0.0,
                        0.0,                0.0,                0.0,                1.0);
        }

        mat4 vecToVec(vec3 from, vec3 to) {
            float lf = length(from);
            float lt = length(to);
            if (lf < 1e-6 || lt < 1e-6) return mat4(1.,0.,0.,0., 0.,1.,0.,0., 0.,0.,1.,0., 0.,0.,0.,1.);
            vec3 w = cross(from / lf, to / lt);
            float lw = length(w);
            if (lw < 1e-6) return mat4(1.,0.,0.,0., 0.,1.,0.,0., 0.,0.,1.,0., 0.,0.,0.,1.);
            return rotationAxisAngle(w / lw, asin(clamp(lw, -1.0, 1.0)));
        }

        vec4 intersectTriPrismL(vec3 ro, vec3 rd, float R, float H) {
            float tN = -1e9;
            float tF = 1e9;
            vec3 hitN = vec3(0.0, 0.0, 1.0);
            float hr = R * 0.5;
            // Y slab: |y| <= H
            if (abs(rd.y) < 1e-7) {
                if (abs(ro.y) > H) return vec4(1000.0, 0.0, 0.0, 0.0);
            } else {
                float invY = 1.0 / rd.y;
                float ty1 = (-H - ro.y) * invY;
                float ty2 = (H - ro.y) * invY;
                float tn = min(ty1, ty2);
                float tf = max(ty1, ty2);
                tN = tn;
                hitN = vec3(0.0, invY < 0.0 ? 1.0 : -1.0, 0.0);
                tF = tf;
            }
            // 3 triangular side half-spaces in (x, z): dot(nm, p) <= hr
            vec3 p0 = vec3(0.866025, 0.0, -0.5);
            vec3 p1 = vec3(-0.866025, 0.0, -0.5);
            vec3 p2 = vec3(0.0, 0.0, 1.0);
            for (int i = 0; i < 3; i++) {
                vec3 nm = (i == 0) ? p0 : ((i == 1) ? p1 : p2);
                float num = hr - dot(nm, ro);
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
            if (tN < 0.0) return vec4(0.0, normalize(hitN));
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
                float dd = 1.0 - ((d - zdist + ds*0.5) / ds);
                return vec4(dd, dd, dd, 1.0) * a;
            } else if (shadingType == 4) {
                return vec4(n * 0.5 + 0.5, 1.0) * a;
            } else if (shadingType == 5) {
                float ds = max(radius,height)*2.5;
                float dd = 1.0 - ((d - zdist + ds*0.5) / ds);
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
            vec2 texScaleVec = (texStretch < 0.0)
                ? vec2(texScale - texStretch, texScale)
                : vec2(texScale, texScale + texStretch);
            texCoord += texOffset * 0.001;
            texCoord /= texScaleVec;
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
            vec3 roL = (vec4(oc, 1.) * invOrient).xyz;
            vec3 rdL = (vec4(rd, 0.) * invOrient).xyz;

            vec4 hit = intersectTriPrismL(roL, rdL, radius, height);
            if (hit.x >= 30.0) { gl_FragColor = vec4(0.); return; }
            float d = hit.x;
            vec3 n = hit.yzw;
            vec3 p = ro + rd * d;
            vec3 nn = normalize((invOrient * vec4(n, 0.)).xyz);

            vec4 texColor = vec4(0.);
            if (shadingType < 3) {
                vec4 pp = vec4(roL + rdL * d, 1.0);
                vec4 qq = pp * vecToVec(n, pp.xyz * vec3(0., 1., 0.));
                vec2 texCoord = mapTexture(mix(qq.zx, pp.xy, abs(n.z)));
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
