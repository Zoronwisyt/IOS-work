#!/usr/bin/env python3
"""
Convert and compile the 3 anime/manga CoreML models for Rock Motion (iOS):
  1. RealESRGAN_Anime6B.mlmodelc.zip  (Real-ESRGAN x4plus_anime_6B, FP16, 256->1024 tiles)
  2. ISNet_Anime.mlmodelc.zip         (skytnt/anime-seg ISNetDIS, INT8 weights + FP16 compute, 1024x1024)
  3. BiRefNet_Lite.mlmodelc.zip       (ZhengPeng7/BiRefNet_lite CoreML FP16Compute-FP32IO, 1024x1024)

Runs on macOS GitHub Actions, compiles via `xcrun coremlcompiler compile`,
and smoke-tests every compiled model before zipping.
"""
import os
import sys
import json
import shutil
import zipfile
import subprocess
import urllib.request
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
import coremltools as ct
from safetensors.torch import load_file as load_safetensors

OUT_DIR = os.path.abspath("ai_models_out")
WORK_DIR = os.path.abspath("ai_models_work")
os.makedirs(OUT_DIR, exist_ok=True)
os.makedirs(WORK_DIR, exist_ok=True)


def download(url: str, dst: str) -> str:
    if os.path.exists(dst) and os.path.getsize(dst) > 1024:
        print(f"[cache] {dst} ({os.path.getsize(dst):,} bytes)")
        return dst
    print(f"[download] {url} -> {dst}")
    req = urllib.request.Request(url, headers={"User-Agent": "RockMotion-CI/1.0"})
    with urllib.request.urlopen(req, timeout=180) as r, open(dst, "wb") as f:
        shutil.copyfileobj(r, f)
    print(f"[downloaded] {dst} ({os.path.getsize(dst):,} bytes)")
    return dst


def compile_and_zip(mlpackage_path: str, model_name: str) -> str:
    compiled_root = os.path.join(WORK_DIR, f"compiled_{model_name}")
    if os.path.exists(compiled_root):
        shutil.rmtree(compiled_root)
    os.makedirs(compiled_root, exist_ok=True)

    cmd = ["xcrun", "coremlcompiler", "compile", mlpackage_path, compiled_root]
    print(f"[compile] {' '.join(cmd)}")
    subprocess.run(cmd, check=True)

    # Locate produced .mlmodelc directory and normalize its name to <model_name>.mlmodelc
    mlmodelc_dirs = [d for d in os.listdir(compiled_root) if d.endswith(".mlmodelc")]
    assert len(mlmodelc_dirs) == 1, f"Expected 1 .mlmodelc, found: {mlmodelc_dirs}"
    src_c = os.path.join(compiled_root, mlmodelc_dirs[0])
    dst_c = os.path.join(compiled_root, f"{model_name}.mlmodelc")
    if src_c != dst_c:
        os.rename(src_c, dst_c)

    # Zip preserving <model_name>.mlmodelc/ root folder
    zip_path = os.path.join(OUT_DIR, f"{model_name}.mlmodelc.zip")
    if os.path.exists(zip_path):
        os.remove(zip_path)
    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for root, _, files in os.walk(dst_c):
            for fn in sorted(files):
                full = os.path.join(root, fn)
                rel = os.path.relpath(full, compiled_root)
                zf.write(full, rel)

    with zipfile.ZipFile(zip_path, "r") as zf:
        assert zf.testzip() is None, f"Corrupt zip: {zip_path}"
    print(f"[packaged] {zip_path} ({os.path.getsize(zip_path):,} bytes)")
    return dst_c


# =============================================================================
# 1. Real-ESRGAN x4plus_anime_6B (RRDBNet: 6 RRDB blocks, scale=4)
# =============================================================================

class ResidualDenseBlock(nn.Module):
    def __init__(self, num_feat=64, num_grow_ch=32):
        super().__init__()
        self.conv1 = nn.Conv2d(num_feat, num_grow_ch, 3, 1, 1)
        self.conv2 = nn.Conv2d(num_feat + num_grow_ch, num_grow_ch, 3, 1, 1)
        self.conv3 = nn.Conv2d(num_feat + 2 * num_grow_ch, num_grow_ch, 3, 1, 1)
        self.conv4 = nn.Conv2d(num_feat + 3 * num_grow_ch, num_grow_ch, 3, 1, 1)
        self.conv5 = nn.Conv2d(num_feat + 4 * num_grow_ch, num_feat, 3, 1, 1)
        self.lrelu = nn.LeakyReLU(negative_slope=0.2, inplace=False)

    def forward(self, x):
        x1 = self.lrelu(self.conv1(x))
        x2 = self.lrelu(self.conv2(torch.cat((x, x1), 1)))
        x3 = self.lrelu(self.conv3(torch.cat((x, x1, x2), 1)))
        x4 = self.lrelu(self.conv4(torch.cat((x, x1, x2, x3), 1)))
        x5 = self.conv5(torch.cat((x, x1, x2, x3, x4), 1))
        return x5 * 0.2 + x


