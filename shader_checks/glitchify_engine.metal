#include <metal_stdlib>
using namespace metal;

struct GlitchifyParams {
    uint width;
    uint height;
    float timeSec;
    float glitchAmount;      // 0..100

    float glitchSpeed;       // 0..100
    uint randomSeed;
    float trCompletion;      // 0..100
    float trSoftness;        // 0..100

    uint trChannel;          // 0..8
    float tfPosX;            // normalized 0..1 (already wiggled)
    float tfPosY;            // normalized 0..1 (already wiggled)
    float tfScale;           // 1.0 = 100% (already wiggled)

    float tfCropL;           // normalized 0..1 (already wiggled)
    float tfCropT;           // normalized 0..1
    float tfCropR;           // normalized 0..1
    float tfCropB;           // normalized 0..1

    float tfOpacity;         // 0..1
    uint tfBlendMode;        // 0..12
    uint tfCompOver;         // 0/1
    uint chSplitMode;        // 0..8

    float chSplitH;          // -100..100
    float chSplitV;          // -100..100
    float chSplitSpeed;      // 0..10
    float chScaleAmt;        // -800..800

    uint chScaleChan;        // 0..7
    uint chScaleVert;        // 0/1
    float chScaleOffset;     // 0..100
    float chScaleSpeed;      // 0..10

    uint chBlendMode;        // 0..12
    float colOffset;         // 0..100
    float colAmount;         // 0..100
    float colOpacity;        // 0..1

    uint colBlendMode;       // 0..12
    float pxStreak;          // 0..100
    uint pxVertSort;         // 0/1
    float slAmount;          // 0..100

    float slPos;             // 0..100
    float slOpacity;         // 0..1
    uint slBlendMode;        // 0..12
    float blkAmount;         // 0..100

    float blkSpeed;          // 0..100
    float blkHSize;          // 10..1000
    float blkVSize;          // 10..1000
    uint blkDir;             // 0=H, 1=V, 2=HV

    uint imgBlendMode;       // 0..12
    float compMult;          // 0..100
    float compDither;        // 0..100
    float compJpeg;          // 0..100

    float advGain;           // 0..5
    float advLacunarity;     // 0..30
    uint advOctaves;         // 1..16
    uint advRepeatEdge;      // 0/1

    uint advSigmoidal;       // 0/1
    float advScaleQuant;     // 1..64
    uint advFillGaps;        // 0/1
    uint advPxUseNoise;      // 0/1

    float advPxCutoff;       // 0..100
    float advSlQuality;      // 0..100
    float advSlMaxShift;     // 0..100
    float advSlQuant;        // 1..64

    float advBlkGroup;       // 0..1000
    float period;            // pow(0.93423808, glitchSpeed) * 90.0
    float framePhase;        // fract(t / period)
    uint frameIdx;           // floor(t / period)
};

// ---- Noise Engine (Glitchify 0x180067a50 / 0x180068670) ----

inline float glitch_hash21(float2 p, uint seed) {
    uint x = as_type<uint>(int(floor(p.x))) * 374761393u +
             as_type<uint>(int(floor(p.y))) * 668265263u +
             seed * 1442695041u;
    x = (x ^ (x >> 13)) * 1274126177u;
    x = x ^ (x >> 16);
    return float(x & 0x00ffffffu) / 16777216.0f;
}

inline float glitch_vnoise(float2 p, uint seed) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0f - 2.0f * f);
    float a = glitch_hash21(i + float2(0.0f, 0.0f), seed);
    float b = glitch_hash21(i + float2(1.0f, 0.0f), seed);
    float c = glitch_hash21(i + float2(0.0f, 1.0f), seed);
    float d = glitch_hash21(i + float2(1.0f, 1.0f), seed);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

inline float glitch_fbm(float2 xy, float t, constant GlitchifyParams& p) {
    float freq = 1.0f;
    float amp = 1.0f;
    float sum = 0.0f;
    float norm = 0.0f;
    uint oct = clamp(p.advOctaves, 1u, 16u);
    float gain = clamp(p.advGain, 0.0f, 5.0f);
    float lac = max(p.advLacunarity, 0.01f);
    float invLac = 1.0f / lac;

    float tScaled = t / max(p.period, 0.001f);
    uint f0 = uint(max(floor(tScaled), 0.0f));
    float fracT = fract(tScaled);
    uint s0 = p.randomSeed + f0 * 97u;
    uint s1 = p.randomSeed + (f0 + 1u) * 97u;

    for (uint o = 0; o < oct; ++o) {
        float2 coord = xy * (0.01f * freq);
        float n0 = glitch_vnoise(coord, s0 + o * 13u);
        float n1 = glitch_vnoise(coord, s1 + o * 13u);
        sum += mix(n0, n1, fracT) * amp;
        norm += amp;
        freq *= lac;
        amp *= clamp(gain * invLac * 2.0f, 0.0f, 1.0f);
        if (amp < 0.001f) break;
    }
    return clamp(sum / max(norm, 1e-5f), 0.0f, 1.0f);
}

