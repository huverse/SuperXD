"""夜间扫码离线评测（11-29，lib/page/qr_exposure.dart 与 qr_camera.dart 的取舍依据）：按手机相机的成像过程合成夜里的取景帧，
用 zxing-cpp（App 里同一个识别引擎）解，比较不同曝光策略下每一帧认出的比例，并看「环境暗不暗」该用什么判断。

用法（不进 CI，只在本机跑；随机种子固定，结果可复现）：
  python3 -m venv /tmp/qr-sim && /tmp/qr-sim/bin/pip install zxing-cpp numpy scipy pillow
  /tmp/qr-sim/bin/python tool/qr_night_sim.py              # 全部场景，每种 200 帧
  /tmp/qr-sim/bin/python tool/qr_night_sim.py screen 50    # 只跑一种、帧数少一点
  /tmp/qr-sim/bin/python tool/qr_night_sim.py dark 300     # 暗处贴纸：画面亮度、照度与开不开灯的关系

成像模型（线性光，辐亮度以「办公室灯光下的白纸 = 1」为单位）：
- 场景：夜里发亮的设备屏或手机屏上的码（带 LCD 像素格）、暗处的贴纸码（5–20 勒克斯）、手电筒照着的亮面贴纸（中间一块反光）。
- 自动曝光：把测光区（整帧中心加权，或取景框中间）的平均拉到 18% 满量程；先加长曝光到 1/15 秒，不够再加增益，增益最多 16 倍。
  曝光补偿 EV 把目标乘 2^EV。
- 手抖拖影（长度 = 手抖速度 × 曝光时间）、对焦误差（高斯模糊）、镜头眩光、散粒与读出噪声、过满电荷溢到旁边、ISP 降噪与伽马。
"""
import math
import sys
from concurrent.futures import ProcessPoolExecutor

import numpy as np
import zxingcpp
from PIL import Image
from scipy import ndimage

W, H = 1920, 1080  # 安卓 1080p 取景，传感器横放
G_MAX = 16.0
FULL_WELL = 6000.0
READ_NOISE = 3.0
TARGET = 0.18
K = 1.2  # 白纸（=1）用 1/30 秒、增益 1 拍到满量程的 0.6；曝光时间以 1/15 秒为 1
CODES = ['https://zhuli.whxinna.com/#86203911', 'https://h5.apwork.cn/scan?deviceId=AB12CD34EF56&type=washer&v=2&org=1088']
FOCUS = 0.55  # 取景框边长占画面短边的比例


def modules(text):
    image = np.array(zxingcpp.create_barcode(text, zxingcpp.BarcodeFormat.QRCode, ec_level='M').to_image(scale=1, add_quiet_zones=False))
    return (image < 128).astype(np.float32)


def place(pattern, module_px, center, rotation):
    count = pattern.shape[0] + 8
    padded = np.zeros((count, count), np.float32)
    padded[4:-4, 4:-4] = pattern
    side = int(round(count * module_px))
    big = np.array(Image.fromarray((padded * 255).astype(np.uint8)).resize((side, side), Image.NEAREST), np.float32) / 255
    area = ndimage.rotate(np.ones_like(big), rotation, reshape=True, order=1)
    big = ndimage.rotate(big, rotation, reshape=True, order=1)
    black, code = np.zeros((H, W), np.float32), np.zeros((H, W), np.float32)
    top, left = int(center[1] - big.shape[0] / 2), int(center[0] - big.shape[1] / 2)
    black[top:top + big.shape[0], left:left + big.shape[1]] = big
    code[top:top + big.shape[0], left:left + big.shape[1]] = area
    return black, code


def motion_kernel(length, angle):
    size = max(3, int(math.ceil(length)) | 1)
    kernel = np.zeros((size, size), np.float32)
    middle = size // 2
    for step in np.linspace(-length / 2, length / 2, int(length * 4) + 1):
        kernel[int(round(middle + step * math.sin(angle))) % size, int(round(middle + step * math.cos(angle))) % size] += 1
    return kernel / kernel.sum()


