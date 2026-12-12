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
    uint linearGamma;
    uint isFinalPass;
    float masterStrength;
    float timeSec;
    MBLToolGPU tools[16];
};

struct MBLSpatialParams {
    uint width;
    uint height;
    uint toolEnum;
    uint auxMode;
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

inline float3 mbl_srgb_to_lin(float3 c) {
    float3 s = max(c, float3(0.0f));
    return pow(s, float3(2.2f));
}

inline float3 mbl_lin_to_srgb(float3 c) {
    float3 s = max(c, float3(0.0f));
    return pow(s, float3(1.0f / 2.2f));
}

inline float3 mbl_sample_straight(texture2d<float, access::sample> tex, sampler samp, float2 uv, uint lin) {
    float4 s = tex.sample(samp, uv);
    float3 c = (s.a > 1e-5f) ? (s.rgb / s.a) : float3(0.0f);
    return (lin != 0u) ? mbl_srgb_to_lin(c) : c;
}

inline float mbl_hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031f);
    p3 += dot(p3, p3.yzx + 33.33f);
    return fract((p3.x + p3.y) * p3.z);
}

inline float3 mbl_rgb_to_hsl(float3 c) {
    float maxC = max(c.r, max(c.g, c.b));
    float minC = min(c.r, min(c.g, c.b));
    float d = maxC - minC;
    float l = 0.5f * (maxC + minC);
    float s = (d > 1e-5f) ? (d / (1.0f - abs(2.0f * l - 1.0f) + 1e-5f)) : 0.0f;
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

inline float3 mbl_hsl_to_rgb(float3 hsl) {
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

inline float mbl_line_grad_mask(float2 uv, float x1, float y1, float x2, float y2, float falloff) {
    float2 p1 = float2(x1, -y1) * 0.005f + 0.5f;
    float2 p2 = float2(x2, -y2) * 0.005f + 0.5f;
    float2 dir = p2 - p1;
    float len2 = dot(dir, dir);
    if (len2 < 1e-5f) return 0.5f;
    float t = dot(uv - p1, dir) / len2;
    float edge = mix(0.02f, 0.65f, clamp(falloff, 0.0f, 1.0f));
    return 1.0f - smoothstep(0.5f - edge, 0.5f + edge, t);
}

inline float mbl_spot_mask(float2 uv, float cx, float cy, float radius, float spread, float falloff, float aspect, float w, float h) {
    float2 center = float2(cx, -cy) * 0.005f + 0.5f;
    float2 d = uv - center;
    float imgAspect = (h > 0.0f) ? (w / h) : 1.0f;
    d.x *= imgAspect / max(aspect, 0.1f);
    float r = length(d) / max(radius * 0.5f, 0.02f);
    float inner = clamp(spread, 0.01f, 0.99f);
    float outer = inner + max(falloff * 0.85f, 0.04f);
    return 1.0f - smoothstep(inner, outer, r);
}

inline float3 mbl_apply_contrast_pivot(float3 c, float contrast, float pivot) {
    float p = clamp(pivot, 0.01f, 0.99f);
    float k = (contrast >= 0.0f) ? (1.0f + contrast * 2.5f) : (1.0f / (1.0f - contrast * 1.5f));
    float3 sc = max(c, float3(0.0f));
    float3 ratio = sc / p;
    return p * pow(max(ratio, float3(1e-5f)), float3(k));
}

inline float3 mbl_apply_temp_tint(float3 c, float tempVal, float tintVal) {
    float t = tempVal * 0.006f;
    float tn = tintVal * 0.006f;
    float3 gain = float3(1.0f + t + tn * 0.35f, 1.0f - tn * 0.65f, 1.0f - t + tn * 0.35f);
    return max(c * gain, float3(0.0f));
}

inline float3 mbl_apply_lut_style(float3 c, int idx) {
    float3 sc = clamp(c, float3(0.0f), float3(1.5f));
    float l = mbl_luma(sc);
    if (idx == 0) {
        // Kodak 2383 Print
        float3 s = smoothstep(float3(0.02f), float3(0.98f), sc);
        return mix(sc, float3(s.r * 1.04f + 0.01f, s.g * 0.99f, s.b * 0.92f + 0.02f), 0.78f);
    } else if (idx == 1) {
        // Teal & Orange
        float3 sh = float3(0.08f, 0.24f, 0.30f);
        float3 hi = float3(1.06f, 0.88f, 0.68f);
        return mix(sc * (0.78f + sh * 0.45f), sc * hi, smoothstep(0.15f, 0.82f, l));
    } else if (idx == 2) {
        // Fuji Eterna Film
        float3 lift = sc * 0.92f + float3(0.025f, 0.032f, 0.036f);
        return mix(lift, float3(lift.r * 0.96f, lift.g * 1.02f, lift.b * 0.98f), 0.65f);
    } else if (idx == 3) {
        // Blockbuster Cold Steel
        return float3(sc.r * 0.86f, sc.g * 0.97f, sc.b * 1.12f) + float3(0.01f, 0.015f, 0.025f);
    } else if (idx == 4) {
        // Warm Golden Hour
        return float3(sc.r * 1.12f + 0.02f, sc.g * 1.01f + 0.01f, sc.b * 0.82f);
    } else if (idx == 5) {
        // Bleach Silver
        float3 bw = float3(l);
        return smoothstep(float3(0.05f), float3(0.95f), mix(sc, bw, 0.62f));
    } else if (idx == 6) {
        // Vintage 70s Fade
        float3 f = sc * 0.85f + float3(0.07f, 0.05f, 0.03f);
        return float3(f.r * 1.05f, f.g * 0.98f, f.b * 0.88f);
    } else if (idx == 7) {
        // Noir Monochrome
        float g = smoothstep(0.03f, 0.96f, dot(sc, float3(0.28f, 0.62f, 0.10f)));
        return float3(g);
    } else if (idx == 8) {
        // Cyberpunk Magenta/Cyan
        float3 sh = float3(0.04f, 0.25f, 0.36f);
        float3 hi = float3(1.12f, 0.82f, 1.14f);
        return mix(sc * 0.85f + sh * 0.25f, sc * hi, smoothstep(0.2f, 0.85f, l));
    } else if (idx == 9) {
        // Pastel Matte
        return clamp(sc * 0.86f + float3(0.07f, 0.068f, 0.075f), 0.0f, 1.0f);
    } else if (idx == 10) {
        // Fuji Velvia Vivid
        float3 hsl = mbl_rgb_to_hsl(clamp(sc, 0.0f, 1.0f));
        hsl.y = clamp(hsl.y * 1.32f, 0.0f, 1.0f);
        return mbl_hsl_to_rgb(hsl);
    } else if (idx == 11) {
        // Warm Amber Shadows
        return sc + (1.0f - l) * float3(0.08f, 0.04f, -0.02f);
    } else if (idx == 12) {
        // Moonlight Night
        return float3(l * 0.52f, l * 0.72f, l * 1.05f);
    } else if (idx == 13) {
        // Kodachrome 64
        return float3(pow(max(sc.r, 0.0f), 0.92f) * 1.06f, pow(max(sc.g, 0.0f), 0.98f), pow(max(sc.b, 0.0f), 1.08f));
    } else if (idx == 14) {
        // Sepia Archive
        return float3(l * 1.08f, l * 0.89f, l * 0.68f);
    }
    // 15: Crisp Rec.709 Punch
    return smoothstep(float3(0.015f), float3(0.985f), sc);
}

inline float3 mbl_eval_point_tool(
    uint toolEnum,
    constant float *p,
    float3 c,
    float2 uv,
    texture2d<float, access::sample> tex,
    sampler samp,
    float invW,
    float invH,
    uint width,
    uint height,
    uint linearSpace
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
            float3 outC = mbl_apply_contrast_pivot(c, p[0], p[1]);
            return outC * exp2(p[2]);
        }
        case 2: { // mono: Black & White (p[0..2]=R,G,B Component)
            float wsum = p[0] + p[1] + p[2];
            float inv = (abs(wsum) > 1e-4f) ? (1.0f / wsum) : 1.0f;
            float g = clamp(dot(c, float3(p[0], p[1], p[2])) * inv, 0.0f, 4.0f);
            return float3(g);
        }
        case 3: { // grad: Gradient (p[0..3]=X1,Y1,X2,Y2, p[4]=Falloff, p[5]=Amount, p[6]=ExpComp, p[7..9]=RGB)
            float m = mbl_line_grad_mask(uv, p[0], p[1], p[2], p[3], p[4]) * clamp(p[5] * 0.01f, 0.0f, 1.0f);
            float3 tinted = c * float3(p[7], p[8], p[9]) * exp2(p[6]);
            return mix(c, tinted, m);
        }
        case 4: { // grex: Grad Exposure (p[0]=Stops, p[1..4]=X1,Y1,X2,Y2, p[5]=Falloff, p[6]=Strength, p[7..9]=RGB)
            float m = mbl_line_grad_mask(uv, p[1], p[2], p[3], p[4], p[5]) * clamp(p[6] * 0.01f, 0.0f, 1.0f);
            float3 tinted = c * exp2(p[0]) * float3(p[7], p[8], p[9]);
            return mix(c, tinted, m);
        }
        case 5: { // spex: Spot Exposure (p[0]=Stops, p[1]=CX, p[2]=CY, p[3]=Radius, p[4]=Spread, p[5]=Falloff, p[6]=Strength, p[7..9]=RGB, p[10]=Aspect, p[11]=Invert)
            float m = mbl_spot_mask(uv, p[1], p[2], p[3], p[4], p[5], p[10], fw, fh);
            if (p[11] > 0.5f) m = 1.0f - m;
            m *= clamp(p[6] * 0.01f, 0.0f, 1.0f);
            float3 tinted = c * exp2(p[0]) * float3(p[7], p[8], p[9]);
            return mix(c, tinted, m);
        }
        case 6: { // shfl: Fill Light (p[0]=Fill, p[1..3]=RGB)
            float amt = clamp(p[0] * 0.01f, 0.0f, 1.5f);
            float l = mbl_luma(c);
            float shadowW = pow(clamp(1.0f - l, 0.0f, 1.0f), 1.6f);
            return c + shadowW * amt * 0.55f * float3(p[1], p[2], p[3]) * (c + 0.15f);
        }
        case 7: { // ssfl: Spot Fill (p[0]=Fill, p[1]=CX, p[2]=CY, p[3]=Radius, p[4]=Spread, p[5]=Falloff, p[6]=Strength, p[7..9]=RGB, p[10]=Aspect)
            float m = mbl_spot_mask(uv, p[1], p[2], p[3], p[4], p[5], p[10], fw, fh) * clamp(p[6] * 0.01f, 0.0f, 1.0f);
            float amt = clamp(p[0] * 0.01f, 0.0f, 1.5f);
            float l = mbl_luma(c);
            float shadowW = pow(clamp(1.0f - l, 0.0f, 1.0f), 1.6f);
            float3 filled = c + shadowW * amt * 0.55f * float3(p[7], p[8], p[9]) * (c + 0.15f);
            return mix(c, filled, m);
        }
        case 8: { // shad: Shadows/Highlights (p[0]=Shadows, p[1]=Highlights)
            float l = mbl_luma(c);
            float shMask = pow(clamp(1.0f - l, 0.0f, 1.0f), 1.8f);
            float hiMask = pow(clamp(l, 0.0f, 1.0f), 1.8f);
            float gain = exp2(p[0] * shMask * 1.25f + p[1] * hiMask * 1.15f);
            return max(c * gain, float3(0.0f));
        }
        case 11: { // chab: Chromatic Aberration (p[0]=R/C, p[1]=G/M, p[2]=B/Y)
            float2 off = (uv - 0.5f);
            float r = mbl_sample_straight(tex, samp, clamp(0.5f + off * (1.0f + p[0] * 0.012f), 0.0f, 1.0f), linearSpace).r;
            float g = mbl_sample_straight(tex, samp, clamp(0.5f + off * (1.0f + p[1] * 0.012f), 0.0f, 1.0f), linearSpace).g;
            float b = mbl_sample_straight(tex, samp, clamp(0.5f + off * (1.0f + p[2] * 0.012f), 0.0f, 1.0f), linearSpace).b;
            return float3(r, g, b);
        }
        case 12: { // lenv: Lens Vignette (p[0]=Vignette, p[1]=Amount, p[2]=Highlights, p[3]=CX, p[4]=CY, p[5]=Aspect, p[6]=Anamorphic)
            float2 center = float2(p[3], -p[4]) * 0.005f + 0.5f;
            float2 d = (uv - center) * 2.0f;
            float imgAspect = (fh > 0.0f) ? (fw / fh) : 1.0f;
            d.x *= mix(imgAspect / max(p[5], 0.1f), 1.0f, clamp(p[6], 0.0f, 1.0f));
            float dist = length(d);
            float rad = mix(1.45f, 0.45f, clamp(p[0] * 0.01f, 0.0f, 1.0f));
            float vig = smoothstep(rad * 0.35f, rad * 1.15f, dist);
            float amt = clamp(p[1] * 0.01f, -1.0f, 1.0f);
            float l = mbl_luma(c);
            float hiKeep = mix(1.0f, clamp(1.0f - l * 0.85f, 0.05f, 1.0f), clamp(p[2] * 0.01f, 0.0f, 1.0f));
            float factor = (amt >= 0.0f) ? (1.0f - vig * amt * hiKeep) : (1.0f + vig * (-amt) * 0.8f);
            return max(c * factor, float3(0.0f));
        }
        case 13: { // lnsd: Lens Distortion (p[0]=Distortion, p[1]=Flatten)
            float2 q = (uv - 0.5f) * 2.0f;
            float r2 = dot(q, q);
            float k = p[0] * 0.0085f;
            float flat = 1.0f + (p[1] - 50.0f) * 0.005f;
            float scale = (1.0f + k * r2) * flat;
            float2 suv = clamp(q * scale * 0.5f + 0.5f, 0.0f, 1.0f);
            return mbl_sample_straight(tex, samp, suv, linearSpace);
        }
        case 19: { // csta: Colorista (p[0]=Str, p[1]=Exp, p[2]=Temp, p[3]=Tint, p[4]=Cont, p[5]=HiRoll, p[6]=Sat, p[7]=Hue, p[8..10]=ShRGB, p[11..13]=MidRGB, p[14]=HiScale, p[15]=ShCurve)
            float str = clamp(p[0] * 0.01f, 0.0f, 1.0f);
            float3 x = c * exp2(p[1]);
            x = mbl_apply_temp_tint(x, p[2], p[3]);
            x = mbl_apply_contrast_pivot(x, p[4] * 0.01f, 0.18f);
            float l = mbl_luma(x);
            float shW = pow(clamp(1.0f - l, 0.0f, 1.0f), 1.6f);
            float hiW = pow(clamp(l, 0.0f, 1.0f), 1.6f);
            float midW = max(0.0f, 1.0f - shW - hiW);
            float3 wheel = shW * float3(p[8], p[9], p[10]) + midW * float3(p[11], p[12], p[13]) + hiW * float3(p[14]);
            x = max(x * wheel + float3(p[15] * 0.002f * shW), float3(0.0f));
            if (p[5] > 0.5f) {
                float roll = clamp(p[5] * 0.01f, 0.0f, 1.0f);
                x = mix(x, x / (1.0f + max(x - 0.65f, 0.0f) * 1.4f), roll);
            }
            float3 hsl = mbl_rgb_to_hsl(clamp(x, 0.0f, 1.0f));
            hsl.x = fract(hsl.x + p[7] / 360.0f);
            hsl.y = clamp(hsl.y * (p[6] * 0.01f), 0.0f, 1.0f);
            float3 graded = max(x, float3(0.0f)) - clamp(x, 0.0f, 1.0f) + mbl_hsl_to_rgb(hsl);
            return mix(c, graded, str);
        }
        case 21: { // 4way: 4-Way Color (p[0]=Exp, p[1]=Cont, p[2]=Str, p[3..5]=ShRGB, p[6]=ShSat, p[7..9]=MidRGB, p[10]=MidSat, p[11..13]=HiRGB, p[14]=HiSat, p[15]=Midpoint)
            float str = clamp(p[2] * 0.01f, 0.0f, 1.0f);
            float3 x = mbl_apply_contrast_pivot(c * exp2(p[0]), p[1] * 0.01f, 0.18f);
            float l = mbl_luma(x);
            float mp = clamp(p[15], 0.15f, 0.85f);
            float shW = clamp(1.0f - smoothstep(0.0f, mp + 0.15f, l), 0.0f, 1.0f);
            float hiW = clamp(smoothstep(mp - 0.15f, 1.0f, l), 0.0f, 1.0f);
            float midW = max(0.0f, 1.0f - shW - hiW);
            float3 shOff = (float3(p[3], p[4], p[5]) - 0.5f) * 0.45f;
            float3 midOff = (float3(p[7], p[8], p[9]) - 0.5f) * 0.75f;
            float3 hiOff = (float3(p[11], p[12], p[13]) - 0.5f) * 0.9f;
            x = max(x + shW * shOff + midW * midOff * (x + 0.2f) + hiW * hiOff * max(x, 0.1f), float3(0.0f));
            float satScale = shW * (p[6] * 0.01f) + midW * (p[10] * 0.01f) + hiW * (p[14] * 0.01f);
            float nl = mbl_luma(x);
            x = mix(float3(nl), x, satScale);
            return mix(c, max(x, float3(0.0f)), str);
        }
        case 22: { // husa: Hue/Saturation (p[0]=Hue, p[1]=Sat, p[2..4]=RGB Bal)
            float3 hsl = mbl_rgb_to_hsl(clamp(c, 0.0f, 1.0f));
            hsl.x = fract(hsl.x + p[0] / 360.0f);
            hsl.y = clamp(hsl.y * (p[1] * 0.01f), 0.0f, 1.0f);
            float3 outC = mbl_hsl_to_rgb(hsl) * (float3(p[2], p[3], p[4]) / float3(0.213f, 0.715f, 0.072f)) * 0.333f + mbl_hsl_to_rgb(hsl) * 0.667f;
            return max(c, 0.0f) - clamp(c, 0.0f, 1.0f) + outC;
        }
        case 23: { // mjo2: Mojo II (p[0]=Mojo, p[1]=Tint, p[2]=Punch, p[3]=Bleach, p[4]=Fade, p[5]=BlueSq, p[6]=SkinSq, p[7]=Exp, p[8]=CoolWarm, p[9]=GreenMag, p[10]=SkinYP, p[11]=Strength)
            float str = clamp(p[11] * 0.01f, 0.0f, 1.0f);
            float3 x = c * exp2(p[7]);
            x = mbl_apply_temp_tint(x, p[8], p[9]);
            float mojo = p[0] * 0.01f;
            float l = mbl_luma(x);
            // Warm skin preservation + cool shadows/backgrounds
            float skinScore = clamp((x.r - x.b) * 3.0f, 0.0f, 1.0f) * clamp(1.0f - abs(x.g - x.r * 0.65f) * 2.0f, 0.0f, 1.0f);
            float3 coolShift = float3(-0.08f, 0.02f, 0.11f) * mojo * (1.0f - skinScore);
            float3 warmSkin = float3(0.10f, 0.04f - p[10] * 0.0005f, -0.06f + p[10] * 0.0004f) * mojo * skinScore;
            x = max(x + coolShift + warmSkin, float3(0.0f));
            // Punch (S-curve contrast)
            x = mbl_apply_contrast_pivot(x, p[2] * 0.008f, 0.25f);
            // Bleach
            float bl = clamp(p[3] * 0.01f, -0.5f, 1.0f);
            x = mix(x, float3(mbl_luma(x)), clamp(bl * 0.65f, 0.0f, 0.85f));
            // Fade
            x = max(x, float3(0.0f)) + clamp(p[4] * 0.0018f, 0.0f, 0.25f);
            // Blue / Skin Squeeze
            float bSq = clamp(p[5] * 0.01f, 0.0f, 1.0f);
            x.b = mix(x.b, clamp(x.b, 0.0f, l * 1.15f + 0.05f), bSq * 0.5f);
            // Tint
            float3 hsl = mbl_rgb_to_hsl(clamp(x, 0.0f, 1.0f));
            hsl.x = fract(hsl.x + p[1] * 0.001f);
            x = mix(x, mbl_hsl_to_rgb(hsl), clamp(abs(p[1]) * 0.005f, 0.0f, 0.5f));
            return mix(c, max(x, float3(0.0f)), str);
        }
        case 24: { // lutc: LUT (p[0]=LUT idx, p[1]=LUT Gamma, p[2]=Strength)
            float str = clamp(p[2] * 0.01f, 0.0f, 1.0f);
            int gMode = int(p[1] + 0.5f);
            float3 work = c;
            if (gMode == 2) work = mbl_lin_to_srgb(c);
            else if (gMode == 3 || gMode == 6 || gMode == 8) work = log2(max(c, float3(1e-4f)) * 16.0f + 1.0f) * 0.22f;
            float3 lutC = mbl_apply_lut_style(work, int(p[0] + 0.5f));
            if (gMode == 2) lutC = mbl_srgb_to_lin(lutC);
            return mix(c, max(lutC, float3(0.0f)), str);
        }
        case 25: { // huey: Huenity (p[0]=Str, p[1]=UnifyHue, p[2]=UnifySat, p[3]=HueCtr, p[4]=HueRng, p[5]=HueSoft, p[6]=SatCtr, p[7]=SatRng, p[8]=SatSoft, p[9]=LumCtr, p[10]=LumRng, p[11]=LumSoft, p[12]=Model, p[13]=SelectBy)
            float3 hsl = mbl_rgb_to_hsl(clamp(c, 0.0f, 1.0f));
            float dh = abs(hsl.x - p[3]);
            dh = min(dh, 1.0f - dh);
            float mh = 1.0f - smoothstep(p[4] * 0.5f, p[4] * 0.5f + max(p[5] * 0.25f, 0.02f), dh);
            float ms = 1.0f - smoothstep(p[7] * 0.5f, p[7] * 0.5f + max(p[8] * 0.25f, 0.02f), abs(hsl.y - p[6]));
            float ml = (p[13] > 0.5f) ? (1.0f - smoothstep(p[10] * 0.5f, p[10] * 0.5f + max(p[11] * 0.25f, 0.02f), abs(hsl.z - p[9]))) : 1.0f;
            float mask = mh * ms * ml * clamp(p[0] * 0.01f, 0.0f, 1.0f);
            float3 targetHsl = float3(
                mix(hsl.x, p[3], clamp(p[1] * 0.01f, 0.0f, 1.0f)),
                mix(hsl.y, p[6], clamp(p[2] * 0.01f, 0.0f, 1.0f)),
                hsl.z
            );
            float3 unified = mbl_hsl_to_rgb(targetHsl);
            return mix(c, unified, mask);
        }
        case 26: { // cmap: Color Remap (p[0]=Model, p[1]=Str, p[2..4]=SrcRGB, p[5..7]=DstRGB, p[8]=PresLum, p[9]=Smooth)
            float3 src = float3(p[2], p[3], p[4]);
            float3 dst = float3(p[5], p[6], p[7]);
            float d = distance(clamp(c, 0.0f, 1.0f), src);
            float radius = mix(0.15f, 0.85f, clamp(p[9] * 0.01f, 0.0f, 1.0f));
            float w = exp(-(d * d) / max(radius * radius * 0.35f, 0.01f)) * clamp(p[1] * 0.01f, 0.0f, 1.0f);
            float3 mapped = c + (dst - src);
            float l0 = mbl_luma(c);
            float l1 = max(mbl_luma(mapped), 1e-4f);
            mapped = mix(mapped, mapped * (l0 / l1), clamp(p[8] * 0.01f, 0.0f, 1.0f));
            return mix(c, max(mapped, float3(0.0f)), w);
        }
        case 27: { // cmix: Channel Mixer (p[0]=Norm, p[1]=Str, p[2]=Mono, p[3..5]=MonoRGB, p[6..8]=RedRGB, p[9..11]=GreenRGB, p[12..14]=BlueRGB)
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
        case 28: { // fltr: Color Blend (p[0..2]=RGB, p[3]=ExpComp)
            return max(c * float3(p[0], p[1], p[2]) * exp2(p[3]), float3(0.0f));
        }
        case 29: { // duto: Duotone (p[0..2]=HiRGB, p[3]=HiTint, p[4..6]=ShRGB, p[7]=ShTint, p[8]=Balance)
            float l = mbl_luma(c);
            float bal = clamp(p[8] * 0.01f, 0.05f, 0.95f);
            float hiW = smoothstep(bal - 0.35f, bal + 0.35f, l);
            float shW = 1.0f - hiW;
            float3 hiCol = float3(p[0], p[1], p[2]) * max(l, 0.1f);
            float3 shCol = float3(p[4], p[5], p[6]) * max(l, 0.05f);
            float3 outC = mix(c, hiCol, hiW * clamp(p[3] * 0.01f, 0.0f, 1.0f));
            outC = mix(outC, shCol, shW * clamp(p[7] * 0.01f, 0.0f, 1.0f));
            return max(outC, float3(0.0f));
        }
        case 30: { // logc: S Curve (p[0]=Contrast, p[1]=Midpoint, p[2]=Brightness, p[3]=BlackPt, p[4]=WhitePt, p[5]=Log)
            float3 x = c;
            if (p[5] > 0.5f) x = log2(max(x, float3(1e-4f)) * 16.0f + 1.0f) * 0.23f;
            float bp = clamp(p[3], 0.0f, 0.49f);
            float wp = max(p[4], bp + 0.05f);
            float3 t = clamp((x - bp) / (wp - bp), 0.0f, 1.0f);
            float k = max(p[0], 0.01f);
            float mp = clamp(p[1], 0.05f, 0.95f);
            float3 lowC = mp * pow(max(t / mp, 0.0f), float3(1.0f + k * 0.45f));
            float3 highC = 1.0f - (1.0f - mp) * pow(max((1.0f - t) / (1.0f - mp), 0.0f), float3(1.0f + k * 0.45f));
            float3 curved = select(highC, lowC, t < mp);
            curved = curved + (p[2] - 0.5f) * 0.5f;
            if (p[5] > 0.5f) curved = (exp2(max(curved, 0.0f) / 0.23f) - 1.0f) / 16.0f;
            return max(curved, float3(0.0f));
        }
        case 31: { // filn: Film Negative (p[0]=Stock, p[1]=Temp, p[2]=Tint, p[3]=Exp, p[4]=Cont, p[5]=Sat, p[6]=VintMod, p[7]=Grain, p[8]=Strength)
            float str = clamp(p[8] * 0.01f, 0.0f, 1.0f);
            float3 x = mbl_apply_temp_tint(c * exp2(p[3]), p[1], p[2]);
            x = mbl_apply_contrast_pivot(x, p[4] * 0.008f, 0.22f);
            int stock = int(p[0] + 0.5f);
            // Stock-characteristic spectral response curves (Kodak Vision/Double-X, Fuji Eterna/Reala, Prolochrome/Prolostia)
            float3 stockTint = float3(1.0f);
            if (stock == 6 || stock == 7) {
                float bw = dot(x, float3(0.32f, 0.58f, 0.10f));
                x = float3(bw);
            } else if (stock <= 5) {
                stockTint = float3(1.03f, 0.99f, 0.94f);
            } else if (stock <= 14) {
                stockTint = float3(0.96f, 1.03f, 0.99f);
            } else {
                stockTint = float3(1.04f, 0.97f, 1.02f);
            }
            float vint = p[6] * 0.01f;
            x = x * stockTint + max(vint, 0.0f) * float3(0.03f, 0.02f, -0.01f);
            float nl = mbl_luma(x);
            x = mix(float3(nl), x, p[5] * 0.01f);
            if (p[7] > 0.5f) {
                float n = (mbl_hash12(uv * float2(fw, fh) + fract(p[0] * 13.7f)) - 0.5f) * (p[7] * 0.0009f);
                x += n;
            }
            return mix(c, max(x, float3(0.0f)), str);
        }
        case 33: { // filp: Film Print (p[0]=Stock, p[1]=Temp, p[2]=Tint, p[3]=Exp, p[4]=Cont, p[5]=Sat, p[6]=SkinTone, p[7]=VintMod, p[8]=Grain, p[9]=Strength)
            float str = clamp(p[9] * 0.01f, 0.0f, 1.0f);
            float3 x = mbl_apply_temp_tint(c * exp2(p[3]), p[1], p[2]);
            int stock = int(p[0] + 0.5f);
            float3 st = (stock == 0) ? float3(1.04f, 1.00f, 0.93f)
                      : (stock == 1) ? float3(1.01f, 0.98f, 0.96f)
                      : (stock == 2) ? float3(0.97f, 1.02f, 0.98f)
                                     : float3(1.02f, 1.01f, 0.99f);
            x = smoothstep(float3(0.01f), float3(0.99f), clamp(x * st, 0.0f, 1.5f));
            x = mbl_apply_contrast_pivot(x, p[4] * 0.008f + 0.12f, 0.25f);
            float skinScore = clamp((x.r - x.b) * 2.5f, 0.0f, 1.0f);
            x += skinScore * (p[6] * 0.0015f) * float3(1.0f, 0.4f, -0.6f);
            float nl = mbl_luma(x);
            x = mix(float3(nl), x, p[5] * 0.01f);
            if (p[8] > 0.5f) {
                float n = (mbl_hash12(uv * float2(fw, fh) + 7.1f) - 0.5f) * (p[8] * 0.0007f);
                x += n;
            }
            return mix(c, max(x, float3(0.0f)), str);
        }
        case 35: { // blby: Print Bleach Bypass (p[0]=SilverRetention, p[1]=ExpComp)
            float sil = clamp(p[0] * 0.01f, 0.0f, 1.0f);
            float l = mbl_luma(c);
            float3 bw = float3(l);
            float3 overlaid = mix(2.0f * c * bw, 1.0f - 2.0f * (1.0f - c) * (1.0f - bw), step(0.5f, bw));
            float3 outC = mix(c, overlaid, sil) * exp2(p[1]);
            return max(outC, float3(0.0f));
        }
        case 36: { // 2stp: 2-Strip Process (p[0]=GreenSens, p[1]=ExpComp)
            float gs = clamp(p[0] * 0.01f, 0.0f, 1.0f);
            float rCh = c.r;
            float gbCh = mix(c.g, c.b, 1.0f - gs);
            float3 outC = float3(rCh * 1.05f, gbCh * 0.92f, gbCh * 0.98f) * exp2(p[1]);
            return max(outC, float3(0.0f));
        }
        case 38: { // shol: Shoulder (p[0]=RolloffStart, p[1]=BrightestValue, p[2]=Strength)
            float str = clamp(p[2] * 0.01f, 0.0f, 1.0f);
            float rs = clamp(p[0], 0.0f, 0.99f);
            float bv = max(p[1], rs + 0.05f);
            float3 over = max(c - rs, float3(0.0f));
            float3 compressed = rs + (bv - rs) * (over / (over + (bv - rs) + 1e-4f));
            float3 outC = min(c, float3(rs)) + compressed - rs;
            return mix(c, max(outC, float3(0.0f)), str);
        }
        default:
            return c;
    }
}

fragment float4 mbl_point_run_frag(
    MBLVertOut in [[stage_in]],
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::sample> origTex [[texture(1)]],
    constant MBLRunParams& rp [[buffer(0)]])
{
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = in.pos.xy / float2(float(rp.width), float(rp.height));
    float4 src = srcTex.sample(sampLin, uv);
    float4 orig = origTex.sample(sampLin, uv);
    float invW = 1.0f / max(float(rp.width), 1.0f);
    float invH = 1.0f / max(float(rp.height), 1.0f);

    float3 col = (src.a > 1e-5f) ? (src.rgb / src.a) : float3(0.0f);
    if (rp.startIdx == 0 && rp.linearGamma != 0u) {
        col = mbl_srgb_to_lin(col);
    }

    uint endIdx = min(rp.endIdx, 16u);
    for (uint i = rp.startIdx; i < endIdx; ++i) {
        if (rp.tools[i].bypassed != 0u) continue;
        col = mbl_eval_point_tool(rp.tools[i].toolEnum, rp.tools[i].p, col, uv, srcTex, sampLin, invW, invH, rp.width, rp.height, rp.linearGamma);
    }

    float outAlpha = src.a;
    if (rp.isFinalPass != 0u) {
        if (rp.linearGamma != 0u) {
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
    if (rp.startIdx == 0 && rp.linearGamma != 0u) {
        col = mbl_srgb_to_lin(col);
    }
    uint endIdx = min(rp.endIdx, 16u);
    for (uint i = rp.startIdx; i < endIdx; ++i) {
        if (rp.tools[i].bypassed != 0u) continue;
        col = mbl_eval_point_tool(rp.tools[i].toolEnum, rp.tools[i].p, col, uv, srcTex, sampLin, invW, invH, rp.width, rp.height, rp.linearGamma);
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
    // Matte Box window mask: clips outer flare source ingress
    float boxSize = clamp(sp.p[6] * 0.01f, 0.05f, 1.0f);
    float boxShade = clamp(sp.p[7] * 0.01f, 0.0f, 1.0f);
    float2 q = abs(uv - 0.5f) * 2.0f;
    float edgeMask = 1.0f - smoothstep(boxSize * 0.7f, max(boxSize * 1.15f, boxSize + 0.08f), max(q.x, q.y));
    float matte = mix(1.0f, edgeMask, boxShade);
    float3 lin = pow(max(c, 0.0f), float3(2.2f)) * matte * s.a;
    dstTex.write(float4(lin, s.a), gid);
}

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

    float spillage = clamp(sp.p[0] * 0.01f, 0.0f, 2.0f);
    float reach    = clamp(sp.p[2] * 0.01f, 0.05f, 1.5f);
    float hazeExp  = exp2(sp.p[3]);
    float reflExp  = exp2(sp.p[4]);
    float reflOn   = sp.p[5];
    float3 tint    = float3(sp.p[8], sp.p[9], sp.p[10]);

    float3 b0 = blur0.sample(sampLin, uv).rgb;
    float3 b1 = blur1.sample(sampLin, uv).rgb;
    float3 b2 = blur2.sample(sampLin, uv).rgb;
    float3 b3 = blur3.sample(sampLin, uv).rgb;

    float w1 = reach;
    float w2 = reach * reach;
    float w3 = reach * reach * reach;
    float wSum = 1.0f + w1 + w2 + w3;
    float3 hazeLin = (b0 + b1 * w1 + b2 * w2 + b3 * w3) / wSum;

    float3 reflLin = float3(0.0f);
    if (reflOn > 0.5f) {
        float2 ruv = 1.0f - uv;
        float3 r1 = blur1.sample(sampLin, ruv).rgb;
        float3 r2 = blur2.sample(sampLin, ruv).rgb;
        reflLin = (r1 * 0.55f + r2 * 0.45f) * reflExp;
    }

    float3 flare = (hazeLin * hazeExp + reflLin) * spillage * tint;
    float3 flareSrgb = pow(max(flare, 0.0f), float3(1.0f / 2.2f));
    float3 outC = c + flareSrgb;
    float flareA = clamp(mbl_luma(flareSrgb) * 1.2f, 0.0f, 1.0f);
    float outA = clamp(max(s.a, flareA), 0.0f, 1.0f);
    dstTex.write(float4(outC * outA, outA), gid);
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

    if (sp.toolEnum == 9u) { // odif: Optical Diffusion
        float hiOnly = clamp(sp.p[4] * 0.01f, 0.0f, 1.0f);
        float l = mbl_luma(c);
        float mask = mix(1.0f, smoothstep(0.35f, 0.85f, l), hiOnly);
        dstTex.write(float4(c * mask * s.a, s.a), gid);
    } else if (sp.toolEnum == 10u || sp.toolEnum == 17u) { // star / anam threshold
        float thresh = sp.p[1];
        float soft = max(sp.p[2], 0.02f);
        float l = mbl_luma(c);
        float m = smoothstep(thresh - soft * 0.5f, thresh + soft * 0.5f, l);
        float boost = exp2(sp.p[3]);
        dstTex.write(float4(c * m * boost * s.a, s.a), gid);
    } else if (sp.toolEnum == 18u) { // strk: Shutter Streak
        float y = abs(uv.y - 0.5f) * 2.0f;
        float edge = smoothstep(clamp(1.0f - sp.p[2], 0.05f, 0.95f), 1.0f, y);
        float boost = exp2(sp.p[1]);
        dstTex.write(float4(c * edge * boost * s.a, s.a), gid);
    } else if (sp.toolEnum == 32u) { // hala: Halation
        float thresh = clamp(sp.p[4] * 0.01f, 0.05f, 0.98f);
        float l = mbl_luma(c);
        float m = smoothstep(thresh - 0.15f, thresh + 0.15f, l);
        dstTex.write(float4(c * m * s.a, s.a), gid);
    } else if (sp.toolEnum == 37u) { // tele: Telecine Net (blooms shadows)
        float l = mbl_luma(c);
        float sh = pow(clamp(1.0f - l, 0.0f, 1.0f), 1.5f);
        dstTex.write(float4(c * sh * s.a, s.a), gid);
    } else {
        dstTex.write(s, gid);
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
    float4 b = blurTex.sample(sampLin, uv);
    float3 bc = (b.a > 1e-5f) ? (b.rgb / b.a) : b.rgb;
    float4 b2 = blurTex2.sample(sampLin, uv);
    float3 bc2 = (b2.a > 1e-5f) ? (b2.rgb / b2.a) : b2.rgb;

    float3 outC = c;
    float outA = s.a;

    if (sp.toolEnum == 9u) { // Optical Diffusion
        float dens = clamp(sp.p[0] * 0.01f, 0.0f, 1.0f);
        float glow = clamp(sp.p[3] * 0.01f, 0.0f, 1.5f);
        float luster = clamp(sp.p[5] * 0.01f, 0.0f, 1.0f);
        float3 tint = float3(sp.p[6], sp.p[7], sp.p[8]);
        if (sp.p[11] > 0.5f) {
            outC = bc;
        } else {
            float3 soft = mix(c, bc * tint, dens * 0.65f);
            float3 scr = 1.0f - (1.0f - soft) * (1.0f - clamp(bc * glow * tint, 0.0f, 1.0f));
            outC = mix(soft, scr, 0.5f + luster * 0.5f);
        }
    } else if (sp.toolEnum == 10u) { // Star Filter
        if (sp.p[8] > 0.5f) {
            outC = bc + bc2;
        } else {
            float3 tint = float3(sp.p[5], sp.p[6], sp.p[7]);
            float3 rays = (bc + bc2) * 0.85f;
            outC = c + rays * tint;
            outA = clamp(max(s.a, mbl_luma(rays)), 0.0f, 1.0f);
        }
    } else if (sp.toolEnum == 14u) { // Edge Softness
        float m = 1.0f - mbl_spot_mask(uv, sp.p[2], sp.p[3], sp.p[4], sp.p[5], 0.45f, sp.p[6], float(w), float(h));
        outC = mix(c, bc, m);
    } else if (sp.toolEnum == 15u) { // Swing-Tilt
        float m = 1.0f - mbl_line_grad_mask(uv, sp.p[2], sp.p[3], sp.p[4], sp.p[5], 0.45f);
        float centerNorm = clamp(0.5f + sp.p[6] * 0.005f, 0.05f, 0.95f);
        float band = clamp(abs(m - centerNorm) * 2.0f, 0.0f, 1.0f);
        outC = mix(c, bc, smoothstep(0.12f, 0.78f, band));
    } else if (sp.toolEnum == 17u) { // Anamorphic Flare
        if (sp.p[9] > 0.5f) {
            outC = bc;
        } else {
            float3 tint = float3(sp.p[6], sp.p[7], sp.p[8]);
            float3 refl = float3(0.0f);
            if (sp.p[4] > 0.5f) {
                refl = blurTex.sample(sampLin, 1.0f - uv).rgb * exp2(sp.p[5]);
            }
            outC = c + (bc + refl) * tint;
            outA = clamp(max(s.a, mbl_luma(bc + refl)), 0.0f, 1.0f);
        }
    } else if (sp.toolEnum == 18u) { // Shutter Streak
        outC = c + bc;
        outA = clamp(max(s.a, mbl_luma(bc)), 0.0f, 1.0f);
    } else if (sp.toolEnum == 20u) { // Clarity
        float amt = sp.p[0] * 0.01f;
        float3 detail = c - bc;
        float l = mbl_luma(c);
        float mid = 1.0f - abs(l - 0.5f) * 1.6f;
        outC = max(c + detail * amt * 1.45f * clamp(mid, 0.25f, 1.0f), float3(0.0f));
    } else if (sp.toolEnum == 32u) { // Halation
        if (sp.p[12] > 0.5f) {
            outC = bc;
        } else {
            float amt = clamp(sp.p[0] * 0.01f, 0.0f, 1.5f);
            float3 spR = clamp(float3(sp.p[9], sp.p[10], sp.p[11]) * 0.01f, 0.0f, 1.0f);
            float3 emul = float3(mix(bc.r, bc2.r, spR.r), mix(bc.g, bc2.g, spR.g), mix(bc.b, bc2.b, spR.b));
            float3 tint = float3(sp.p[6], sp.p[7], sp.p[8]);
            float3 hal = emul * tint * amt * 1.35f;
            outC = 1.0f - (1.0f - clamp(c, 0.0f, 1.0f)) * (1.0f - clamp(hal, 0.0f, 1.0f));
        }
    } else if (sp.toolEnum == 34u) { // Renoiser
        float sh = sp.p[0] * 0.012f;
        float3 sharpC = c + (c - bc) * sh;
        float gAmt = sp.p[2] * 0.0012f;
        float gSize = max(sp.p[3] * 0.04f, 1.0f);
        float2 cell = floor(uv * float2(float(w), float(h)) / gSize);
        float nR = mbl_hash12(cell + float2(1.3f, 7.1f) + fract(sp.timeSec * 23.1f)) - 0.5f;
        float nG = (sp.p[6] > 0.5f) ? nR : (mbl_hash12(cell + float2(5.7f, 2.9f) + fract(sp.timeSec * 19.7f)) - 0.5f);
        float nB = (sp.p[6] > 0.5f) ? nR : (mbl_hash12(cell + float2(9.2f, 4.4f) + fract(sp.timeSec * 29.3f)) - 0.5f);
        float3 chAmt = float3(sp.p[7], sp.p[8], sp.p[9]) * 0.02f;
        float l = mbl_luma(c);
        float tonal = mix(sp.p[15], mix(sp.p[14], sp.p[13], smoothstep(0.35f, 0.85f, l)), smoothstep(0.05f, 0.55f, l)) * 0.01f;
        outC = max(sharpC + float3(nR, nG, nB) * gAmt * chAmt * tonal, float3(0.0f));
    } else if (sp.toolEnum == 37u) { // Telecine Net
        float dens = clamp(sp.p[1] * 0.01f, 0.0f, 1.0f);
        float3 outTmp = mix(c, c + bc * 0.65f, dens) * exp2(sp.p[2]);
        outC = max(outTmp, float3(0.0f));
    }

    dstTex.write(float4(outC * outA, outA), gid);
}