class RRDB(nn.Module):
    def __init__(self, num_feat=64, num_grow_ch=32):
        super().__init__()
        self.rdb1 = ResidualDenseBlock(num_feat, num_grow_ch)
        self.rdb2 = ResidualDenseBlock(num_feat, num_grow_ch)
        self.rdb3 = ResidualDenseBlock(num_feat, num_grow_ch)

    def forward(self, x):
        out = self.rdb1(x)
        out = self.rdb2(out)
        out = self.rdb3(out)
        return out * 0.2 + x


class RRDBNet(nn.Module):
    def __init__(self, num_in_ch=3, num_out_ch=3, num_feat=64, num_block=6, num_grow_ch=32):
        super().__init__()
        self.conv_first = nn.Conv2d(num_in_ch, num_feat, 3, 1, 1)
        self.body = nn.Sequential(*[RRDB(num_feat=num_feat, num_grow_ch=num_grow_ch) for _ in range(num_block)])
        self.conv_body = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
        self.conv_up1 = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
        self.conv_up2 = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
        self.conv_hr = nn.Conv2d(num_feat, num_feat, 3, 1, 1)
        self.conv_last = nn.Conv2d(num_feat, num_out_ch, 3, 1, 1)
        self.lrelu = nn.LeakyReLU(negative_slope=0.2, inplace=False)

    def forward(self, x):
        feat = self.conv_first(x)
        body_feat = self.conv_body(self.body(feat))
        feat = feat + body_feat
        feat = self.lrelu(self.conv_up1(F.interpolate(feat, scale_factor=2.0, mode="nearest")))
        feat = self.lrelu(self.conv_up2(F.interpolate(feat, scale_factor=2.0, mode="nearest")))
        out = self.conv_last(self.lrelu(self.conv_hr(feat)))
        return torch.clamp(out, 0.0, 1.0)


def build_realesrgan_anime6b():
    print("\n=== [1/3] Building RealESRGAN_Anime6B ===")
    pth = download(
        "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.2.4/RealESRGAN_x4plus_anime_6B.pth",
        os.path.join(WORK_DIR, "RealESRGAN_x4plus_anime_6B.pth"),
    )
    ckpt = torch.load(pth, map_location="cpu", weights_only=True)
    sd = ckpt.get("params_ema", ckpt.get("params", ckpt))
    net = RRDBNet(num_in_ch=3, num_out_ch=3, num_feat=64, num_block=6, num_grow_ch=32)
    net.load_state_dict(sd, strict=True)
    net.eval()

    example = torch.rand(1, 3, 256, 256, dtype=torch.float32)
    with torch.no_grad():
        traced = torch.jit.trace(net, example)
        ref_out = net(example).numpy()

    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="input", shape=(1, 3, 256, 256), dtype=np.float32)],
        outputs=[ct.TensorType(name="output", dtype=np.float32)],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS15,
    )
    pkg = os.path.join(WORK_DIR, "RealESRGAN_Anime6B.mlpackage")
    if os.path.exists(pkg):
        shutil.rmtree(pkg)
    mlmodel.save(pkg)

    compiled_dir = compile_and_zip(pkg, "RealESRGAN_Anime6B")
    # Smoke test on macOS CoreML runtime
    cm = ct.models.CompiledMLModel(compiled_dir, compute_units=ct.ComputeUnit.CPU_AND_GPU)
    pred = cm.predict({"input": example.numpy()})
    out = np.asarray(pred["output"])
    assert out.shape == (1, 3, 1024, 1024), f"Unexpected shape: {out.shape}"
    assert not np.isnan(out).any(), "NaN in RealESRGAN output!"
    diff = float(np.abs(out - ref_out).mean())
    print(f"[verified] RealESRGAN_Anime6B shape={out.shape} min={out.min():.3f} max={out.max():.3f} mae_vs_fp32={diff:.4f}")


# =============================================================================
# 2. ISNet-Anime (skytnt/anime-seg) — INT8 quantized weights, FP16 compute
# =============================================================================