def scene(kind, rng):
    module_px = rng.uniform(4.5, 11)  # 离码 15–40 厘米；设备上的小屏幕码偏小
    center = (W / 2 + rng.uniform(-120, 120), H / 2 + rng.uniform(-80, 80))
    black, code = place(modules(CODES[int(rng.integers(len(CODES)))]), module_px, center, rng.uniform(-12, 12))
    yy, xx = np.mgrid[0:H, 0:W]
    if kind == 'screen':  # 屏幕 200–400 尼特，约办公室白纸的 2–4 倍；夜里的房间 2–12 勒克斯
        white = rng.uniform(2, 4)
        dark = white / rng.uniform(150, 600)
        background = rng.uniform(0.005, 0.03) * (1 + 0.5 * np.sin(xx / 300.0))
        pad = rng.uniform(1.15, 1.6)
        screen = ((np.abs(xx - center[0]) < pad * code.sum(axis=0).max() / 2) & (np.abs(yy - center[1]) < pad * code.sum(axis=1).max() / 2)).astype(np.float32)
        period = rng.uniform(2.2, 3.5)
        grid = 1 - 0.25 * ((np.sin(xx * 2 * math.pi / period) > 0.6) | (np.sin(yy * 2 * math.pi / period) > 0.6))
        radiance = background * (1 - screen) + screen * grid * (white * (1 - black) + dark * black)
    elif kind in ('sticker', 'dark'):  # 夜里走廊 3–20 勒克斯，约办公室的 1/130–1/20
        white = rng.uniform(0.008, 0.05)
        background = white * rng.uniform(0.3, 0.8) * np.ones((H, W), np.float32)
        radiance = (background * (1 - code) + code * white * (1 - 0.94 * black)) * (1 + 0.3 * np.sin((xx + yy) / 500.0))
        if rng.uniform() < 0.3:  # 画面角落有一盏灯
            radiance += 20 * np.exp(-(((xx - rng.uniform(0, W)) ** 2 + (yy - rng.uniform(0, 200)) ** 2) / (2 * 25.0 ** 2)))
    else:  # glossy_torch：手电筒照着亮面贴纸，中间一块反光
        white = rng.uniform(0.2, 0.5)
        background = white * rng.uniform(0.05, 0.2) * np.exp(-(((xx - center[0]) ** 2 + (yy - center[1]) ** 2) / (2 * 700.0 ** 2)))
        radiance = background * (1 - code) + code * white * (1 - 0.94 * black)
        hx, hy = center[0] + rng.uniform(-90, 90), center[1] + rng.uniform(-90, 90)
        radiance += white * rng.uniform(8, 30) * np.exp(-(((xx - hx) ** 2 + (yy - hy) ** 2) / (2 * rng.uniform(25, 60) ** 2)))
    side = int(min(W, H) * FOCUS)
    roi = (slice(H // 2 - side // 2, H // 2 + side // 2), slice(W // 2 - side // 2, W // 2 + side // 2))
    return radiance.astype(np.float32), roi


def torch_light(radiance, seed):
    # 手电筒照亮 15–40 厘米外的哑光贴纸，约室内灯光的 0.2–0.6，越往外越暗；被照亮的量按反射率（相对这一帧最亮的那点估）
    yy, xx = np.mgrid[0:H, 0:W]
    reflectance = np.clip(radiance / np.percentile(radiance, 99.5), 0.03, 1.0)
    return radiance + np.random.default_rng(seed + 7).uniform(0.2, 0.6) * np.exp(-(((xx - W / 2) ** 2 + (yy - H / 2) ** 2) / (2 * 600.0 ** 2))) * reflectance


def expose(radiance, roi, metering, ev):
    if metering == 'frame':
        yy, xx = np.mgrid[0:H, 0:W]
        weight = np.exp(-((xx - W / 2) ** 2 / (2 * (W * 0.35) ** 2) + (yy - H / 2) ** 2 / (2 * (H * 0.35) ** 2)))
        mean = float((radiance * weight).sum() / weight.sum())
    else:
        mean = float(radiance[roi].mean())
    needed = TARGET / (mean * K) * 2 ** ev
    time = min(1.0, needed)
    return time, min(G_MAX, max(1.0, needed / time))


def capture(radiance, time, gain, rng, shake, defocus):
    signal = radiance * time * gain * K
    if shake * time > 1:
        signal = ndimage.convolve(signal, motion_kernel(shake * time, rng.uniform(0, math.pi)), mode='nearest')
    signal = ndimage.gaussian_filter(signal, defocus)
    signal = signal + 0.02 * ndimage.gaussian_filter(signal, 40)
    electrons = np.clip(signal, 0, 3) * FULL_WELL / gain
    value = (rng.poisson(electrons).astype(np.float32) + rng.normal(0, READ_NOISE, electrons.shape).astype(np.float32)) * gain / FULL_WELL
    value = np.clip(value + 0.5 * ndimage.gaussian_filter(np.clip(signal - 1, 0, None), 4), 0, 1)
    value = ndimage.gaussian_filter(value, 0.3 + 0.05 * gain)
    return (np.clip(value, 0, 1) ** (1 / 2.2) * 255 + 0.5).astype(np.uint8)


def decode(frame):
    found = zxingcpp.read_barcodes(frame, formats=zxingcpp.BarcodeFormat.QRCode, try_rotate=True, try_downscale=True, try_invert=False)
    return any(barcode.valid for barcode in found)


# 每种场景比较的策略：测光（整帧中心加权 / 框中间）、曝光补偿、开不开手电筒
STRATEGIES = {
    'screen': [('frame', 0), ('frame', -1), ('frame', -2), ('frame', -3), ('center', 0), ('center', -1)],
    'sticker': [('frame', 0), ('frame', 1), ('center', 0), ('frame', 0, 'torch'), ('frame', -1, 'torch')],
    'glossy_torch': [('frame', 0), ('frame', -1), ('frame', -2), ('center', -1)],
}


def trial(args):
    kind, seed = args
    rng = np.random.default_rng(seed)
    radiance, roi = scene(kind, rng)
    shake, defocus = rng.uniform(2, 14), rng.uniform(0.8, 2.6)  # 1/15 秒里手抖 2–14 像素（每秒 1–8 度）；对焦误差
    noise = int(rng.integers(1 << 30))
    if kind == 'dark':
        time, gain = expose(radiance, roi, 'frame', 0)
        frame = capture(radiance, time, gain, np.random.default_rng(noise), shake, defocus)
        lit = torch_light(radiance, noise)
        torch_time, torch_gain = expose(lit, roi, 'frame', 0)
        torch_frame = capture(lit, torch_time, torch_gain, np.random.default_rng(noise), shake, defocus)
        return float(frame[::16, ::16].mean()), gain, decode(frame), decode(torch_frame)
    results = {}
    for metering, ev, *torch in STRATEGIES[kind]:
        light = torch_light(radiance, noise) if torch else radiance
        time, gain = expose(light, roi, metering, ev)
        frame = capture(light, time, gain, np.random.default_rng(noise), shake, defocus)
        results[f'{metering} EV{ev:+d}' + (' 开手电筒' if torch else '')] = (decode(frame), float((frame[roi] >= 250).mean()), time, gain)
    return results


def main():
    kinds = sys.argv[1].split(',') if len(sys.argv) > 1 else list(STRATEGIES)
    count = int(sys.argv[2]) if len(sys.argv) > 2 else 200
    for kind in kinds:
        with ProcessPoolExecutor() as pool:
            rows = list(pool.map(trial, [(kind, 1000 + index) for index in range(count)]))
        if kind == 'dark':
            mean, gain, plain, torch = np.array(rows, dtype=float).T
            print(f'== 暗处贴纸（{count} 帧）：整帧平均亮度低于 60 的 {int((mean < 60).sum())} 帧；不开灯认出 {plain.mean() * 100:.1f}%，开灯 {torch.mean() * 100:.1f}%，平均增益 {gain.mean():.1f}')
            continue
        print(f'== {kind}（{count} 帧；同一帧里场景、手抖与噪声相同，只换策略）')
        for key in rows[0]:
            decoded, clipped, time, gain = np.array([row[key] for row in rows], dtype=float).T
            print(f'  {key:<20} 认出 {decoded.mean() * 100:5.1f}%   框内过曝 {clipped.mean() * 100:5.1f}%   曝光 {time.mean():4.2f}×1/15 秒   增益 {gain.mean():4.1f}')


if __name__ == '__main__':
    main()