// ---- Color space & channel helpers ----

inline float glitch_luma(float3 c) {
    return dot(c, float3(0.299f, 0.587f, 0.114f));
}

inline float3 glitch_rgb2yuv(float3 c) {
    float y  = 0.299f * c.r + 0.587f * c.g + 0.114f * c.b;
    float cb = -0.168736f * c.r - 0.331264f * c.g + 0.5f * c.b + 0.5f;
    float cr =  0.5f * c.r - 0.418688f * c.g - 0.081312f * c.b + 0.5f;
    return float3(y, cb, cr);
}

inline float3 glitch_yuv2rgb(float3 yuv) {
    float y = yuv.x;
    float cb = yuv.y - 0.5f;
    float cr = yuv.z - 0.5f;
    return clamp(float3(
        y + 1.402f * cr,
        y - 0.344136f * cb - 0.714136f * cr,
        y + 1.772f * cb
    ), 0.0f, 1.0f);
}

inline float3 glitch_rgb2hsv(float3 c) {
    float cmax = max(c.r, max(c.g, c.b));
    float cmin = min(c.r, min(c.g, c.b));
    float delta = cmax - cmin;
    float h = 0.0f;
    if (delta > 1e-5f) {
        if (cmax == c.r)      h = fmod((c.g - c.b) / delta + 6.0f, 6.0f);
        else if (cmax == c.g) h = (c.b - c.r) / delta + 2.0f;
        else                  h = (c.r - c.g) / delta + 4.0f;
        h /= 6.0f;
    }
    float s = (cmax > 1e-5f) ? (delta / cmax) : 0.0f;
    return float3(h, s, cmax);
}

inline float3 glitch_hsv2rgb(float3 hsv) {
    float h = fract(hsv.x) * 6.0f;
    float s = clamp(hsv.y, 0.0f, 1.0f);
    float v = clamp(hsv.z, 0.0f, 1.0f);
    float c = v * s;
    float x = c * (1.0f - fabs(fmod(h, 2.0f) - 1.0f));
    float m = v - c;
    float3 rgb = float3(0.0f);
    if (h < 1.0f)      rgb = float3(c, x, 0.0f);
    else if (h < 2.0f) rgb = float3(x, c, 0.0f);
    else if (h < 3.0f) rgb = float3(0.0f, c, x);
    else if (h < 4.0f) rgb = float3(0.0f, x, c);
    else if (h < 5.0f) rgb = float3(x, 0.0f, c);
    else               rgb = float3(c, 0.0f, x);
    return rgb + m;
}

inline float glitch_channel_val(float4 rgba, uint ch) {
    float3 hsv = glitch_rgb2hsv(rgba.rgb);
    float cmax = max(rgba.r, max(rgba.g, rgba.b));
    float cmin = min(rgba.r, min(rgba.g, rgba.b));
    float lightness = 0.5f * (cmax + cmin);
    switch (ch) {
        case 0u: return glitch_luma(rgba.rgb); // Luma
        case 1u: return lightness;             // Lightness
        case 2u: return hsv.x;                 // Hue
        case 3u: return hsv.y;                 // Saturation
        case 4u: return rgba.r;
        case 5u: return rgba.g;
        case 6u: return rgba.b;
        default: return rgba.a;
    }
}

