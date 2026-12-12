#include <metal_stdlib>
using namespace metal;

struct MBLToolGPU {
    uint toolEnum;
    uint bypassed;
    uint pad0;
    uint pad1;
    float p[16];
};

struct MBLRunParams {
    uint width;
    uint height;
    uint startIdx;
    uint endIdx;
    uint flags; // bit0: convertInSRGB, bit1: convertOutSRGB, bit2: texIsSRGB
    uint isFinalPass;
    float masterStrength;
    float timeSec;
    MBLToolGPU tools[16];
};

struct MBLSpatialParams {
    uint width;
    uint height;
    uint toolEnum;
    uint auxMode; // bit0: inputIsSRGB
    float downsampleScale;
    float timeSec;
    float invW;
    float invH;
    float p[16];
};

struct MBLVertOut {
    float4 pos [[position]];
};

vertex MBLVertOut mbl_full_vert(uint vid [[vertex_id]]) {
    float2 pos[3] = {
        float2(-1.0f,  1.0f),
        float2( 3.0f,  1.0f),
        float2(-1.0f, -3.0f)
    };
    MBLVertOut out;
    out.pos = float4(pos[vid], 0.0f, 1.0f);
    return out;
}

inline float mbl_luma(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

// Exact CoreKernel_sRGB_to_Linear (0x69d0a0)
inline float3 mbl_srgb_to_lin(float3 c) {
    float3 linLow = c * 0.07739938f;
    float3 linHi = pow(max((max(c, float3(0.0f)) + 0.055f) * 0.9478673f, float3(1e-6f)), float3(2.4f));
    return max(select(linHi, linLow, c < 0.04045f), float3(0.0f));
}

// Exact CoreKernel_Linear_to_sRGB (0x69d960)
inline float3 mbl_lin_to_srgb(float3 c) {
    float3 sLow = c * 12.92f;
    float3 sHi = 1.055f * pow(max(c, float3(1e-6f)), float3(0.41666667f)) - 0.055f;
    return max(select(sHi, sLow, c < 0.0031308f), float3(0.0f));
}

// Exact Kodak Cineon Log used in ColorKernel_LogCurve / FourWayCC / FilmNeg / FilmPrint / Mojo / Renoiser
inline float3 mbl_lin_to_cineon(float3 c) {
    float3 x = (max(c, float3(0.0f)) + 0.00520825f) * 0.99481875f;
    return 0.66959924f + 0.08819238f * log(max(x, float3(1e-6f)));
}

inline float3 mbl_cineon_to_lin(float3 c) {
    float3 x = exp((c - 0.66959924f) * 11.33884811f) * 1.00520825f - 0.00520825f;
    return max(x, float3(0.0f));
}

// Exact quadratic S-blend helper from GlowKernel_HighlightsOnlyMask / ColorKernel_Duotone / FXKernel_FlareThreshold
inline float3 mbl_quad_s(float3 x) {
    float3 u = clamp(x, float3(0.0f), float3(1.0f));
    float3 lo = clamp(u * 2.0f, float3(0.0f), float3(1.0f));
    float3 hi = clamp(2.0f - u * 2.0f, float3(0.0f), float3(1.0f));
    return clamp(0.5f * lo * lo + 0.5f - 0.5f * hi * hi, float3(0.0f), float3(1.0f));
}

inline float mbl_quad_s1(float x) {
    float u = clamp(x, 0.0f, 1.0f);
    float lo = clamp(u * 2.0f, 0.0f, 1.0f);
    float hi = clamp(2.0f - u * 2.0f, 0.0f, 1.0f);
    return clamp(0.5f * lo * lo + 0.5f - 0.5f * hi * hi, 0.0f, 1.0f);
}

// Exact two-half symmetric power falloff from FXKernel_Gradient / FilmKernel_Mojo
inline float mbl_two_half_pow(float t, float p) {
    float u = clamp(t, 0.0f, 1.0f);
    float pw = max(p, 0.01f);
    if (u < 0.5f) return 0.5f * pow(max(u * 2.0f, 1e-6f), pw);
    return 1.0f - 0.5f * pow(max((1.0f - u) * 2.0f, 1e-6f), pw);
}

inline float3 mbl_sample_straight(texture2d<float, access::sample> tex, sampler samp, float2 uv, uint isSRGB) {
    float4 s = tex.sample(samp, uv);
    float3 c = (s.a > 1e-5f) ? (s.rgb / s.a) : float3(0.0f);
    return (isSRGB != 0u) ? mbl_srgb_to_lin(c) : c;
}

inline float mbl_hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031f);
    p3 += dot(p3, p3.yzx + 33.33f);
    return fract((p3.x + p3.y) * p3.z);
}

inline float mbl_box_muller(float2 p, float seed) {
    float u1 = clamp(mbl_hash12(p + float2(seed, seed * 1.37f)), 1e-4f, 0.9999f);
    float u2 = mbl_hash12(p * 1.73f + float2(seed * 2.11f, 5.7f));
    return sqrt(-2.0f * log(u1)) * cos(6.2831853f * u2) * 0.35f;
}

inline float3 mbl_sample_lut_atlas(texture2d<float, access::sample> lutTex, sampler sampLin, int lutIdx, float3 uvw) {
    float3 q = clamp(uvw, float3(0.0f), float3(1.0f)) * 11.0f;
    float b0 = floor(q.z);
    float b1 = min(b0 + 1.0f, 11.0f);
    float bf = q.z - b0;
    float invW = 1.0f / 144.0f;
    float invH = 1.0f / 504.0f;
    float v = (float(lutIdx) * 12.0f + q.y + 0.5f) * invH;
    float3 c0 = lutTex.sample(sampLin, float2((b0 * 12.0f + q.x + 0.5f) * invW, v)).rgb;
    float3 c1 = lutTex.sample(sampLin, float2((b1 * 12.0f + q.x + 0.5f) * invW, v)).rgb;
    return mix(c0, c1, bf);
}

// Exact ColorKernel_HueRotation HDR-preserving HSL
inline float3 mbl_rgb_to_hsl_unit(float3 c) {
    float maxC = max(c.r, max(c.g, c.b));
    float minC = min(c.r, min(c.g, c.b));
    float d = maxC - minC;
    float l = 0.5f * (maxC + minC);
    float s = (d > 1e-5f) ? (d / max(1.0f - abs(2.0f * l - 1.0f), 1e-5f)) : 0.0f;
    float h = 0.0f;
    if (d > 1e-5f) {
        if (maxC == c.r) h = (c.g - c.b) / d + (c.g < c.b ? 6.0f : 0.0f);
        else if (maxC == c.g) h = (c.b - c.r) / d + 2.0f;
        else h = (c.r - c.g) / d + 4.0f;
        h /= 6.0f;
    }
    return float3(h, clamp(s, 0.0f, 1.0f), clamp(l, 0.0f, 1.0f));
}

inline float mbl_hue_to_rgb(float p, float q, float t) {
    if (t < 0.0f) t += 1.0f;
    if (t > 1.0f) t -= 1.0f;
    if (t < 1.0f / 6.0f) return p + (q - p) * 6.0f * t;
    if (t < 0.5f) return q;
    if (t < 2.0f / 3.0f) return p + (q - p) * (2.0f / 3.0f - t) * 6.0f;
    return p;
}

