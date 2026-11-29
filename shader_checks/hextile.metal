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
    vec2 position;
    float size;
    float stretch;
    float lineWidth;
    float feather;
    float angle;
    bool maskToLayer;
    float texCrop;
    float texTwirl;
    int edges;
    bool screenSpace;



        const float PI = 3.14159;
        const float ulp = PI/240.;

        const vec2 hexRatio = vec2(1.0, 1.73);
        const vec2 hexRatioNorm = normalize(hexRatio);

        float hexDist(vec2 p) {
            return max(dot(abs(p), hexRatioNorm), abs(p.x));
        }

        void hexTile(vec2 st, thread vec2& uv, thread vec2& huv, thread vec2& id) {
            vec2 grid = mod(st, hexRatio)-hexRatio/2.;
            vec2 offsetGrid = mod(st-hexRatio/2., hexRatio)-hexRatio/2.;
            uv = length(grid) < length(offsetGrid) ? grid : offsetGrid;
            huv = vec2(atan(uv.x, uv.y), (.5-hexDist(uv))*2.);
            id = vec2(st.x-uv.x, st.y-uv.y);
        }

        mat2 rot(float a) {
            float c = cos(a);
            float s = sin(a);
            return mat2(
                c, -s,
                s, c
            );
        }

        vec2 l2s( vec2 v, mat4 acLTS ) {
            vec4 p = vec4(v, 0., 1.) * acLTS;
            return (abs(p.w) > 1e-4) ? (p.xy / p.w) : p.xy;
        }


        void main() {
            //vec4 texColor = texture2DCv(inputImg.texture,acScreenNorm);
            vec2 st;
            if(screenSpace) {
                st = acScreenNorm;
                st.y = 1.0  - st.y;
                st -= 0.5;
                st.x *= acScreenSize.x/acScreenSize.y;
            } else {
                st = acLayerNorm;
                st -= 0.5;
                st.x *= acLayerSize.x/acLayerSize.y;
            }

            vec2 scale = vec2(size/100., size/100. * stretch);
            vec2 pos = (position/500.) * vec2(1., -1.);

            st /= scale;

            st *= rot(angle * 0.0174533);

            pos *= rot(-angle * 0.0174533);

            vec2 modPos = mod(pos,hexRatio*2.);
            vec2 basePos = pos - modPos;
            vec2 stepPos = basePos;// hexRatio;
            st -= modPos;

            vec2 uv;
            vec2 huv;
            vec2 id;
            hexTile(st,uv,huv,id);

            id -= stepPos;// * vec2(1.,-1.);
            id += 1000.;

            //vec2 screenCoord;
            //screenCoord = st-uv;
            //screenCoord += modPos;
            //screenCoord *= rot(-angle * 0.0174533);
            //screenCoord *= scale;
            //screenCoord.x /= acLayerSize.x/acLayerSize.y;
            //screenCoord += 0.5;
            //screenCoord = l2s(screenCoord,acLayerToScreen);
            //vec4 centerColor = texture2DCv(inputImg.texture,screenCoord);

            float pp = lineWidth;
            //if( alphaScale ) {
            //    pp = max(1. - centerColor.a, lineWidth);
            //} else if (blendMode == 3) {
            //    pp = max(1. - step(0.001,centerColor.a), lineWidth);
            //} else {
            //    pp = lineWidth;
            //}
            //float p = smoothstep(pp,pp+(1.0-pp)*feather,huv.y);
            pp = ((pp-0.5) * (1.0+feather)) + 0.5;
            //pp *= 1.0 - feather;
            //pp += feather / 2.;
            float p = smoothstep(pp-feather/2.,pp+feather/2.,huv.y);

            vec4 color;

            float texTwirlRad = texTwirl * 0.0174533;
            float texTwirlCos = cos(texTwirlRad);
            float texTwirlSin = sin(texTwirlRad);
            mat2 texTwirlRot = mat2( texTwirlCos, -texTwirlSin, texTwirlSin, texTwirlCos );

            uv *= texCrop; // 1.25;
            uv *= texTwirlRot;
            uv.x /= acLayerSize.x/acLayerSize.y;
            if( edges == 3 ) {
                uv += 0.5;
                uv = mod(uv,vec2(1.0));
                uv -= 0.5;
                uv *= 1. - 2./min(acLayerSize.x,acLayerSize.y);
            }
            uv += 0.5;

            vec2 sampleUV = l2s(uv,acLayerToScreen);

            color = texture2DCv(inputImg.texture,sampleUV);
            if (edges == 3 && color.a < 0.001 && (sampleUV.x < 0.0 || sampleUV.x > 1.0 || sampleUV.y < 0.0 || sampleUV.y > 1.0)) {
                vec4 p0 = vec4(0.0, 0.0, 0.0, 1.0) * acScreenToLayer;
                vec4 p1 = vec4(1.0, 0.0, 0.0, 1.0) * acScreenToLayer;
                vec4 p2 = vec4(0.0, 1.0, 0.0, 1.0) * acScreenToLayer;
                vec4 p3 = vec4(1.0, 1.0, 0.0, 1.0) * acScreenToLayer;
                vec2 c0 = (abs(p0.w) > 1e-4) ? (p0.xy / p0.w) : p0.xy;
                vec2 c1 = (abs(p1.w) > 1e-4) ? (p1.xy / p1.w) : p1.xy;
                vec2 c2 = (abs(p2.w) > 1e-4) ? (p2.xy / p2.w) : p2.xy;
                vec2 c3 = (abs(p3.w) > 1e-4) ? (p3.xy / p3.w) : p3.xy;
                vec2 visMin = clamp(min(min(c0, c1), min(c2, c3)), vec2(0.0), vec2(1.0));
                vec2 visMax = clamp(max(max(c0, c1), max(c2, c3)), vec2(0.0), vec2(1.0));
                vec2 visSize = visMax - visMin;
                if (visSize.x > 1e-4 && visSize.y > 1e-4) {
                    vec2 fbUV = clamp(l2s(mix(visMin, visMax, clamp(uv, vec2(0.0), vec2(1.0))), acLayerToScreen), vec2(0.001), vec2(0.999));
                    color = texture2DCv(inputImg.texture, fbUV);
                }
            }

            //vec4 c = color * p;

            if( maskToLayer ) {
                p *= texture2DCv(inputImg.texture,acScreenNorm).a;
            }

            color *= p;

            //if( copyAlpha ) {
            //    color *= centerColor.a;
            //}

            //vec4 result;
            //if( blendMode==0 ) {                // normal
            //    color *= texColor.a;
            //    result = color + (texColor*(1.0-color.a));
            //} else if( blendMode==1 ) {         // multiply
            //    vec4 c = color + vec4(1.)*(1.-color.a);
            //    result = vec4((texColor.rgb/texColor.a)*c.rgb,1.0) * texColor.a;
            //} else if( blendMode==2 ) {         // screen
            //    result = vec4( 1.-((1.-(texColor.rgb/texColor.a))*(1.-color.rgb)),1.0) * texColor.a;
            //} else if( blendMode==3 ) {         // overflow
            //    result = color;
            //} else if( blendMode==4 ) {         // punchout
            //    result = texColor * (1.0-p);
            //} else if( blendMode==5 ) {         // overlay
            //    vec3 top = color.rgb / color.a;
            //    vec3 bot = texColor.rgb / texColor.a;
            //    vec3 t = smoothstep(0.5,0.5,bot);
            //    vec3 r3 =
            //            t * (1. - (1.-2.*(bot-0.5)) * (1.-top)) +
            //            (1.-t) * ((2.*bot) * top);
            //    vec4 r4 = vec4(r3, 1.0) * color.a * texColor.a;
            //    result = texColor * (1.-r4.a) + r4;
            //}

            gl_FragColor = color;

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