// ---- AE Transfer Mode Blend ----
inline float3 glitch_blend_rgb(float3 dst, float3 src, uint mode) {
    switch (mode) {
        case 1u: return dst * src;                                                    // Multiply
        case 2u: return 1.0f - (1.0f - dst) * (1.0f - src);                           // Screen
        case 3u: return select(1.0f - 2.0f * (1.0f - dst) * (1.0f - src), 2.0f * dst * src, dst < 0.5f); // Overlay
        case 4u: return clamp(dst + src, 0.0f, 1.0f);                                 // Add
        case 5u: return min(dst, src);                                                // Darken
        case 6u: return max(dst, src);                                                // Lighten
        case 7u: return fabs(dst - src);                                              // Difference
        case 8u: return dst + src - 2.0f * dst * src;                                 // Exclusion
        case 9u: return select(1.0f - 2.0f * (1.0f - dst) * (1.0f - src), 2.0f * dst * src, src < 0.5f); // Hard Light
        case 10u: return mix(2.0f * dst * src + dst * dst * (1.0f - 2.0f * src),
                             sqrt(max(dst, 0.0f)) * (2.0f * src - 1.0f) + 2.0f * dst * (1.0f - src),
                             step(0.5f, src));                                        // Soft Light
        case 11u: return clamp(dst / max(1.0f - src, 1e-4f), 0.0f, 1.0f);             // Color Dodge
        case 12u: return 1.0f - clamp((1.0f - dst) / max(src, 1e-4f), 0.0f, 1.0f);    // Color Burn
        default: return src;                                                          // Normal
    }
}

inline float4 glitch_composite(float4 dst, float4 src, uint mode, float opacity) {
    float3 blended = glitch_blend_rgb(dst.rgb, src.rgb, mode);
    float a = clamp(opacity, 0.0f, 1.0f) * src.a;
    return float4(mix(dst.rgb, blended, a), max(dst.a, a));
}

inline float2 glitch_wrap_uv(float2 uv, uint repeatEdge) {
    if (repeatEdge != 0u) return clamp(uv, 0.0f, 1.0f);
    return uv;
}

inline float4 glitch_sample(texture2d<float, access::sample> tex, float2 uv, uint repeatEdge) {
    constexpr sampler sClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    if (repeatEdge != 0u) {
        return tex.sample(sClamp, clamp(uv, 0.0f, 1.0f));
    }
    if (uv.x < 0.0f || uv.x > 1.0f || uv.y < 0.0f || uv.y > 1.0f) {
        return float4(0.0f);
    }
    return tex.sample(sClamp, uv);
}

// ---- Kernel 1: Show Noise Engine ----
kernel void glitchify_show_noise(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant GlitchifyParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    float n = glitch_fbm(float2(gid), p.timeSec, p);
    dstTex.write(float4(n, n, n, 1.0f), gid);
}

// ---- Kernel 2: Transform Glitch (0x180065620 / 0x1800658f0) ----
kernel void glitchify_transform(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant GlitchifyParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    float2 uv = (float2(gid) + 0.5f) / float2(float(p.width), float(p.height));
    constexpr sampler sLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float4 orig = srcTex.sample(sLin, uv);

    float sc = max(p.tfScale, 0.01f);
    float2 srcUV = (uv - float2(p.tfPosX, p.tfPosY)) / sc + float2(0.5f);

    float4 fg = float4(0.0f);
    if (srcUV.x >= p.tfCropL && srcUV.x <= p.tfCropR &&
        srcUV.y >= p.tfCropT && srcUV.y <= p.tfCropB &&
        srcUV.x >= 0.0f && srcUV.x <= 1.0f && srcUV.y >= 0.0f && srcUV.y <= 1.0f) {
        fg = srcTex.sample(sLin, srcUV);
    }

    float4 bg = (p.tfCompOver != 0u) ? orig : float4(0.0f, 0.0f, 0.0f, orig.a);
    float4 outCol = glitch_composite(bg, fg, p.tfBlendMode, p.tfOpacity);
    if (p.tfCompOver == 0u && p.tfBlendMode == 0u) {
        outCol = float4(fg.rgb * p.tfOpacity, fg.a * p.tfOpacity);
    }
    dstTex.write(outCol, gid);
}