inline float3 mbl_hsl_to_rgb_unit(float3 hsl) {
    float h = hsl.x;
    float s = hsl.y;
    float l = hsl.z;
    if (s <= 1e-5f) return float3(l);
    float q = (l < 0.5f) ? (l * (1.0f + s)) : (l + s - l * s);
    float p = 2.0f * l - q;
    return float3(
        mbl_hue_to_rgb(p, q, h + 1.0f / 3.0f),
        mbl_hue_to_rgb(p, q, h),
        mbl_hue_to_rgb(p, q, h - 1.0f / 3.0f)
    );
}

inline float3 mbl_hue_rotate_hdr(float3 c, float hueShift01) {
    float maxC = max(c.r, max(c.g, c.b));
    float scale = (maxC > 1.0f) ? maxC : 1.0f;
    float3 u = max(c / scale, float3(0.0f));
    float3 hsl = mbl_rgb_to_hsl_unit(u);
    hsl.x = fract(hsl.x + hueShift01);
    return mbl_hsl_to_rgb_unit(hsl) * scale;
}

// Exact FXKernel_Gradient mask
inline float mbl_line_grad_mask(float2 uv, float x1, float y1, float x2, float y2, float falloff) {
    float2 p1 = float2(x1, -y1) * 0.005f + 0.5f;
    float2 p2 = float2(x2, -y2) * 0.005f + 0.5f;
    float2 dir = p2 - p1;
    float len2 = dot(dir, dir);
    if (len2 < 1e-5f) return 0.5f;
    float t = clamp(dot(uv - p1, dir) / len2, 0.0f, 1.0f);
    float pw = 1.0f + clamp(1.0f - falloff, 0.0f, 1.0f) * 3.0f;
    return 1.0f - mbl_two_half_pow(t, pw);
}

// Exact FXKernel_EllipseMask
inline float mbl_spot_mask(float2 uv, float cx, float cy, float radius, float spread, float falloff, float aspect, float w, float h) {
    float2 center = float2(cx, -cy) * 0.005f + 0.5f;
    float2 d = uv - center;
    float imgAspect = (h > 0.0f) ? (w / h) : 1.0f;
    d.x *= imgAspect / max(aspect, 0.1f);
    float rad = length(d) / max(radius * 0.5f, 0.02f);
    float inner = clamp(spread * 0.8f, 0.01f, 0.999f);
    float t = clamp((rad - inner) / max(1.0f - inner, 0.001f), 0.0f, 1.0f);
    float soft = clamp(falloff, 0.05f, 1.0f);
    return exp(2.0f * (1.0f - t) * log(max(1.0f - t, 1e-4f))) * (1.0f - t * (1.0f - soft) * 0.15f);
}

// Exact Algorithm::Contrast (0x180417b70) + ColorKernel_ColorContrast (0x10590f0)
inline float3 mbl_apply_contrast_pivot(float3 c, float contrast, float pivot, float expComp) {
    float piv = max(pivot, 0.001f);
    float k = (contrast < 0.0f) ? (1.0f / max(1.0f - contrast, 0.05f)) : (1.0f + contrast);
    float invPiv = 1.0f / piv;
    float gain = piv * exp2(expComp);
    return pow(max(c * invPiv, float3(1e-6f)), float3(k)) * gain;
}

inline float3 mbl_apply_temp_tint(float3 c, float tempVal, float tintVal) {
    float t = tempVal * 0.006f;
    float tn = tintVal * 0.006f;
    float3 gain = float3(exp2(t + tn * 0.35f), exp2(-tn * 0.65f), exp2(-t + tn * 0.35f));
    return max(c * gain, float3(0.0f));
}

// Exact FXKernel_Shoulder2 (0x12818a0)
inline float3 mbl_shoulder2_tanh(float3 c, float strength) {
    float3 clamped = min(max(c, float3(0.0f)), float3(5.0f));
    return c + (tanh(clamped) - clamped) * clamp(strength, 0.0f, 1.0f);
}

// Exact ColorKernel_Duotone gamut clip helper (0x105fdb0)
inline float3 mbl_duotone_shift(float3 src, float3 tgt) {
    float lSrc = dot(src, float3(0.30f, 0.59f, 0.11f));
    float lTgt = dot(tgt, float3(0.30f, 0.59f, 0.11f));
    float3 res = tgt + (lSrc - lTgt);
    float l = dot(res, float3(0.30f, 0.59f, 0.11f));
    float minC = min(res.r, min(res.g, res.b));
    if (minC < 0.0f) {
        float inv = 1.0f / max(l - minC, 1e-5f);
        res = l + (res - l) * l * inv;
    }
    float maxC = max(res.r, max(res.g, res.b));
    if (maxC > 1.0f) {
        float inv = 1.0f / max(maxC - l, 1e-5f);
        res = l + (res - l) * (1.0f - l) * inv;
    }
    return res;
}

// Exact ColorKernel_LogCurve (0x105dc90)
inline float3 mbl_eval_scurve(float3 c, float contrast, float midpoint, float brightness, float blackPt, float whitePt, float isLog) {
    float3 v = (isLog > 0.5f) ? mbl_lin_to_cineon(c) : mbl_lin_to_srgb(c);
    float bp = clamp(blackPt, 0.0f, 0.49f);
    float wp = max(whitePt, bp + 0.02f);
    float3 t = clamp((v - bp) / (wp - bp), float3(0.0f), float3(1.0f));
    float k = max(contrast, 0.05f);
    float mp = clamp(midpoint, 0.05f, 0.95f);
    float3 low = mp * pow(max(t / mp, float3(1e-6f)), float3(k));
    float3 high = mp + (1.0f - mp) * (1.0f - pow(max((1.0f - t) / (1.0f - mp), float3(1e-6f)), float3(k)));
    float3 s = select(high, low, t < mp);
    float gamma = -log2(clamp(brightness, 0.02f, 0.98f));
    float3 outV = pow(max(s, float3(1e-6f)), float3(gamma));
    return (isLog > 0.5f) ? mbl_cineon_to_lin(outV) : mbl_srgb_to_lin(outV);
}

