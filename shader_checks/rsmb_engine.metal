#include <metal_stdlib>
using namespace metal;

struct RSMBRefineParams {
    uint width;
    uint height;
    uint video360;
    float flowScale;
    float reg;
    float lvlWeight;
    float stepClamp;
    float pad0;
};

struct RSMBSmoothParams {
    uint width;
    uint height;
    uint video360;
    float sigmaColorSq;
};

struct RSMBBlurParams {
    uint width;
    uint height;
    uint video360;
    uint hasPrev;
    uint maxHalfSteps;
    float blurAmount;
    float effBlurScale;
    float maxBlurPx;
    float flowToPxX;
    float flowToPxY;
};

inline float2 rsmb_wrap_uv(float2 uv, uint video360) {
    if (video360 != 0u) {
        uv.x = fract(uv.x);
    } else {
        uv.x = clamp(uv.x, 0.0f, 1.0f);
    }
    uv.y = clamp(uv.y, 0.0f, 1.0f);
    return uv;
}

kernel void rsmb_build_base(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint w = dstTex.get_width();
    uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    dstTex.write(srcTex.sample(sampLin, uv), gid);
}

kernel void rsmb_downsample2x(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write>  dstTex [[texture(1)]],
    constant uint& video360 [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint dw = dstTex.get_width();
    uint dh = dstTex.get_height();
    if (gid.x >= dw || gid.y >= dh) return;
    float2 invSrc = 1.0f / float2(float(srcTex.get_width()), float(srcTex.get_height()));
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 base = (float2(gid) * 2.0f + 0.5f) * invSrc;
    float4 c = 0.25f * (
        srcTex.sample(sampLin, rsmb_wrap_uv(base + float2(0.0f, 0.0f), video360)) +
        srcTex.sample(sampLin, rsmb_wrap_uv(base + float2(invSrc.x, 0.0f), video360)) +
        srcTex.sample(sampLin, rsmb_wrap_uv(base + float2(0.0f, invSrc.y), video360)) +
        srcTex.sample(sampLin, rsmb_wrap_uv(base + float2(invSrc.x, invSrc.y), video360))
    );
    dstTex.write(c, gid);
}

kernel void rsmb_flow_refine(
    texture2d<float, access::sample> prevTex [[texture(0)]],
    texture2d<float, access::sample> currTex [[texture(1)]],
    texture2d<float, access::sample> inFlow  [[texture(2)]],
    texture2d<float, access::write>  outFlow [[texture(3)]],
    constant RSMBRefineParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSz = 1.0f / float2(float(p.width), float(p.height));
    float2 uv0 = (float2(gid) + 0.5f) * invSz;

    float2 u0 = float2(0.0f);
    if (p.flowScale > 0.0f) {
        u0 = inFlow.sample(sampLin, rsmb_wrap_uv(uv0, p.video360)).xy * p.flowScale;
    }

    float3 cCenter = currTex.sample(sampLin, uv0).rgb;
    float gxx = 0.0f, gxy = 0.0f, gyy = 0.0f;
    float bx = 0.0f, by = 0.0f;
    float errSum = 0.0f;
    float wSum = 0.0f;

    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            float2 qUV = rsmb_wrap_uv(uv0 + float2(float(dx), float(dy)) * invSz, p.video360);
            float3 cQ = currTex.sample(sampLin, qUV).rgb;
            float3 dc = cQ - cCenter;
            float w = exp(-dot(dc, dc) * 12.0f);

            float3 cR = currTex.sample(sampLin, rsmb_wrap_uv(qUV + float2(invSz.x, 0.0f), p.video360)).rgb;
            float3 cL = currTex.sample(sampLin, rsmb_wrap_uv(qUV - float2(invSz.x, 0.0f), p.video360)).rgb;
            float3 cD = currTex.sample(sampLin, rsmb_wrap_uv(qUV + float2(0.0f, invSz.y), p.video360)).rgb;
            float3 cU = currTex.sample(sampLin, rsmb_wrap_uv(qUV - float2(0.0f, invSz.y), p.video360)).rgb;

            float3 Ix = 0.5f * (cR - cL);
            float3 Iy = 0.5f * (cD - cU);

            float2 warpUV = rsmb_wrap_uv(qUV - u0 * invSz, p.video360);
            float3 pWarp = prevTex.sample(sampLin, warpUV).rgb;
            float3 It = pWarp - cQ;

            gxx += w * dot(Ix, Ix);
            gxy += w * dot(Ix, Iy);
            gyy += w * dot(Iy, Iy);
            bx  += w * dot(Ix, It);
            by  += w * dot(Iy, It);
            errSum += w * (fabs(It.r) + fabs(It.g) + fabs(It.b)) * 0.3333333f;
            wSum += w;
        }
    }

    float reg = p.reg * max(wSum, 1.0f);
    float a = gxx + reg;
    float b = gxy;
    float d = gyy + reg;
    float det = a * d - b * b;

    float2 dv = float2(0.0f);
    if (det > 1e-7f) {
        float invDet = 1.0f / det;
        dv.x = ( d * bx - b * by) * invDet;
        dv.y = (-b * bx + a * by) * invDet;
    }

    float meanErr = errSum / max(wSum, 1e-5f);
    float occDamp = clamp(1.0f - (meanErr - 0.35f) * 2.0f, 0.0f, 1.0f);
    dv *= occDamp * p.lvlWeight;

    float dvLen = length(dv);
    if (dvLen > p.stepClamp) {
        dv *= (p.stepClamp / dvLen);
    }

    float2 uNew = clamp(u0 + dv, float2(-64.0f), float2(64.0f));
    outFlow.write(float4(uNew, 0.0f, 1.0f), gid);
}