// ---- Kernel 3: Channel Split (0x1800590a0) ----
kernel void glitchify_channel_split(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant GlitchifyParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    float2 invSz = 1.0f / float2(float(p.width), float(p.height));
    float2 uv = (float2(gid) + 0.5f) * invSz;

    float gAmt = p.glitchAmount * 0.01f;
    float t = p.timeSec * p.chSplitSpeed;
    float nH = glitch_fbm(float2(50.0f, 50.0f), t, p) * 2.0f - 1.0f;
    float nV = glitch_fbm(float2(50.0f, 150.0f), t, p) * 2.0f - 1.0f;
    float2 delta = float2(p.chSplitH * nH, p.chSplitV * nV) * 0.4f * gAmt * invSz;

    float4 base = glitch_sample(srcTex, uv, p.advRepeatEdge);
    float4 sPos = glitch_sample(srcTex, uv + delta, p.advRepeatEdge);
    float4 sNeg = glitch_sample(srcTex, uv - delta, p.advRepeatEdge);

    float3 rgb = base.rgb;
    if (p.chSplitMode == 0u) {
        rgb = float3(sPos.r, sNeg.g, sNeg.b);
    } else if (p.chSplitMode == 1u) {
        rgb = float3(sNeg.r, sPos.g, sNeg.b);
    } else if (p.chSplitMode == 2u) {
        rgb = float3(sNeg.r, sNeg.g, sPos.b);
    } else if (p.chSplitMode >= 3u && p.chSplitMode <= 5u) {
        float3 yuv0 = glitch_rgb2yuv(base.rgb);
        float3 yuvP = glitch_rgb2yuv(sPos.rgb);
        if (p.chSplitMode == 3u) yuv0.x = yuvP.x;
        else if (p.chSplitMode == 4u) yuv0.y = yuvP.y;
        else yuv0.z = yuvP.z;
        rgb = glitch_yuv2rgb(yuv0);
    } else {
        float3 hsv0 = glitch_rgb2hsv(base.rgb);
        float3 hsvP = glitch_rgb2hsv(sPos.rgb);
        if (p.chSplitMode == 6u) hsv0.x = hsvP.x;
        else if (p.chSplitMode == 7u) hsv0.y = hsvP.y;
        else hsv0.z = hsvP.z;
        rgb = glitch_hsv2rgb(hsv0);
    }
    dstTex.write(float4(rgb, base.a), gid);
}

// ---- Kernel 4: Channel Scale (0x180057e60) ----
kernel void glitchify_channel_scale(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant GlitchifyParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    float2 invSz = 1.0f / float2(float(p.width), float(p.height));
    float2 uv = (float2(gid) + 0.5f) * invSz;
    constexpr sampler sLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float4 orig = srcTex.sample(sLin, uv);

    float gAmt = p.glitchAmount * 0.01f;
    float n = glitch_fbm(float2(120.0f, 240.0f), p.timeSec * p.chScaleSpeed, p);
    if (p.advSigmoidal != 0u) {
        n = 1.0f / (1.0f + exp(-(n - 0.5f) * 4.0f));
    }
    float qSteps = max(p.advScaleQuant, 1.0f);
    n = floor(n * qSteps) / qSteps;
    float mult = (n - 0.5f) * 2.0f;

    float chVal = glitch_channel_val(orig, p.chScaleChan);
    float shiftPx = (chVal - p.chScaleOffset * 0.01f) * p.chScaleAmt * gAmt * mult * 0.25f;
    float2 off = (p.chScaleVert != 0u) ? float2(0.0f, shiftPx * invSz.y) : float2(shiftPx * invSz.x, 0.0f);
    float4 shifted = glitch_sample(srcTex, uv - off, 1u);
    if (p.advFillGaps != 0u && length(off) > 1e-5f) {
        float4 s2 = glitch_sample(srcTex, uv - off * 0.5f, 1u);
        shifted = 0.5f * (shifted + s2);
    }
    dstTex.write(glitch_composite(orig, shifted, p.chBlendMode, 1.0f), gid);
}