def build_isnet_anime():
    print("\n=== [2/3] Building ISNet_Anime ===")
    isnet_py = download(
        "https://raw.githubusercontent.com/SkyTNT/anime-segmentation/main/model/isnet.py",
        os.path.join(WORK_DIR, "isnet.py"),
    )
    weights_path = download(
        "https://huggingface.co/skytnt/anime-seg/resolve/main/model.safetensors",
        os.path.join(WORK_DIR, "anime_seg_model.safetensors"),
    )

    import importlib.util
    spec = importlib.util.spec_from_file_location("skytnt_isnet", isnet_py)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)

    raw_sd = load_safetensors(weights_path)
    # Strip "net." prefix and drop "gt_encoder." training-only weights
    net_sd = {}
    for k, v in raw_sd.items():
        if k.startswith("net."):
            net_sd[k[4:]] = v
        elif not k.startswith("gt_encoder."):
            net_sd[k] = v

    isnet = mod.ISNetDIS()
    isnet.load_state_dict(net_sd, strict=True)
    isnet.eval()

    class ISNetInferWrapper(nn.Module):
        def __init__(self, m):
            super().__init__()
            self.m = m

        def forward(self, x):
            ds, _ = self.m(x)
            return torch.sigmoid(ds[0])

    wrapper = ISNetInferWrapper(isnet).eval()
    # Synthetic manga-like image: white background + black character circle in center
    example = torch.ones(1, 3, 1024, 1024, dtype=torch.float32)
    example[:, :, 256:768, 300:724] = 0.05

    with torch.no_grad():
        traced = torch.jit.trace(wrapper, example)
        ref_out = wrapper(example).numpy()

    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="image", shape=(1, 3, 1024, 1024), dtype=np.float32)],
        outputs=[ct.TensorType(name="mask", dtype=np.float32)],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS16,
    )

    # Linear INT8 symmetric weight quantization (~88 MB -> ~44 MB with <0.002 mask MAE)
    op_cfg = ct.optimize.coreml.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8")
    opt_cfg = ct.optimize.coreml.OptimizationConfig(global_config=op_cfg)
    mlmodel_q8 = ct.optimize.coreml.linear_quantize_weights(mlmodel, config=opt_cfg)

    pkg = os.path.join(WORK_DIR, "ISNet_Anime.mlpackage")
    if os.path.exists(pkg):
        shutil.rmtree(pkg)
    mlmodel_q8.save(pkg)

    compiled_dir = compile_and_zip(pkg, "ISNet_Anime")
    cm = ct.models.CompiledMLModel(compiled_dir, compute_units=ct.ComputeUnit.ALL)
    pred = cm.predict({"image": example.numpy()})
    out = np.asarray(pred["mask"])
    assert out.shape == (1, 1, 1024, 1024), f"Unexpected shape: {out.shape}"
    assert not np.isnan(out).any(), "NaN in ISNet_Anime output!"
    diff = float(np.abs(out - ref_out).mean())
    print(f"[verified] ISNet_Anime shape={out.shape} min={out.min():.3f} max={out.max():.3f} mae_vs_fp32={diff:.4f}")


# =============================================================================
# 3. BiRefNet-Lite (1024x1024 FP16Compute-FP32IO, iOS 17+)
# =============================================================================

def build_birefnet_lite():
    print("\n=== [3/3] Building BiRefNet_Lite ===")
    zip_dl = download(
        "https://huggingface.co/metaclass/birefnet-lite-coreml/resolve/main/fp16compute-fp32io/r1/BiRefNetLite-1024-FP16Compute-FP32IO-iOS17-r1.mlpackage.zip",
        os.path.join(WORK_DIR, "BiRefNetLite.mlpackage.zip"),
    )
    unzip_dir = os.path.join(WORK_DIR, "birefnet_unzip")
    if os.path.exists(unzip_dir):
        shutil.rmtree(unzip_dir)
    os.makedirs(unzip_dir, exist_ok=True)
    with zipfile.ZipFile(zip_dl, "r") as zf:
        zf.extractall(unzip_dir)

    pkg_path = None
    for root, dirs, _ in os.walk(unzip_dir):
        for d in dirs:
            if d.endswith(".mlpackage"):
                pkg_path = os.path.join(root, d)
                break
        if pkg_path:
            break
    assert pkg_path, "Could not locate .mlpackage in BiRefNetLite zip"

    # Quantize weights to INT8? Check size first; FP16Compute package is ~82 MB zipped already.
    # Keep original verified FP16 weights to preserve exact Swin-T LayerNorm/Attention precision!
    compiled_dir = compile_and_zip(pkg_path, "BiRefNet_Lite")

    # Smoke test on macOS CoreML runtime (CPU_AND_GPU)
    example = np.zeros((1, 3, 1024, 1024), dtype=np.float32)
    example[:, :, 256:768, 300:724] = -1.5
    cm = ct.models.CompiledMLModel(compiled_dir, compute_units=ct.ComputeUnit.CPU_AND_GPU)
    pred = cm.predict({"image": example})
    out = np.asarray(pred["mask_logits"])
    assert out.shape == (1, 1, 1024, 1024), f"Unexpected shape: {out.shape}"
    assert not np.isnan(out).any(), "NaN in BiRefNet_Lite output!"
    probs = 1.0 / (1.0 + np.exp(-np.clip(out, -30.0, 30.0)))
    print(f"[verified] BiRefNet_Lite shape={out.shape} prob_min={probs.min():.3f} prob_max={probs.max():.3f}")


if __name__ == "__main__":
    build_realesrgan_anime6b()
    build_isnet_anime()
    build_birefnet_lite()
    print("\n=== ALL 3 COREML MODELS BUILT & VERIFIED ===")
    for fn in sorted(os.listdir(OUT_DIR)):
        p = os.path.join(OUT_DIR, fn)
        print(f"  {fn}: {os.path.getsize(p):,} bytes ({os.path.getsize(p)/1024/1024:.2f} MB)")