inline float3 mbl_eval_point_tool(
    uint toolEnum,
    constant float *p,
    float3 c,
    float2 uv,
    texture2d<float, access::sample> tex,
    texture2d<float, access::sample> lutTex,
    sampler samp,
    float invW,
    float invH,
    uint width,
    uint height,
    uint texIsSRGB
) {
    (void)invW;
    (void)invH;
    float fw = float(width);
    float fh = float(height);

    switch (toolEnum) {
        case 0: { // expo: Exposure (p[0]=Stops)
            return c * exp2(p[0]);
        }
        case 1: { // cont: Contrast (p[0]=Contrast, p[1]=Pivot, p[2]=ExpComp)
            return mbl_apply_contrast_pivot(c, p[0], p[1], p[2]);
        }
        case 2: { // mono: Black & White (p[0..2]=R,G,B Component)
            float g = max(dot(c, float3(p[0], p[1], p[2])), 0.0f);
            return float3(g);
        }
        case 3: { // grad: Gradient (p[0..3]=X1,Y1,X2,Y2, p[4]=Falloff, p[5]=Amount, p[6]=ExpComp, p[7..9]=RGB)
            float m = mbl_line_grad_mask(uv, p[0], p[1], p[2], p[3], p[4]) * clamp(p[5] * 0.01f, 0.0f, 1.0f);
            float3 tintLin = mbl_srgb_to_lin(float3(p[7], p[8], p[9]));
            float3 tinted = c * tintLin * exp2(p[6]);
            return mix(c, tinted, m);
        }
        case 4: { // grex: Grad Exposure (p[0]=Stops, p[1..4]=X1,Y1,X2,Y2, p[5]=Falloff, p[6]=Strength, p[7..9]=RGB)
            float m = mbl_line_grad_mask(uv, p[1], p[2], p[3], p[4], p[5]) * clamp(p[6] * 0.01f, 0.0f, 1.0f);
            float3 tintLin = mbl_srgb_to_lin(float3(p[7], p[8], p[9]));
            float3 tinted = c * exp2(p[0]) * tintLin;
            return mix(c, tinted, m);
        }
        case 5: { // spex: Spot Exposure
            float m = mbl_spot_mask(uv, p[1], p[2], p[3], p[4], p[5], p[10], fw, fh);
            if (p[11] > 0.5f) m = 1.0f - m;
            m *= clamp(p[6] * 0.01f, 0.0f, 1.0f);
            float3 tintLin = mbl_srgb_to_lin(float3(p[7], p[8], p[9]));
            float3 tinted = c * exp2(p[0]) * tintLin;
            return mix(c, tinted, m);
        }
        case 6: { // shfl: Fill Light (Algorithm::ShadowFill: fill*0.03, linear light color, 0.454545 perceptual shadow)
            float amt = max(p[0] * 0.03f, 0.0f);
            float3 lightLin = mbl_srgb_to_lin(float3(p[1], p[2], p[3]));
            float l = pow(clamp(mbl_luma(c), 0.0f, 1.0f), 0.45454545f);
            float shadowW = pow(clamp(1.0f - l, 0.0f, 1.0f), 1.5f);
            return c + shadowW * amt * lightLin * (c + 0.12f);
        }
        case 7: { // ssfl: Spot Fill
            float m = mbl_spot_mask(uv, p[1], p[2], p[3], p[4], p[5], p[10], fw, fh) * clamp(p[6] * 0.01f, 0.0f, 1.0f);
            float amt = max(p[0] * 0.03f, 0.0f);
            float3 lightLin = mbl_srgb_to_lin(float3(p[7], p[8], p[9]));
            float l = pow(clamp(mbl_luma(c), 0.0f, 1.0f), 0.45454545f);
            float shadowW = pow(clamp(1.0f - l, 0.0f, 1.0f), 1.5f);
            float3 filled = c + shadowW * amt * lightLin * (c + 0.12f);
            return mix(c, filled, m);
        }
        case 8: { // shad: Shadows/Highlights (FilmKernel_ShadowsHighlights3 @ 0x1467010)
            float3 srgb = clamp(mbl_lin_to_srgb(c), float3(0.0f), float3(1.0f));
            float3 s = mbl_quad_s(srgb);
            float sh = mbl_luma(pow(max(1.0f - s, float3(1e-6f)), float3(1.6f)));
            float hi = mbl_luma(pow(max(s, float3(1e-6f)), float3(1.6f)));
            float gain = exp2(p[0] * sh * 1.4f + p[1] * hi * 1.25f);
            return max(c * gain, float3(0.0f));
        }
        case 11: { // chab: Chromatic Aberration (FXKernel_ChromAb @ 0x1288c00)
            float2 off = uv - 0.5f;
            float r = mbl_sample_straight(tex, samp, clamp(0.5f + off * (1.0f + p[0] * 0.012f), 0.0f, 1.0f), texIsSRGB).r;
            float g = mbl_sample_straight(tex, samp, clamp(0.5f + off * (1.0f + p[1] * 0.012f), 0.0f, 1.0f), texIsSRGB).g;
            float b = mbl_sample_straight(tex, samp, clamp(0.5f + off * (1.0f + p[2] * 0.012f), 0.0f, 1.0f), texIsSRGB).b;
            return float3(r, g, b);
        }
        case 12: { // lenv: Lens Vignette (ColorKernel_LensVignette @ 0x105c590)
            float2 center = float2(p[3], -p[4]) * 0.005f + 0.5f;
            float2 d = (uv - center) * 2.0f;
            float imgAspect = (fh > 0.0f) ? (fw / fh) : 1.0f;
            d.x *= mix(imgAspect / max(p[5], 0.1f), 1.0f, clamp(p[6], 0.0f, 1.0f));
            float dist = length(d);
            float radScale = mix(0.62f, 1.38f, clamp(p[0] * 0.01f, 0.0f, 1.0f));
            float t = clamp(1.0f - dist * radScale * 0.65f, 0.0f, 1.0f);
            float vigCurve = pow(max(0.5f * max(t, 0.5f) - 0.25f + min(t, 0.5f), 1e-5f), 1.35f);
            float hiProtect = clamp(p[2] * 0.01f, 0.0f, 1.0f);
            float3 srgb = mbl_lin_to_srgb(c);
            float lLight = 0.5f * (min(srgb.r, min(srgb.g, srgb.b)) + max(srgb.r, max(srgb.g, srgb.b)));
            float hiMask = clamp((lLight - 0.75f) * 4.0f, 0.0f, 1.0f);
            float vigFinal = mix(vigCurve, max(1.0f - (1.0f - vigCurve) * (1.0f - hiMask * hiMask), 0.0f), hiProtect);
            float amt = clamp(p[1] * 0.01f, -1.0f, 1.0f);
            if (amt < 0.0f) {
                return max(c + (c * (6.0f - 5.0f * vigFinal) - c) * (-amt), float3(0.0f));
            }
            return max(c + (c * vigFinal - c) * amt, float3(0.0f));
        }
        case 13: { // lnsd: Lens Distortion (FilmKernel_LensDistortPos/Neg @ 0x1462170)
            float2 q = (uv - 0.5f) * 2.0f;
            float imgAspect = (fh > 0.0f) ? (fw / fh) : 1.0f;
            float2 qa = float2(q.x * imgAspect, q.y);
            float r = length(qa);
            float dead = clamp(p[1] * 0.008f, 0.0f, 0.8f);
            float rEff = max(r - dead, 0.0f);
            float r2 = (dead > 0.0f) ? (rEff * rEff / max((1.0f - dead) * (1.0f - dead), 0.01f)) : dot(qa, qa);
            float k = p[0] * 0.0085f;
            float scale = (p[0] >= 0.0f) ? (1.0f + k * r2) : ((1.0f + k) + (-k) * r2);
            float2 suv = clamp(q * scale * 0.5f + 0.5f, 0.0f, 1.0f);
            return mbl_sample_straight(tex, samp, suv, texIsSRGB);
        }
        case 19: { // csta: Colorista (LGG2 + ThreeWayCC + Shoulder2 + HDR Hue/Sat)
            float str = clamp(p[0] * 0.01f, 0.0f, 1.0f);
            float3 x = c * exp2(p[1]);
            x = mbl_apply_temp_tint(x, p[2], p[3]);
            x = mbl_apply_contrast_pivot(x, p[4] * 0.01f, 0.18f, 0.0f);
            float l = mbl_luma(x);
            float shW = clamp((0.35f - l) * 2.8f, 0.0f, 1.0f);
            float hiW = clamp((l - 0.55f) * 2.2f, 0.0f, 1.0f);
            float midW = clamp(1.0f - shW - hiW, 0.0f, 1.0f);
            float3 shCol = float3(p[8], p[9], p[10]);
            float3 midCol = float3(p[11], p[12], p[13]);
            x = x * (1.0f + (midCol - 1.0f) * midW) * (1.0f + (shCol - 1.0f) * shW) * mix(1.0f, p[14], hiW);
            x = max(x + p[15] * 0.0018f * shW, float3(0.0f));
            if (p[5] > 0.5f) {
                x = mbl_shoulder2_tanh(x, p[5] * 0.01f);
            }
            if (abs(p[7]) > 0.1f) x = mbl_hue_rotate_hdr(x, p[7] / 360.0f);
            float nl = mbl_luma(x);
            x = max(nl + (x - nl) * (p[6] * 0.01f), float3(0.0f));
            return mix(c, x, str);
        }
        case 21: { // 4way: 4-Way Color (ColorKernel_FourWayCC @ 0x1063120 in Cineon Log)
            float str = clamp(p[2] * 0.01f, 0.0f, 1.0f);
            float3 x = mbl_apply_contrast_pivot(c * exp2(p[0]), p[1] * 0.01f, 0.18f, 0.0f);
            float3 clog = mbl_lin_to_cineon(x);
            float l = dot(clog, float3(0.309804f, 0.607843f, 0.082353f));
            float mp = clamp(p[15], 0.15f, 0.85f);
            float shW = clamp(1.0f - smoothstep(0.0f, mp + 0.12f, l), 0.0f, 1.0f);
            float hiW = clamp(smoothstep(mp - 0.12f, 1.0f, l), 0.0f, 1.0f);
            float midW = max(0.0f, 1.0f - shW - hiW);
            float3 shOff = (float3(p[3], p[4], p[5]) - 0.5f) * 0.35f;
            float3 midOff = (float3(p[7], p[8], p[9]) - 0.5f) * 0.45f;
            float3 hiOff = (float3(p[11], p[12], p[13]) - 0.5f) * 0.55f;
            float3 graded = clog + shW * shOff + midW * midOff + hiW * hiOff;
            float satScale = shW * (p[6] * 0.01f) + midW * (p[10] * 0.01f) + hiW * (p[14] * 0.01f);
            float gl = dot(graded, float3(0.309804f, 0.607843f, 0.082353f));
            graded = gl + (graded - gl) * satScale;
            return mix(c, mbl_cineon_to_lin(graded), str);
        }
        case 22: { // husa: Hue/Saturation (ColorKernel_HueRotation + ColorKernel_Saturation)
            float3 x = (abs(p[0]) > 0.1f) ? mbl_hue_rotate_hdr(c, p[0] / 360.0f) : c;
            float l = dot(x, float3(p[2], p[3], p[4]));
            return max(l + (x - l) * (p[1] * 0.01f), float3(0.0f));
        }
        case 23: { // mjo2: Mojo II (Cineon + LBO 40/41 + FilmKernel_Mojo @ 0x146ebc0)
            float str = clamp(p[11] * 0.01f, 0.0f, 1.0f);
            float3 x = mbl_apply_temp_tint(c * exp2(p[7]), p[8], p[9]);
            float3 clog = clamp(mbl_lin_to_cineon(x), float3(0.0f), float3(1.0f));
            float3 blLut = mbl_sample_lut_atlas(lutTex, samp, 40, clog);
            float3 skLut = mbl_sample_lut_atlas(lutTex, samp, 41, clog);
            float mojo = clamp(p[0] * 0.01f, 0.0f, 1.0f);
            float skinSq = clamp(p[6] * 0.01f, 0.0f, 1.0f);
            float blueSq = clamp(p[5] * 0.01f, 0.0f, 1.0f);
            float skinMask = clamp((clog.r - clog.b) * 3.5f, 0.0f, 1.0f);
            float3 mojoMix = mix(blLut, skLut, skinMask * skinSq);
            float3 graded = mix(clog, mojoMix, mojo * 0.85f);
            // Blue squeeze + skin yellow/pink
            graded.b = mix(graded.b, min(graded.b, dot(graded, float3(0.30f, 0.59f, 0.11f)) + 0.04f), blueSq * 0.45f);
            graded += skinMask * (p[10] * 0.0005f) * float3(0.0f, -1.0f, 1.0f);
            // Punch (two-half power)
            float punchPw = 1.0f + p[2] * 0.008f;
            graded = float3(mbl_two_half_pow(graded.r, punchPw), mbl_two_half_pow(graded.g, punchPw), mbl_two_half_pow(graded.b, punchPw));
            // Bleach + Fade
            float bl = clamp(p[3] * 0.01f, -0.5f, 1.0f);
            float gl = dot(graded, float3(0.2126f, 0.7152f, 0.0722f));
            graded = mix(graded, float3(gl), clamp(bl * 0.65f, 0.0f, 0.85f));
            graded = clamp(graded + p[4] * 0.0015f, float3(0.0f), float3(1.0f));
            float3 linOut = mbl_cineon_to_lin(graded);
            if (abs(p[1]) > 0.1f) linOut = mbl_hue_rotate_hdr(linOut, p[1] * 0.0015f);
            return mix(c, linOut, str);
        }
        case 24: { // lutc: Real 3D .cube LUTs (indices 26..39)
            float str = clamp(p[2] * 0.01f, 0.0f, 1.0f);
            int gMode = int(p[1] + 0.5f);
            float3 work = c;
            if (gMode == 0 || gMode == 1 || gMode == 4 || gMode == 5) {
                work = mbl_lin_to_srgb(c);
            } else if (gMode == 3 || gMode == 6 || gMode == 7 || gMode == 8) {
                work = mbl_lin_to_cineon(c);
            }
            int idx = 26 + clamp(int(p[0] + 0.5f), 0, 13);
            float3 lutOut = mbl_sample_lut_atlas(lutTex, samp, idx, work);
            if (gMode == 0 || gMode == 1 || gMode == 4 || gMode == 5) {
                lutOut = mbl_srgb_to_lin(lutOut);
            } else if (gMode == 3 || gMode == 6 || gMode == 7 || gMode == 8) {
                lutOut = mbl_cineon_to_lin(lutOut);
            }
            return mix(c, max(lutOut, float3(0.0f)), str);
        }
        case 25: { // huey: Huenity (ExpKernel_Huenity @ 0x11ca3d0)
            float3 srgb = clamp(mbl_lin_to_srgb(c), float3(0.0f), float3(1.0f));
            float3 hsl = mbl_rgb_to_hsl_unit(srgb);
            float dh = abs(hsl.x - p[3]);
            dh = min(dh, 1.0f - dh);
            float mh = 1.0f - smoothstep(p[4] * 0.5f, p[4] * 0.5f + max(p[5] * 0.25f, 0.015f), dh);
            float ms = 1.0f - smoothstep(p[7] * 0.5f, p[7] * 0.5f + max(p[8] * 0.25f, 0.015f), abs(hsl.y - p[6]));
            float ml = (p[13] > 0.5f) ? (1.0f - smoothstep(p[10] * 0.5f, p[10] * 0.5f + max(p[11] * 0.25f, 0.015f), abs(hsl.z - p[9]))) : 1.0f;
            float mask = mh * ms * ml * clamp(p[0] * 0.01f, 0.0f, 1.0f);
            float3 targetHsl = float3(
                mix(hsl.x, p[3], clamp(p[1] * 0.01f, 0.0f, 1.0f)),
                mix(hsl.y, p[6], clamp(p[2] * 0.01f, 0.0f, 1.0f)),
                hsl.z
            );
            return mix(c, mbl_srgb_to_lin(mbl_hsl_to_rgb_unit(targetHsl)), mask);
        }
        case 26: { // cmap: Color Remap (ExpKernel_ColorMap2 @ 0x11c38d0)
            float3 src = mbl_srgb_to_lin(float3(p[2], p[3], p[4]));
            float3 dst = mbl_srgb_to_lin(float3(p[5], p[6], p[7]));
            float d = distance(mbl_lin_to_srgb(c), float3(p[2], p[3], p[4]));
            float radius = mix(0.12f, 0.85f, clamp(p[9] * 0.01f, 0.0f, 1.0f));
            float w = exp(-(d * d) / max(radius * radius * 0.35f, 0.01f)) * clamp(p[1] * 0.01f, 0.0f, 1.0f);
            float3 mapped = max(c + (dst - src), float3(0.0f));
            float l0 = mbl_luma(c);
            float l1 = max(mbl_luma(mapped), 1e-4f);
            mapped = mix(mapped, mapped * (l0 / l1), clamp(p[8] * 0.01f, 0.0f, 1.0f));
            return mix(c, mapped, w);
        }
        case 27: { // cmix: Channel Mixer (ExpKernel_ChannelMixer @ 0x11c8620)
            float str = clamp(p[1] * 0.01f, 0.0f, 1.0f);
            float norm = clamp(p[0] * 0.01f, 0.0f, 1.0f);
            float3 res;
            if (p[2] > 0.5f) {
                float3 w = float3(p[3], p[4], p[5]);
                float s = w.x + w.y + w.z;
                if (norm > 0.0f && abs(s) > 1e-4f) w = mix(w, w / s, norm);
                res = float3(dot(c, w));
            } else {
                float3 rw = float3(p[6], p[7], p[8]);
                float3 gw = float3(p[9], p[10], p[11]);
                float3 bw = float3(p[12], p[13], p[14]);
                if (norm > 0.0f) {
                    if (abs(rw.x + rw.y + rw.z) > 1e-4f) rw = mix(rw, rw / (rw.x + rw.y + rw.z), norm);
                    if (abs(gw.x + gw.y + gw.z) > 1e-4f) gw = mix(gw, gw / (gw.x + gw.y + gw.z), norm);
                    if (abs(bw.x + bw.y + bw.z) > 1e-4f) bw = mix(bw, bw / (bw.x + bw.y + bw.z), norm);
                }
                res = float3(dot(c, rw), dot(c, gw), dot(c, bw));
            }
            return mix(c, max(res, float3(0.0f)), str);
        }
        case 28: { // fltr: Color Blend
            return max(c * mbl_srgb_to_lin(float3(p[0], p[1], p[2])) * exp2(p[3]), float3(0.0f));
        }
        case 29: { // duto: Duotone (exact ColorKernel_Duotone @ 0x105fdb0)
            float3 s = clamp(mbl_lin_to_srgb(c), float3(0.0f), float3(1.0f));
            float light = clamp(0.5f * (min(s.r, min(s.g, s.b)) + max(s.r, max(s.g, s.b))), 0.0f, 1.0f);
            float bal = clamp(p[8] * 0.01f, 0.05f, 0.95f);
            float w = mbl_quad_s1((light - (bal - 0.35f)) / 0.70f);
            float3 hiShifted = mix(s, mbl_duotone_shift(s, float3(p[0], p[1], p[2])), clamp(p[3] * 0.01f, 0.0f, 1.0f));
            float3 shShifted = mix(s, mbl_duotone_shift(s, float3(p[4], p[5], p[6])), clamp(p[7] * 0.01f, 0.0f, 1.0f));
            return mbl_srgb_to_lin(mix(shShifted, hiShifted, w));
        }
        case 30: { // logc: S Curve (exact ColorKernel_LogCurve @ 0x105dc90)
            return mbl_eval_scurve(c, p[0], p[1], p[2], p[3], p[4], p[5]);
        }
        case 31: { // filn: Film Negative (22 embedded FTL/*.cube LUTs + FilmKernel_FilmNeg @ 0x14699b0)
            float str = clamp(p[8] * 0.01f, 0.0f, 1.0f);
            float3 x = mbl_apply_temp_tint(c * exp2(p[3]), p[1], p[2]);
            float3 clog = clamp(mbl_lin_to_cineon(x), float3(0.0f), float3(1.0f));
            int stock = clamp(int(p[0] + 0.5f), 0, 21);
            float3 graded = mbl_sample_lut_atlas(lutTex, samp, stock, clog);
            // Cineon contrast around 0.445 middle-gray + vintage/modern curve
            float ck = 1.0f + p[4] * 0.008f;
            graded = clamp((graded - 0.445f) * ck + 0.445f + p[6] * 0.00025f, float3(0.0f), float3(1.2f));
            if (p[7] > 0.5f) {
                float n = mbl_box_muller(uv * float2(fw, fh), fract(p[0] * 3.7f));
                graded += n * (p[7] * 0.00085f);
            }
            float l = dot(graded, float3(0.309804f, 0.607843f, 0.082353f));
            graded = l + (graded - l) * (p[5] * 0.01f);
            return mix(c, mbl_cineon_to_lin(graded), str);
        }
        case 33: { // filp: Film Print (4 embedded FTL/PNT_*.cube LUTs + FilmKernel_FilmPrint @ 0x146b650)
            float str = clamp(p[9] * 0.01f, 0.0f, 1.0f);
            float3 x = mbl_apply_temp_tint(c * exp2(p[3]), p[1], p[2]);
            float3 clog = clamp(mbl_lin_to_cineon(x), float3(0.0f), float3(1.0f));
            int stock = 22 + clamp(int(p[0] + 0.5f), 0, 3);
            float3 graded = mbl_sample_lut_atlas(lutTex, samp, stock, clog);
            float ck = 1.0f + p[4] * 0.008f;
            graded = clamp((graded - 0.5f) * ck + 0.5f + p[7] * 0.00025f, float3(0.0f), float3(1.2f));
            float skinMask = clamp((graded.r - graded.b) * 2.5f, 0.0f, 1.0f);
            graded += skinMask * (p[6] * 0.0012f) * float3(1.0f, 0.35f, -0.55f);
            if (p[8] > 0.5f) {
                float n = mbl_box_muller(uv * float2(fw, fh), 7.1f);
                graded += n * (p[8] * 0.00065f);
            }
            float l = dot(graded, float3(0.309804f, 0.607843f, 0.082353f));
            graded = clamp(l + (graded - l) * (p[5] * 0.01f), float3(0.0f), float3(1.2f));
            return mix(c, mbl_srgb_to_lin(graded), str);
        }
        case 35: { // blby: Print Bleach Bypass (exact ColorKernel_BleachBypass @ 0x105a1b0)
            float sil = clamp(p[0] * 0.01f, 0.0f, 1.0f);
            float l = mbl_luma(c);
            float3 bleach = c * l;
            return max(mix(c, bleach, sil) * exp2(p[1]), float3(0.0f));
        }
        case 36: { // 2stp: 2-Strip Process (exact Algorithm::TwoStripProcess @ 0x18042a430)
            float gs = clamp(p[0] * 0.01f, 0.0f, 1.0f);
            float gb = mix(c.b, c.g, gs);
            return max(float3(c.r, gb, gb) * exp2(p[1]), float3(0.0f));
        }
        case 38: { // shol: Shoulder (exact FXKernel_Shoulder @ 0x1281050)
            float str = clamp(p[2] * 0.01f, 0.0f, 1.0f);
            float rs = p[0];
            float span = max(p[1] - rs, 0.01f);
            float3 u = (c - rs) / span;
            float3 comp = select(u / (1.0f + max(u, float3(0.0f))), u, u < 0.0f);
            float3 outC = rs + (u + (comp - u) * str) * span;
            return max(outC, float3(0.0f));
        }
        default:
            return c;
    }
}