// ---- Kernel 5: Color Glitch (0x18005bbd0) ----
kernel void glitchify_color_glitch(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant GlitchifyParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    constexpr sampler sPt(coord::normalized, address::clamp_to_edge, filter::nearest);
    float2 invSz = 1.0f / float2(float(p.width), float(p.height));
    float2 uv = (float2(gid) + 0.5f) * invSz;
    float4 orig = srcTex.sample(sPt, uv);

    int offsetBytes = int(p.colOffset * 80.0f);
    int offsetPx = offsetBytes >> 2;
    int chanRot = offsetBytes & 3;

    int flat = int(gid.y * p.width + gid.x);
    int srcFlat = max(flat - offsetPx, 0);
    uint2 srcCoord = uint2(uint(srcFlat) % p.width, uint(srcFlat) / p.width);
    float2 srcUV = (float2(srcCoord) + 0.5f) * invSz;
    float4 srcPx = srcTex.sample(sPt, srcUV);

    float n = glitch_fbm(float2(50.0f, 50.0f), p.timeSec, p);
    float scale = (n * 0.2f + 0.8f) * (p.colAmount * 0.01f) * (p.glitchAmount * 0.01f);

    // Exact signed-byte wrapping byte-shift corruption from 0x18005bcf0
    int4 dBytes = int4(clamp(orig * 255.0f, 0.0f, 255.0f));
    int4 sBytes = int4(clamp(srcPx * 255.0f, 0.0f, 255.0f));
    int4 sSigned = select(sBytes, sBytes - 256, sBytes >= 128);
    int4 sScaled = int4(float4(sSigned) * scale);

    int4 rotScaled = sScaled;
    if (chanRot == 1)      rotScaled = int4(sScaled.w, sScaled.x, sScaled.y, sScaled.z);
    else if (chanRot == 2) rotScaled = int4(sScaled.z, sScaled.w, sScaled.x, sScaled.y);
    else if (chanRot == 3) rotScaled = int4(sScaled.y, sScaled.z, sScaled.w, sScaled.x);

    int4 outBytes = (dBytes + rotScaled) & 255;
    float4 corrupted = float4(outBytes) / 255.0f;
    corrupted.a = orig.a;

    dstTex.write(glitch_composite(orig, corrupted, p.colBlendMode, p.colOpacity), gid);
}

// ---- Kernel 6: Pixel Streak / Sort (0x180066f40 / 0x180067130) ----
kernel void glitchify_pixel_sort(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant GlitchifyParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    constexpr sampler sLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSz = 1.0f / float2(float(p.width), float(p.height));
    float2 uv = (float2(gid) + 0.5f) * invSz;
    float4 orig = srcTex.sample(sLin, uv);

    float lineCoord = (p.pxVertSort != 0u) ? float(gid.x) : float(gid.y);
    if (p.advPxUseNoise != 0u) {
        float rowN = glitch_fbm(float2(lineCoord, 1.0f), p.timeSec, p) * 100.0f;
        if (rowN < p.advPxCutoff) {
            dstTex.write(orig, gid);
            return;
        }
    }

    float streakLen = p.pxStreak * 40.0f * (p.glitchAmount * 0.01f) * 0.01f;
    int maxSteps = clamp(int(streakLen * 0.5f) + 2, 2, 24);
    float2 dir = (p.pxVertSort != 0u) ? float2(0.0f, invSz.y) : float2(invSz.x, 0.0f);

    float bestL = glitch_luma(orig.rgb);
    float4 bestC = orig;
    for (int i = -maxSteps; i <= maxSteps; ++i) {
        float2 suv = clamp(uv + dir * float(i * 2), 0.0f, 1.0f);
        float4 c = srcTex.sample(sLin, suv);
        float l = glitch_luma(c.rgb);
        if (l > bestL) {
            bestL = l;
            bestC = c;
        }
    }
    float blendT = clamp(p.pxStreak * 0.01f * (p.glitchAmount * 0.01f), 0.0f, 1.0f);
    dstTex.write(mix(orig, bestC, blendT), gid);
}

// ---- Kernel 7: Glitch Slice (0x18005e0e0) ----
kernel void glitchify_slice(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant GlitchifyParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    constexpr sampler sLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSz = 1.0f / float2(float(p.width), float(p.height));
    float2 uv = (float2(gid) + 0.5f) * invSz;
    float4 orig = srcTex.sample(sLin, uv);

    float bandCount = max(mix(4.0f, 120.0f, p.advSlQuality * 0.01f), 1.0f);
    float bandId = floor(uv.y * bandCount);
    float nBand = glitch_fbm(float2(bandId * 13.0f, 7.0f), p.timeSec, p);
    float qSteps = max(p.advSlQuant, 1.0f);
    nBand = floor(nBand * qSteps) / qSteps;

    float activeProb = clamp((p.slAmount * 0.01f) * (p.glitchAmount * 0.01f), 0.0f, 1.0f);
    float gate = step(1.0f - activeProb, glitch_hash21(float2(bandId, float(p.frameIdx)), p.randomSeed + 33u));

    float shiftNorm = (nBand - 0.5f) * 2.0f * (p.advSlMaxShift * 0.01f) * gate;
    float posBias = (p.slPos - 50.0f) * 0.02f;
    float2 suv = float2(fract(uv.x + shiftNorm + posBias * gate), uv.y);
    float4 sliced = srcTex.sample(sLin, suv);

    dstTex.write(glitch_composite(orig, sliced, p.slBlendMode, p.slOpacity), gid);
}

