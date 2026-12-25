"""Pack DeepFilterNet3's weights for android/app/src/main/cpp/denoiser.cpp.

Run from the repository root with the web app's Python environment:
    .venv/bin/python apps/mobile/tool/export_noise_model.py

Writes little-endian 16-bit floats in the order the C++ code reads them.
Dense weights are stored [input][output]; batch norm is folded into a scale and
an offset per channel.
"""
from pathlib import Path

import numpy as np
import torch
from df.enhance import init_df

OUT = Path(__file__).parent.parent / "android/app/src/main/assets/deepfilternet3.bin"
model, _, _ = init_df(log_level="ERROR", log_file=None)
state = {k: v.detach().cpu().double() for k, v in model.state_dict().items()}
parts, used = [], set()


def get(name):
    used.add(name)
    return state[name]


def put(tensor):
    parts.append(tensor.contiguous().numpy().astype("<f2").ravel())


def norm(name):
    scale = get(f"{name}.weight") / torch.sqrt(get(f"{name}.running_var") + 1e-5)
    put(scale)
    put(get(f"{name}.bias") - get(f"{name}.running_mean") * scale)


def depthwise(name, at=0):
    """Kernel [channel][..time, frequency], then 1x1, then norm."""
    put(get(f"{name}.{at}.weight").flatten(1).T)  # [tap][channel]
    put(get(f"{name}.{at + 1}.weight")[:, :, 0, 0].T)
    norm(f"{name}.{at + 2}")


def path(name):
    put(get(f"{name}.0.weight").flatten())
    norm(f"{name}.1")


def grouped(name):
    put(get(f"{name}.weight"))  # Already [group][input][output].


def gru(name, layers):
    for i in range(layers):
        put(get(f"{name}.weight_ih_l{i}").T)
        put(get(f"{name}.weight_hh_l{i}").T)
        put(get(f"{name}.bias_ih_l{i}"))
        put(get(f"{name}.bias_hh_l{i}"))


put(get("enc.erb_conv0.1.weight").flatten(1).T)
norm("enc.erb_conv0.2")
for n in (1, 2, 3):
    depthwise(f"enc.erb_conv{n}")
depthwise("enc.df_conv0", at=1)
depthwise("enc.df_conv1")
grouped("enc.df_fc_emb.0")
grouped("enc.emb_gru.linear_in.0")
gru("enc.emb_gru.gru", 1)
grouped("enc.emb_gru.linear_out.0")
grouped("erb_dec.emb_gru.linear_in.0")
gru("erb_dec.emb_gru.gru", 2)
grouped("erb_dec.emb_gru.linear_out.0")
for n in (3, 2, 1):
    path(f"erb_dec.conv{n}p")
    depthwise(f"erb_dec.convt{n}")
path("erb_dec.conv0p")
put(get("erb_dec.conv0_out.0.weight")[0, :, 0, :].T)
norm("erb_dec.conv0_out.1")
put(get("df_dec.df_convp.1.weight")[:, :, :, 0])
put(get("df_dec.df_convp.2.weight")[:, :, 0, 0].T)
norm("df_dec.df_convp.3")
grouped("df_dec.df_gru.linear_in.0")
gru("df_dec.df_gru.gru", 2)
grouped("df_dec.df_skip")
grouped("df_dec.df_out.0")

unused = {k for k in state if k not in used and "num_batches" not in k}
# The noise-level estimate and the filter banks aren't needed.
assert unused == {
    "erb_fb", "mask.erb_inv_fb", "enc.lsnr_fc.0.weight", "enc.lsnr_fc.0.bias",
    "df_dec.df_fc_a.0.weight", "df_dec.df_fc_a.0.bias",
}, unused
data = np.concatenate(parts)
assert np.isfinite(data).all()
OUT.parent.mkdir(parents=True, exist_ok=True)
OUT.write_bytes(data.tobytes())
print(f"{OUT}: {len(data)} weights, {OUT.stat().st_size} bytes")