fragment float4 mbl_point_run_frag(
    MBLVertOut in [[stage_in]],
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::sample> origTex [[texture(1)]],
    texture2d<float, access::sample> lutTex [[texture(2)]],
    constant MBLRunParams& rp [[buffer(0)]])
{
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = in.pos.xy / float2(float(rp.width), float(rp.height));
    float4 src = srcTex.sample(sampLin, uv);
    float4 orig = origTex.sample(sampLin, uv);
    float invW = 1.0f / max(float(rp.width), 1.0f);
    float invH = 1.0f / max(float(rp.height), 1.0f);

    float3 col = (src.a > 1e-5f) ? (src.rgb / src.a) : float3(0.0f);
    if ((rp.flags & 1u) != 0u) {
        col = mbl_srgb_to_lin(col);
    }

    uint texIsSRGB = (rp.flags & 4u) ? 1u : 0u;
    uint endIdx = min(rp.endIdx, 16u);
    for (uint i = rp.startIdx; i < endIdx; ++i) {
        if (rp.tools[i].bypassed != 0u) continue;
        col = mbl_eval_point_tool(rp.tools[i].toolEnum, rp.tools[i].p, col, uv, srcTex, lutTex, sampLin, invW, invH, rp.width, rp.height, texIsSRGB);
    }

    float outAlpha = src.a;
    if (rp.isFinalPass != 0u) {
        if ((rp.flags & 2u) != 0u) {
            col = mbl_lin_to_srgb(col);
        }
        float3 origStraight = (orig.a > 1e-5f) ? (orig.rgb / orig.a) : float3(0.0f);
        float str = clamp(rp.masterStrength, 0.0f, 1.0f);
        col = mix(origStraight, col, str);
        outAlpha = mix(orig.a, outAlpha, str);
        col = clamp(col, float3(0.0f), float3(1.0f));
    }
    return float4(col * outAlpha, outAlpha);
}