// ---- Kernel 8: Glitch Block (0x180065a50) ----
kernel void glitchify_block(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant GlitchifyParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    constexpr sampler sLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSz = 1.0f / float2(float(p.width), float(p.height));
    float2 uv = (float2(gid) + 0.5f) * invSz;
    float4 orig = srcTex.sample(sLin, uv);

    float bw = max(p.blkHSize, 4.0f);
    float bh = max(p.blkVSize, 4.0f);
    float2 blockId = floor(float2(gid) / float2(bw, bh));
    float grp = max(p.advBlkGroup * 0.04f, 0.25f);
    float tBlk = p.timeSec * (p.blkSpeed / 25.0f);

    float nGate = glitch_fbm(blockId * grp, tBlk, p);
    float thresh = 1.0f - clamp((p.blkAmount * 0.01f) * (p.glitchAmount * 0.01f), 0.0f, 1.0f);
    if (nGate < thresh) {
        dstTex.write(orig, gid);
        return;
    }

    float rx = (glitch_hash21(blockId + float2(float(p.frameIdx), 1.0f), p.randomSeed + 71u) - 0.5f) * 0.35f;
    float ry = (glitch_hash21(blockId + float2(2.0f, float(p.frameIdx)), p.randomSeed + 93u) - 0.5f) * 0.35f;
    float2 disp = float2(0.0f);
    if (p.blkDir == 0u)      disp = float2(rx, 0.0f);
    else if (p.blkDir == 1u) disp = float2(0.0f, ry);
    else                     disp = float2(rx, ry);

    float4 blkCol = srcTex.sample(sLin, fract(uv + disp));
    dstTex.write(glitch_composite(orig, blkCol, p.imgBlendMode, 1.0f), gid);
}

// ---- Kernel 9: Compression Dither (0x18005be30) ----
kernel void glitchify_dither(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant GlitchifyParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    constexpr sampler sPt(coord::normalized, address::clamp_to_edge, filter::nearest);
    float2 uv = (float2(gid) + 0.5f) / float2(float(p.width), float(p.height));
    float4 c = srcTex.sample(sPt, uv);

    int stepVal = int((p.compDither * p.compMult * 0.01f) * (p.glitchAmount * 0.01f));
    if (stepVal <= 1) {
        dstTex.write(c, gid);
        return;
    }

    constant static float bayer8[64] = {
         0.0f/64.0f, 32.0f/64.0f,  8.0f/64.0f, 40.0f/64.0f,  2.0f/64.0f, 34.0f/64.0f, 10.0f/64.0f, 42.0f/64.0f,
        48.0f/64.0f, 16.0f/64.0f, 56.0f/64.0f, 24.0f/64.0f, 50.0f/64.0f, 18.0f/64.0f, 58.0f/64.0f, 26.0f/64.0f,
        12.0f/64.0f, 44.0f/64.0f,  4.0f/64.0f, 36.0f/64.0f, 14.0f/64.0f, 46.0f/64.0f,  6.0f/64.0f, 38.0f/64.0f,
        60.0f/64.0f, 28.0f/64.0f, 52.0f/64.0f, 20.0f/64.0f, 62.0f/64.0f, 30.0f/64.0f, 54.0f/64.0f, 22.0f/64.0f,
         3.0f/64.0f, 35.0f/64.0f, 11.0f/64.0f, 43.0f/64.0f,  1.0f/64.0f, 33.0f/64.0f,  9.0f/64.0f, 41.0f/64.0f,
        51.0f/64.0f, 19.0f/64.0f, 59.0f/64.0f, 27.0f/64.0f, 49.0f/64.0f, 17.0f/64.0f, 57.0f/64.0f, 25.0f/64.0f,
        15.0f/64.0f, 47.0f/64.0f,  7.0f/64.0f, 39.0f/64.0f, 13.0f/64.0f, 45.0f/64.0f,  5.0f/64.0f, 37.0f/64.0f,
        63.0f/64.0f, 31.0f/64.0f, 55.0f/64.0f, 23.0f/64.0f, 61.0f/64.0f, 29.0f/64.0f, 53.0f/64.0f, 21.0f/64.0f
    };
    float b = bayer8[(gid.y & 7u) * 8u + (gid.x & 7u)] - 0.5f;
    float s = float(stepVal) / 255.0f;
    float3 q = clamp(floor((c.rgb + b * s) / s + 0.5f) * s, 0.0f, 1.0f);
    dstTex.write(float4(q, c.a), gid);
}

