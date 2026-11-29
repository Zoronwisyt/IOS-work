#include <metal_stdlib>
using namespace metal;

struct AMOFRefineParams {
    uint width;
    uint height;
    int radius;
    float lambda;
    float maxDisp;
    int hasPrior;
};

struct AMOFSmoothParams {
    uint width;
    uint height;
    float sigmaLuma;
};

struct AMOFInterpParams {
    uint width;
    uint height;
    float alpha;
    float flowScaleX;
    float flowScaleY;
    float fbThreshold;
    float photoWeight;
};

// 1. Convert BGRA frame to R16Float Rec.709 luma
kernel void of_rgba_to_luma(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write> dstLuma [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint w = dstLuma.get_width();
    uint h = dstLuma.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(w, h);
    float4 c = srcTex.sample(s, uv);
    float y = dot(c.rgb, float3(0.2126f, 0.7152f, 0.0722f));
    dstLuma.write(float4(y, 0.0f, 0.0f, 1.0f), gid);
}

// 2. 2x2 Gaussian-like box downscale for luma pyramid
kernel void of_luma_downscale(
    texture2d<float, access::sample> srcLuma [[texture(0)]],
    texture2d<float, access::write> dstLuma [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint w = dstLuma.get_width();
    uint h = dstLuma.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 inv = 1.0f / float2(w, h);
    float2 uv = (float2(gid) + 0.5f) * inv;
    float2 d = 0.25f * inv;
    float y = 0.25f * (
        srcLuma.sample(s, uv + float2(-d.x, -d.y)).r +
        srcLuma.sample(s, uv + float2( d.x, -d.y)).r +
        srcLuma.sample(s, uv + float2(-d.x,  d.y)).r +
        srcLuma.sample(s, uv + float2( d.x,  d.y)).r
    );
    dstLuma.write(float4(y, 0.0f, 0.0f, 1.0f), gid);
}

// 3. Coarse-to-fine Pyramidal Lucas-Kanade dense optical flow refinement
kernel void of_pyr_lk_refine(
    texture2d<float, access::sample> luma0 [[texture(0)]],
    texture2d<float, access::sample> luma1 [[texture(1)]],
    texture2d<float, access::sample> priorFlow [[texture(2)]],
    texture2d<float, access::write> outFlow [[texture(3)]],
    constant AMOFRefineParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = 1.0f / float2(float(p.width), float(p.height));
    float2 uv = (float2(gid) + 0.5f) * invSize;

    float2 flow = float2(0.0f, 0.0f);
    if (p.hasPrior != 0) {
        flow = priorFlow.sample(s, uv).rg;
        if (p.hasPrior == 2) {
            flow *= 2.0f; // upsampled from coarser pyramid level
        }
    }

    float a11 = p.lambda;
    float a12 = 0.0f;
    float a22 = p.lambda;
    float b1 = 0.0f;
    float b2 = 0.0f;

    int R = p.radius;
    float invTwoSigma2 = (R > 1) ? (1.0f / 4.5f) : (1.0f / 2.0f);

    for (int dy = -R; dy <= R; ++dy) {
        for (int dx = -R; dx <= R; ++dx) {
            float w = exp(-float(dx * dx + dy * dy) * invTwoSigma2);
            float2 q = uv + float2(float(dx), float(dy)) * invSize;

            float i0 = luma0.sample(s, q).r;
            float ix0 = 0.5f * (luma0.sample(s, q + float2(invSize.x, 0.0f)).r -
                                luma0.sample(s, q - float2(invSize.x, 0.0f)).r);
            float iy0 = 0.5f * (luma0.sample(s, q + float2(0.0f, invSize.y)).r -
                                luma0.sample(s, q - float2(0.0f, invSize.y)).r);

            float2 qw = q + flow * invSize;
            float i1 = luma1.sample(s, qw).r;
            float ix1 = 0.5f * (luma1.sample(s, qw + float2(invSize.x, 0.0f)).r -
                                luma1.sample(s, qw - float2(invSize.x, 0.0f)).r);
            float iy1 = 0.5f * (luma1.sample(s, qw + float2(0.0f, invSize.y)).r -
                                luma1.sample(s, qw - float2(0.0f, invSize.y)).r);

            float ix = 0.5f * (ix0 + ix1);
            float iy = 0.5f * (iy0 + iy1);
            float it = i1 - i0;

            a11 += w * ix * ix;
            a12 += w * ix * iy;
            a22 += w * iy * iy;
            b1  += w * ix * it;
            b2  += w * iy * it;
        }
    }

    float det = a11 * a22 - a12 * a12;
    if (det > 1e-6f) {
        float invDet = 1.0f / det;
        float2 delta = float2(
            -(a22 * b1 - a12 * b2) * invDet,
            -(-a12 * b1 + a11 * b2) * invDet
        );
        float dLen = length(delta);
        if (dLen > 2.5f) {
            delta *= (2.5f / dLen);
        }
        flow += delta;
    }

    float fLen = length(flow);
    if (fLen > p.maxDisp) {
        flow *= (p.maxDisp / fLen);
    }

    outFlow.write(float4(flow.x, flow.y, 0.0f, 0.0f), gid);
}

// 4. Edge-preserving bilateral flow smoothing (keeps motion edges crisp)
kernel void of_flow_smooth(
    texture2d<float, access::sample> inFlow [[texture(0)]],
    texture2d<float, access::sample> guideLuma [[texture(1)]],
    texture2d<float, access::write> outFlow [[texture(2)]],
    constant AMOFSmoothParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = 1.0f / float2(float(p.width), float(p.height));
    float2 uv = (float2(gid) + 0.5f) * invSize;

    float centerY = guideLuma.sample(s, uv).r;
    float invSig2 = 1.0f / max(p.sigmaLuma * p.sigmaLuma, 1e-4f);

    float2 sumF = float2(0.0f);
    float sumW = 0.0f;

    for (int dy = -2; dy <= 2; ++dy) {
        for (int dx = -2; dx <= 2; ++dx) {
            float2 q = uv + float2(float(dx), float(dy)) * invSize;
            float y = guideLuma.sample(s, q).r;
            float dyVal = y - centerY;
            float wSpatial = exp(-float(dx * dx + dy * dy) * 0.22f);
            float wRange = exp(-(dyVal * dyVal) * invSig2);
            float w = wSpatial * wRange;
            sumF += inFlow.sample(s, q).rg * w;
            sumW += w;
        }
    }

    float2 res = (sumW > 1e-5f) ? (sumF / sumW) : inFlow.sample(s, uv).rg;
    outFlow.write(float4(res.x, res.y, 0.0f, 0.0f), gid);
}

// 5. Low accuracy: fast motion-compensated forward-flow warp & blend
kernel void of_interpolate_low(
    texture2d<float, access::sample> frame0 [[texture(0)]],
    texture2d<float, access::sample> frame1 [[texture(1)]],
    texture2d<float, access::sample> flow01 [[texture(2)]],
    texture2d<float, access::write> outFrame [[texture(3)]],
    constant AMOFInterpParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = 1.0f / float2(float(p.width), float(p.height));
    float2 uv = (float2(gid) + 0.5f) * invSize;

    float2 f01 = flow01.sample(s, uv).rg * float2(p.flowScaleX, p.flowScaleY);
    float2 uv0 = uv - p.alpha * f01 * invSize;
    float2 uv1 = uv + (1.0f - p.alpha) * f01 * invSize;

    float4 c0 = frame0.sample(s, uv0);
    float4 c1 = frame1.sample(s, uv1);
    float4 blended = mix(c0, c1, p.alpha);
    outFrame.write(blended, gid);
}

// 6. Medium & High accuracy: bidirectional occlusion-aware motion-compensated interpolation
kernel void of_interpolate_bidir(
    texture2d<float, access::sample> frame0 [[texture(0)]],
    texture2d<float, access::sample> frame1 [[texture(1)]],
    texture2d<float, access::sample> flow01 [[texture(2)]],
    texture2d<float, access::sample> flow10 [[texture(3)]],
    texture2d<float, access::write> outFrame [[texture(4)]],
    constant AMOFInterpParams &p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = 1.0f / float2(float(p.width), float(p.height));
    float2 uv = (float2(gid) + 0.5f) * invSize;
    float2 fScale = float2(p.flowScaleX, p.flowScaleY);

    float2 f01 = flow01.sample(s, uv).rg * fScale;
    float2 f10 = flow10.sample(s, uv).rg * fScale;

    // Symmetric mid-point flow estimate
    float2 v01 = 0.5f * (f01 - f10);
    float2 uv0 = uv - p.alpha * v01 * invSize;
    float2 uv1 = uv + (1.0f - p.alpha) * v01 * invSize;

    // Forward-backward consistency for occlusion detection
    float2 f10AtFwd = flow10.sample(s, uv + f01 * invSize).rg * fScale;
    float2 f01AtBwd = flow01.sample(s, uv + f10 * invSize).rg * fScale;
    float err0 = length(f01 + f10AtFwd);
    float err1 = length(f10 + f01AtBwd);

    float occ0 = exp(-err0 / max(p.fbThreshold, 0.5f));
    float occ1 = exp(-err1 / max(p.fbThreshold, 0.5f));

    float4 c0 = frame0.sample(s, uv0);
    float4 c1 = frame1.sample(s, uv1);

    // Anti-ghosting photometric consistency fallback
    float photoDiff = length(c0.rgb - c1.rgb);
    float conf = exp(-photoDiff * p.photoWeight);

    float w0 = (1.0f - p.alpha) * (0.25f + 0.75f * occ0);
    float w1 = p.alpha * (0.25f + 0.75f * occ1);
    float wSum = max(w0 + w1, 1e-5f);
    float4 motionBlended = (c0 * w0 + c1 * w1) / wSum;

    // Subtle fallback toward closer original frame if confidence is very low (extreme occlusion/scene cut)
    float4 nearestOrig = (p.alpha < 0.5f) ? frame0.sample(s, uv) : frame1.sample(s, uv);
    float4 finalColor = mix(nearestOrig, motionBlended, clamp(0.35f + 0.65f * conf, 0.0f, 1.0f));
    outFrame.write(finalColor, gid);
}