kernel void mbl_point_run_comp(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    texture2d<float, access::sample> lutTex [[texture(2)]],
    constant MBLRunParams& rp [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= rp.width || gid.y >= rp.height) return;
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(rp.width), float(rp.height));
    float4 src = srcTex.sample(sampLin, uv);
    float invW = 1.0f / max(float(rp.width), 1.0f);
    float invH = 1.0f / max(float(rp.height), 1.0f);

    float3 col = (src.a > 1e-5f) ? (src.rgb / src.a) : float3(0.0f);
    if ((rp.flags & 1u) != 0u) {
        col = mbl_srgb_to_lin(col);
    }
    uint texIsSRGB = (rp.flags & 4u) ? 1u : 0u;
    uint endIdx = min(rp.endIdx, 16u);
    for (uint i = rp.startIdx; i < endIdx; ++i) {
        if (rp.tools[i].bypassed != 0u) continue;
        col = mbl_eval_point_tool(rp.tools[i].toolEnum, rp.tools[i].p, col, uv, srcTex, lutTex, sampLin, invW, invH, rp.width, rp.height, texIsSRGB);
    }
    dstTex.write(float4(col * src.a, src.a), gid);
}

kernel void mbl_downsample2x(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint dw = dstTex.get_width();
    uint dh = dstTex.get_height();
    if (gid.x >= dw || gid.y >= dh) return;
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(dw), float(dh));
    dstTex.write(srcTex.sample(sampLin, uv), gid);
}