// ---- Kernel 10: Compression JPEG 8x8 DCT (0x18005c710) ----
kernel void glitchify_jpeg_dct(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant GlitchifyParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 tid [[thread_position_in_threadgroup]])
{
    threadgroup float Yb[8][8];
    threadgroup float Cbb[8][8];
    threadgroup float Crb[8][8];
    threadgroup float tmpY[8][8];
    threadgroup float tmpCb[8][8];
    threadgroup float tmpCr[8][8];

    uint2 clamped = uint2(min(gid.x, max(p.width, 1u) - 1u), min(gid.y, max(p.height, 1u) - 1u));
    constexpr sampler sPt(coord::normalized, address::clamp_to_edge, filter::nearest);
    float2 uv = (float2(clamped) + 0.5f) / float2(float(p.width), float(p.height));
    float4 c = srcTex.sample(sPt, uv);

    float3 yuv = glitch_rgb2yuv(c.rgb);
    Yb[tid.y][tid.x]  = (yuv.x - 0.5f) * 255.0f;
    Cbb[tid.y][tid.x] = (yuv.y - 0.5f) * 255.0f;
    Crb[tid.y][tid.x] = (yuv.z - 0.5f) * 255.0f;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // 1D DCT rows
    float u = float(tid.x);
    float alphaU = (tid.x == 0u) ? 0.70710678f : 1.0f;
    float sumY = 0.0f, sumCb = 0.0f, sumCr = 0.0f;
    for (uint x = 0u; x < 8u; ++x) {
        float cosVal = cos((2.0f * float(x) + 1.0f) * u * 0.19634954f); // pi/16
        sumY  += Yb[tid.y][x]  * cosVal;
        sumCb += Cbb[tid.y][x] * cosVal;
        sumCr += Crb[tid.y][x] * cosVal;
    }
    tmpY[tid.y][tid.x]  = 0.5f * alphaU * sumY;
    tmpCb[tid.y][tid.x] = 0.5f * alphaU * sumCb;
    tmpCr[tid.y][tid.x] = 0.5f * alphaU * sumCr;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // 1D DCT cols + JPEG quantize
    float v = float(tid.y);
    float alphaV = (tid.y == 0u) ? 0.70710678f : 1.0f;
    float dY = 0.0f, dCb = 0.0f, dCr = 0.0f;
    for (uint y = 0u; y < 8u; ++y) {
        float cosVal = cos((2.0f * float(y) + 1.0f) * v * 0.19634954f);
        dY  += tmpY[y][tid.x]  * cosVal;
        dCb += tmpCb[y][tid.x] * cosVal;
        dCr += tmpCr[y][tid.x] * cosVal;
    }
    dY  *= 0.5f * alphaV;
    dCb *= 0.5f * alphaV;
    dCr *= 0.5f * alphaV;

    constant static float qLuma[64] = {
        16,11,10,16,24,40,51,61, 12,12,14,19,26,58,60,55,
        14,13,16,24,40,57,69,56, 14,17,22,29,51,87,80,62,
        18,22,37,56,68,109,103,77, 24,35,55,64,81,104,113,92,
        49,64,78,87,103,121,120,101, 72,92,95,98,112,100,103,99
    };
    constant static float qChroma[64] = {
        17,18,24,47,99,99,99,99, 18,21,26,66,99,99,99,99,
        24,26,56,99,99,99,99,99, 47,66,99,99,99,99,99,99,
        99,99,99,99,99,99,99,99, 99,99,99,99,99,99,99,99,
        99,99,99,99,99,99,99,99, 99,99,99,99,99,99,99,99
    };
    float q = 100.0f - (p.compJpeg * p.compMult * 0.01f) * (p.glitchAmount * 0.01f);
    float qScale = (q < 50.0f) ? (300.0f / max(q + 16.0f, 1.0f)) : max(9.1f - 0.091f * q, 0.05f);
    uint idx = tid.y * 8u + tid.x;
    float ql = max(qLuma[idx] * qScale, 1.0f);
    float qc = max(qChroma[idx] * qScale, 1.0f);

    Yb[tid.y][tid.x]  = round(dY / ql) * ql;
    Cbb[tid.y][tid.x] = round(dCb / qc) * qc;
    Crb[tid.y][tid.x] = round(dCr / qc) * qc;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // 1D IDCT cols
    float iy = 0.0f, icb = 0.0f, icr = 0.0f;
    float fy = float(tid.y);
    for (uint kv = 0u; kv < 8u; ++kv) {
        float av = (kv == 0u) ? 0.70710678f : 1.0f;
        float cv = av * cos((2.0f * fy + 1.0f) * float(kv) * 0.19634954f);
        iy  += Yb[kv][tid.x]  * cv;
        icb += Cbb[kv][tid.x] * cv;
        icr += Crb[kv][tid.x] * cv;
    }
    tmpY[tid.y][tid.x]  = 0.5f * iy;
    tmpCb[tid.y][tid.x] = 0.5f * icb;
    tmpCr[tid.y][tid.x] = 0.5f * icr;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // 1D IDCT rows
    float rx = 0.0f, rcb = 0.0f, rcr = 0.0f;
    float fx = float(tid.x);
    for (uint ku = 0u; ku < 8u; ++ku) {
        float au = (ku == 0u) ? 0.70710678f : 1.0f;
        float cu = au * cos((2.0f * fx + 1.0f) * float(ku) * 0.19634954f);
        rx  += tmpY[tid.y][ku]  * cu;
        rcb += tmpCb[tid.y][ku] * cu;
        rcr += tmpCr[tid.y][ku] * cu;
    }
    float3 outYUV = float3(0.5f * rx, 0.5f * rcb, 0.5f * rcr) / 255.0f + 0.5f;
    if (gid.x < p.width && gid.y < p.height) {
        dstTex.write(float4(glitch_yuv2rgb(outYUV), c.a), gid);
    }
}