kernel void rsmb_flow_smooth(
    texture2d<float, access::sample> currTex [[texture(0)]],
    texture2d<float, access::sample> inFlow  [[texture(1)]],
    texture2d<float, access::write>  outFlow [[texture(2)]],
    constant RSMBSmoothParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    constexpr sampler sampLin(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSz = 1.0f / float2(float(p.width), float(p.height));
    float2 uv0 = (float2(gid) + 0.5f) * invSz;

    float3 c0 = currTex.sample(sampLin, uv0).rgb;
    float2 acc = float2(0.0f);
    float wSum = 0.0f;

    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            float2 qUV = rsmb_wrap_uv(uv0 + float2(float(dx), float(dy)) * invSz, p.video360);
            float3 dc = currTex.sample(sampLin, qUV).rgb - c0;
            float spW = (dx == 0 && dy == 0) ? 1.0f : ((dx == 0 || dy == 0) ? 0.75f : 0.5f);
            float w = spW * exp(-dot(dc, dc) / max(p.sigmaColorSq, 1e-5f));
            acc += inFlow.sample(sampLin, qUV).xy * w;
            wSum += w;
        }
    }
    outFlow.write(float4(acc / max(wSum, 1e-5f), 0.0f, 1.0f), gid);
}

struct RSMBVertOut {
    float4 pos [[position]];
};

vertex RSMBVertOut rsmb_blur_vert(uint vid [[vertex_id]]) {
    float2 pos[3] = {
        float2(-1.0f,  1.0f),
        float2( 3.0f,  1.0f),
        float2(-1.0f, -3.0f)
    };
    RSMBVertOut out;
    out.pos = float4(pos[vid], 0.0f, 1.0f);
    return out;
}

fragment float4 rsmb_blur_frag(
    RSMBVertOut in [[stage_in]],
    texture2d<float, access::sample> srcTex  [[texture(0)]],
    texture2d<float, access::sample> flowTex [[texture(1)]],
    constant RSMBBlurParams& p [[buffer(0)]])
{
    constexpr sampler sampEdge(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invRes = 1.0f / float2(float(p.width), float(p.height));
    float2 uv = in.pos.xy * invRes;
    float4 orig = srcTex.sample(sampEdge, uv);

    if (p.hasPrev == 0u || fabs(p.blurAmount) < 1e-4f) {
        return orig;
    }

    float2 flowVec = flowTex.sample(sampEdge, uv).xy;
    float2 flowPx = flowVec * float2(p.flowToPxX, p.flowToPxY);
    float2 halfVec = flowPx * (0.5f * p.effBlurScale);

    float lenSq = dot(halfVec, halfVec);
    if (lenSq < 1e-6f) {
        return orig;
    }

    float lenPx = sqrt(lenSq);
    if (lenPx > p.maxBlurPx) {
        halfVec *= (p.maxBlurPx / lenPx);
        lenPx = p.maxBlurPx;
    }

    int halfSteps = clamp(int(lenPx + 1.0f), 2, int(p.maxHalfSteps));
    float2 stepUV = (halfVec / float(halfSteps - 1)) * invRes;

    float4 accum = float4(0.0f);
    int validCount = 0;

    float2 fUV = uv;
    for (int i = 0; i < halfSteps; ++i) {
        if (p.video360 != 0u) {
            float2 wUV = float2(fract(fUV.x), clamp(fUV.y, 0.0f, 1.0f));
            accum += srcTex.sample(sampEdge, wUV);
            validCount++;
        } else if (fUV.x >= 0.0f && fUV.x <= 1.0f && fUV.y >= 0.0f && fUV.y <= 1.0f) {
            accum += srcTex.sample(sampEdge, fUV);
            validCount++;
        }
        fUV += stepUV;
    }

    float2 bUV = uv - stepUV;
    for (int i = 1; i < halfSteps; ++i) {
        if (p.video360 != 0u) {
            float2 wUV = float2(fract(bUV.x), clamp(bUV.y, 0.0f, 1.0f));
            accum += srcTex.sample(sampEdge, wUV);
            validCount++;
        } else if (bUV.x >= 0.0f && bUV.x <= 1.0f && bUV.y >= 0.0f && bUV.y <= 1.0f) {
            accum += srcTex.sample(sampEdge, bUV);
            validCount++;
        }
        bUV -= stepUV;
    }

    float4 blurred = accum / float(max(validCount, 1));
    if (p.blurAmount < 0.0f) {
        float4 res = orig + (blurred - orig) * p.blurAmount;
        if (res.a <= 0.0f) return float4(0.0f);
        if (res.a > 1.0f) {
            res.rgb /= res.a;
            res.a = 1.0f;
        }
        res.rgb = max(res.rgb, float3(0.0f));
        return res;
    }
    return blurred;
}