kernel void mbl_blur_1d(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant MBLSpatialParams& sp [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint w = dstTex.get_width();
    uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    float2 dir = float2(sp.p[0] / float(w), sp.p[1] / float(h));
    float sigma = max(sp.p[2], 0.5f);
    int taps = clamp(int(sp.p[3] + 0.5f), 4, 24);
    float inv2s2 = 1.0f / (2.0f * sigma * sigma);
    float4 sum = srcTex.sample(sampLin, uv);
    float wSum = 1.0f;
    for (int i = 1; i <= taps; ++i) {
        float fi = float(i);
        float wt = exp(-(fi * fi) * inv2s2);
        float2 off = dir * fi;
        sum += (srcTex.sample(sampLin, clamp(uv + off, 0.0f, 1.0f)) +
                srcTex.sample(sampLin, clamp(uv - off, 0.0f, 1.0f))) * wt;
        wSum += 2.0f * wt;
    }
    dstTex.write(sum / wSum, gid);
}

// Exact FXKernel_HazeSideMatte (0x128b370)
kernel void mbl_haze_prefilter(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant MBLSpatialParams& sp [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint w = dstTex.get_width();
    uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    float4 s = srcTex.sample(sampLin, uv);
    float3 c = (s.a > 1e-5f) ? (s.rgb / s.a) : float3(0.0f);
    float3 lin = (sp.auxMode & 1u) ? mbl_srgb_to_lin(c) : c;

    // Horizontal matte-box side ramp matching FXKernel_HazeSideMatte
    float boxSize = clamp(sp.p[6] * 0.01f, 0.0f, 1.0f);
    float boxShade = clamp(sp.p[7] * 0.01f, 0.0f, 1.0f);
    float halfOpen = mix(0.18f, 0.50f, boxSize);
    float dx = abs(uv.x - 0.5f);
    float ramp = 1.0f - smoothstep(halfOpen * 0.72f, max(halfOpen, halfOpen * 0.72f + 0.04f), dx);
    float sideMatte = mix(1.0f, ramp, boxShade);
    dstTex.write(float4(lin * sideMatte * s.a, sideMatte * s.a), gid);
}

// Exact FXKernel_HazeFlare (0x128bc90)
kernel void mbl_haze_composite(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::sample> blur0  [[texture(1)]],
    texture2d<float, access::sample> blur1  [[texture(2)]],
    texture2d<float, access::sample> blur2  [[texture(3)]],
    texture2d<float, access::sample> blur3  [[texture(4)]],
    texture2d<float, access::write>  dstTex [[texture(5)]],
    constant MBLSpatialParams& sp [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint w = dstTex.get_width();
    uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    float4 s = srcTex.sample(sampLin, uv);
    float3 c = (s.a > 1e-5f) ? (s.rgb / s.a) : float3(0.0f);
    float3 lin = (sp.auxMode & 1u) ? mbl_srgb_to_lin(c) : c;

    float spillage = clamp(sp.p[0] * 0.01f, 0.0f, 1.5f);
    float reach    = clamp(sp.p[2] * 0.01f, 0.02f, 1.0f);
    float hazeExp  = exp2(sp.p[3]);
    float reflExp  = exp2(sp.p[4]);
    float reflOn   = sp.p[5];
    float boxShade = clamp(sp.p[7] * 0.01f, 0.0f, 1.0f);
    float3 tintLin = mbl_srgb_to_lin(float3(sp.p[8], sp.p[9], sp.p[10]));

    float4 b0 = blur0.sample(sampLin, uv);
    float4 b1 = blur1.sample(sampLin, uv);
    float4 b2 = blur2.sample(sampLin, uv);
    float4 b3 = blur3.sample(sampLin, uv);

    float w1 = reach;
    float w2 = reach * reach * 1.4f;
    float w3 = reach * reach * reach * 2.0f;
    float wSum = 1.0f + w1 + w2 + w3;
    float4 hazeSample = (b0 + b1 * w1 + b2 * w2 + b3 * w3) / wSum;

    float matteFactor = 1.0f + (hazeSample.a * 1.1f - 1.0f) * boxShade;
    float3 haze = (spillage * hazeExp * 1.1f) * tintLin * hazeSample.rgb * matteFactor;

    float3 refl = float3(0.0f);
    if (reflOn > 0.5f) {
        // Horizontal mirror sample matching FXKernel_HazeFlare (width - 1 - x, y)
        float2 ruv = float2(1.0f - uv.x, uv.y);
        float3 r1 = blur1.sample(sampLin, ruv).rgb;
        float3 r2 = blur2.sample(sampLin, ruv).rgb;
        float3 r3 = blur3.sample(sampLin, ruv).rgb;
        float3 rMix = (r1 + r2 * w1 + r3 * w2) / (1.0f + w1 + w2);
        refl = (spillage * reflExp) * tintLin * matteFactor * rMix;
    }

    float3 outLin = lin + haze + refl;
    float flareA = clamp(mbl_luma(haze + refl) * 1.25f, 0.0f, 1.0f);
    float outA = clamp(max(s.a, flareA), 0.0f, 1.0f);
    dstTex.write(float4(outLin * outA, outA), gid);
}

kernel void mbl_spatial_prefilter(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant MBLSpatialParams& sp [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint w = dstTex.get_width();
    uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    float4 s = srcTex.sample(sampLin, uv);
    float3 c = (s.a > 1e-5f) ? (s.rgb / s.a) : float3(0.0f);
    float3 lin = (sp.auxMode & 1u) ? mbl_srgb_to_lin(c) : c;

    if (sp.toolEnum == 9u) { // odif: GlowKernel_DiffusionHighlights
        float hiOnly = clamp(sp.p[4] * 0.01f, 0.0f, 1.0f);
        float l = dot(pow(max(lin, float3(1e-6f)), float3(0.45f)), float3(0.2126f, 0.7152f, 0.0722f));
        float mask = mbl_quad_s1((1.0f - hiOnly) + (l - 0.35f) * 2.0f * hiOnly);
        dstTex.write(float4(lin * mask * s.a, mask * s.a), gid);
    } else if (sp.toolEnum == 10u || sp.toolEnum == 17u) { // star / anam: FXKernel_FlareThreshold @ 0x1286fd0
        float thresh = sp.p[1];
        float gain = 1.0f + max(sp.p[2], 0.02f) * 2.0f;
        float3 m = mbl_quad_s(lin * gain - thresh);
        float boost = exp2(sp.p[3]);
        dstTex.write(float4(lin * m * boost * s.a, s.a), gid);
    } else if (sp.toolEnum == 18u) { // strk: FXKernel_PreStreak
        float y = abs(uv.y - 0.5f) * 2.0f;
        float edge = pow(clamp((y - (1.0f - clamp(sp.p[2], 0.05f, 0.98f))) / max(sp.p[2], 0.05f), 0.0f, 1.0f), 1.4f);
        float boost = exp2(sp.p[1]);
        dstTex.write(float4(lin * edge * boost * s.a, s.a), gid);
    } else if (sp.toolEnum == 32u) { // hala: GlowKernel_HighlightsOnlyMask @ 0x136b8e0
        float thresh = clamp(sp.p[4] * 0.01f, 0.05f, 0.98f);
        float l = dot(pow(max(lin, float3(1e-6f)), float3(0.45f)), float3(0.2126f, 0.7152f, 0.0722f));
        float m = mbl_quad_s1((l - thresh * 0.65f) / max(1.0f - thresh * 0.65f, 0.08f));
        dstTex.write(float4(lin * m * s.a, m * s.a), gid);
    } else if (sp.toolEnum == 37u) { // tele: Telecine Net (blooms shadows)
        float l = mbl_luma(lin);
        float sh = pow(clamp(1.0f - l, 0.0f, 1.0f), 1.5f);
        dstTex.write(float4(lin * sh * s.a, s.a), gid);
    } else {
        dstTex.write(float4(lin * s.a, s.a), gid);
    }
}

kernel void mbl_spatial_composite(
    texture2d<float, access::sample> srcTex  [[texture(0)]],
    texture2d<float, access::sample> blurTex [[texture(1)]],
    texture2d<float, access::sample> blurTex2 [[texture(2)]],
    texture2d<float, access::write>  dstTex  [[texture(3)]],
    constant MBLSpatialParams& sp [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint w = dstTex.get_width();
    uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    float4 s = srcTex.sample(sampLin, uv);
    float3 c = (s.a > 1e-5f) ? (s.rgb / s.a) : float3(0.0f);
    float3 lin = (sp.auxMode & 1u) ? mbl_srgb_to_lin(c) : c;
    float4 b = blurTex.sample(sampLin, uv);
    float3 bc = b.rgb;
    float4 b2 = blurTex2.sample(sampLin, uv);
    float3 bc2 = b2.rgb;

    float3 outC = lin;
    float outA = s.a;

    if (sp.toolEnum == 9u) { // Optical Diffusion: GlowKernel_DiffusionPost @ 0x1376880
        float dens = clamp(sp.p[0] * 0.01f, 0.0f, 1.0f);
        float glow = clamp(sp.p[3] * 0.01f, 0.0f, 1.5f);
        float luster = clamp(sp.p[5] * 0.01f, 0.0f, 1.0f);
        float3 tintLin = mbl_srgb_to_lin(float3(sp.p[6], sp.p[7], sp.p[8]));
        if (sp.p[11] > 0.5f) {
            outC = bc;
        } else {
            outC = max(lin * (1.0f - clamp(b.a * dens * 0.75f, 0.0f, 0.95f)) + bc * tintLin * (glow * 0.85f + luster * 0.35f), float3(0.0f));
        }
    } else if (sp.toolEnum == 10u) { // Star Filter
        if (sp.p[8] > 0.5f) {
            outC = bc + bc2;
        } else {
            float3 tintLin = mbl_srgb_to_lin(float3(sp.p[5], sp.p[6], sp.p[7]));
            float3 rays = (bc + bc2) * 0.85f;
            outC = lin + rays * tintLin;
            outA = clamp(max(s.a, mbl_luma(rays)), 0.0f, 1.0f);
        }
    } else if (sp.toolEnum == 14u) { // Edge Softness
        float m = 1.0f - mbl_spot_mask(uv, sp.p[2], sp.p[3], sp.p[4], sp.p[5], 0.45f, sp.p[6], float(w), float(h));
        outC = mix(lin, bc, m);
    } else if (sp.toolEnum == 15u) { // Swing-Tilt (FXKernel_TiltMask @ 0x128a9f0)
        float m = 1.0f - mbl_line_grad_mask(uv, sp.p[2], sp.p[3], sp.p[4], sp.p[5], 0.45f);
        float centerNorm = clamp(0.5f + sp.p[6] * 0.005f, 0.05f, 0.95f);
        float band = clamp(abs(m - centerNorm) * 2.0f, 0.0f, 1.0f);
        outC = mix(lin, bc, smoothstep(0.10f, 0.75f, band));
    } else if (sp.toolEnum == 17u) { // Anamorphic Flare (FXKernel_FlareReflection)
        if (sp.p[9] > 0.5f) {
            outC = bc;
        } else {
            float3 tintLin = mbl_srgb_to_lin(float3(sp.p[6], sp.p[7], sp.p[8]));
            float3 refl = float3(0.0f);
            if (sp.p[4] > 0.5f) {
                refl = blurTex.sample(sampLin, 1.0f - uv).rgb * exp2(sp.p[5]);
            }
            outC = lin + (bc + refl) * tintLin;
            outA = clamp(max(s.a, mbl_luma(bc + refl)), 0.0f, 1.0f);
        }
    } else if (sp.toolEnum == 18u) { // Shutter Streak
        outC = lin + bc;
        outA = clamp(max(s.a, mbl_luma(bc)), 0.0f, 1.0f);
    } else if (sp.toolEnum == 20u) { // Clarity (exact FilmKernel_ClarityPos / ClarityNeg @ 0x14685c0 / 0x1468f20)
        float amt = sp.p[0] * 0.01f;
        float3 detail = lin - bc;
        if (amt < 0.0f) {
            float3 dAbs = clamp(abs(detail) * 26.595745f, float3(0.0f), float3(1.0f));
            float3 inv = 1.0f - dAbs;
            float wEdge = 0.5f * (min(inv.r, min(inv.g, inv.b)) + max(inv.r, max(inv.g, inv.b)));
            float3 soft = lin + (bc - lin) * ((-amt) * 0.5f * wEdge);
            float nl = mbl_luma(soft);
            float3 uvm = lin - mbl_luma(lin);
            outC = max(nl + uvm, float3(0.0f));
        } else {
            float3 boosted = lin + detail * amt;
            float nl = mbl_luma(boosted);
            float3 uvm = lin - mbl_luma(lin);
            outC = max(nl + uvm, float3(0.0f));
        }
    } else if (sp.toolEnum == 32u) { // Halation: GlowKernel_HalationPost @ 0x136f190
        if (sp.p[12] > 0.5f) {
            outC = bc;
        } else {
            float amt = clamp(sp.p[0] * 0.01f, 0.0f, 1.5f);
            float3 spR = clamp(float3(sp.p[9], sp.p[10], sp.p[11]) * 0.01f, 0.0f, 1.0f);
            float3 emul = float3(mix(bc.r, bc2.r, spR.r), mix(bc.g, bc2.g, spR.g), mix(bc.b, bc2.b, spR.b));
            float emulA = mix(b.a, b2.a, max(spR.r, max(spR.g, spR.b)));
            float3 tintLin = mbl_srgb_to_lin(float3(sp.p[6], sp.p[7], sp.p[8]));
            float3 hal = emul * tintLin * amt * 1.35f;
            float halA = clamp(emulA * amt, 0.0f, 1.0f);
            outC = max(lin * (1.0f - halA) + hal, float3(0.0f));
        }
    } else if (sp.toolEnum == 34u) { // Renoiser (RenoiserKernel_RenoiserGrain @ 0x14c4cd0)
        float sh = sp.p[0] * 0.012f;
        float3 sharpC = lin + (lin - bc) * sh;
        float gAmt = sp.p[2] * 0.0014f;
        float gSize = max(sp.p[3] * 0.035f, 1.0f);
        float2 px = floor(uv * float2(float(w), float(h)) / gSize);
        float nR = mbl_box_muller(px, fract(sp.timeSec * 23.1f));
        float nG = (sp.p[6] > 0.5f) ? nR : mbl_box_muller(px + 17.3f, fract(sp.timeSec * 19.7f));
        float nB = (sp.p[6] > 0.5f) ? nR : mbl_box_muller(px + 41.9f, fract(sp.timeSec * 29.3f));
        float3 chAmt = float3(sp.p[7], sp.p[8], sp.p[9]) * 0.02f;
        float l = mbl_luma(lin);
        float tonal = mix(sp.p[15], mix(sp.p[14], sp.p[13], smoothstep(0.35f, 0.85f, l)), smoothstep(0.05f, 0.55f, l)) * 0.01f;
        if (sp.p[5] > 0.5f) {
            float3 cin = mbl_lin_to_cineon(max(sharpC, float3(0.0f)));
            cin += float3(nR, nG, nB) * gAmt * chAmt * tonal * 0.85f;
            outC = mbl_cineon_to_lin(cin);
        } else {
            outC = max(sharpC + float3(nR, nG, nB) * gAmt * chAmt * tonal, float3(0.0f));
        }
    } else if (sp.toolEnum == 37u) { // Telecine Net
        float dens = clamp(sp.p[1] * 0.01f, 0.0f, 1.0f);
        outC = max(mix(lin, lin + bc * 0.65f, dens) * exp2(sp.p[2]), float3(0.0f));
    }

    dstTex.write(float4(outC * outA, outA), gid);
}