// ---- Kernel 11: Transition Wipe (0x180065620) ----
kernel void glitchify_transition(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant GlitchifyParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    constexpr sampler sPt(coord::normalized, address::clamp_to_edge, filter::nearest);
    float2 uv = (float2(gid) + 0.5f) / float2(float(p.width), float(p.height));
    float4 c = srcTex.sample(sPt, uv);

    float comp = clamp(p.trCompletion * 0.01f, 0.0f, 1.0f);
    if (comp <= 0.0f) {
        dstTex.write(c, gid);
        return;
    }

    float val = 0.0f;
    if (p.trChannel == 8u) {
        val = glitch_fbm(float2(gid), p.timeSec, p) * 255.0f;
    } else {
        uint mapCh = 0u;
        if (p.trChannel == 0u) mapCh = 4u;      // Red
        else if (p.trChannel == 1u) mapCh = 5u; // Green
        else if (p.trChannel == 2u) mapCh = 6u; // Blue
        else if (p.trChannel == 3u) mapCh = 7u; // Alpha
        else if (p.trChannel == 4u) mapCh = 0u; // Luminance
        else if (p.trChannel == 5u) mapCh = 1u; // Lightness
        else if (p.trChannel == 6u) mapCh = 2u; // Hue
        else mapCh = 3u;                        // Saturation
        val = glitch_channel_val(c, mapCh) * 255.0f;
    }

    float soft = max(p.trSoftness, 0.01f);
    float alpha = clamp(((val - (soft + 255.0f) * comp) * 255.0f / soft + 255.0f) / 255.0f, 0.0f, 1.0f);
    dstTex.write(float4(c.rgb * alpha, c.a * alpha), gid);
}

// ---- Fullscreen Blit Shaders ----
struct GlitchifyVSOut {
    float4 position [[position]];
    float2 uv;
};

vertex GlitchifyVSOut glitchify_vs(uint vid [[vertex_id]]) {
    float2 pos[3] = {
        float2(-1.0f, -1.0f),
        float2( 3.0f, -1.0f),
        float2(-1.0f,  3.0f)
    };
    GlitchifyVSOut out;
    out.position = float4(pos[vid], 0.0f, 1.0f);
    out.uv = float2(pos[vid].x * 0.5f + 0.5f, 0.5f - pos[vid].y * 0.5f);
    return out;
}

fragment float4 glitchify_fs(
    GlitchifyVSOut in [[stage_in]],
    texture2d<float, access::sample> tex [[texture(0)]])
{
    constexpr sampler sLin(coord::normalized, address::clamp_to_edge, filter::linear);
    return tex.sample(sLin, in.uv);
}
