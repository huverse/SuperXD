#version 460 core
// 「初光」限时开屏（lib/page/roman_christmas_splash.dart）：一遍画完宇宙底色、罗曼 M42 底片的曝光显影、衍射星芒、平安夜冬星与三层微雪。
// 所有时间曲线都在 Dart 端算好，以包络值传进来，这里只管空间上的光；uTime 只用于呼吸与飘落。
// 光在线性空间里相加，最后转回 sRGB：没有光时输出精确等于 uBase，首帧与系统启动窗同色。
// 坐标是画布的逻辑像素。不用循环与数组（flutter test 走 SkSL，展开写最稳）。
// uniform 的顺序与 Dart 端 _RomanStagePainter._configure 逐项对应，浮点总数见 romanShaderFloatCount，test/roman_christmas_splash_test.dart 守护。
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;       // 0–1   画布大小
uniform float uRatio;     // 2     设备像素密度
uniform float uTime;      // 3     秒
uniform vec3 uBase;       // 4–6   宇宙底色（sRGB）
uniform vec4 uPlate;      // 7–10  底片矩形：左、上、宽、高（已含推近与漂移）
uniform vec2 uTexel;      // 11–12 底片一个纹素的 uv 大小
uniform float uExposure;  // 13    曝光 0–1，过曝时略大于 1
uniform vec2 uFocus;      // 14–15 焦平面中心
uniform vec2 uIris;       // 16–17 光圈：内切半径、旋转弧度
uniform float uSpikes;    // 18    衍射星芒 0–1
uniform vec3 uStar;       // 19–21 冬星：位置、亮度
uniform float uSnow;      // 22    微雪 0–1
uniform vec3 uHollow;     // 23–25 签名衬底：中心 y、半高、强度
uniform float uDither;    // 26    抖动幅度
uniform sampler2D uNebula;

out vec4 fragColor;

vec3 toLinear(vec3 c) {
  return pow(max(c, vec3(0.0)), vec3(2.2));
}

float hash(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

float noise(vec2 p) {
  vec2 i = floor(p);
  vec2 f = p - i;
  f = f * f * (3.0 - 2.0 * f);
  return mix(
    mix(hash(i), hash(i + vec2(1.0, 0.0)), f.x),
    mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), f.x),
    f.y
  );
}

// 一对衍射芒。衍射图样随波长放大：红光比蓝光伸得远，芒根偏冷、芒梢偏暖，沿芒的明暗节也按波长错开。
vec3 arm(vec2 q, vec2 dir, float len, float width) {
  float along = abs(dot(q, dir));
  float across = abs(q.x * dir.y - q.y * dir.x);
  vec3 lambda = vec3(1.18, 1.0, 0.84);
  vec3 reach = exp(-along / (len * lambda));
  vec3 beads = 1.0 + 0.20 * smoothstep(5.0, 24.0, along) * cos(6.28318 * along / (8.5 * lambda));
  return reach * beads * exp(-across / width);
}

// 罗曼的星芒：六根主芒，之间夹六根短而淡的副芒（NASA 首光影像里最亮的星就是十二根细芒）。
vec3 starburst(vec2 q, float len, float width, vec3 tint) {
  vec3 light = vec3(0.0);
  float limit = len * 4.6;
  float r2 = dot(q, q);
  if (r2 < limit * limit) {
    vec3 major = arm(q, vec2(0.0, 1.0), len, width)
      + arm(q, vec2(0.86603, 0.5), len, width)
      + arm(q, vec2(-0.86603, 0.5), len, width);
    vec3 minor = arm(q, vec2(1.0, 0.0), len * 0.46, width * 0.8)
      + arm(q, vec2(0.5, 0.86603), len * 0.46, width * 0.8)
      + arm(q, vec2(-0.5, 0.86603), len * 0.46, width * 0.8);
    float window = 1.0 - smoothstep(limit * 0.55, limit, sqrt(r2));
    float core = exp(-r2 / (width * width * 7.0));
    float halo = 0.05 * exp(-sqrt(r2) / (len * 0.34));
    light = (tint * (major * 0.34 + minor * 0.12 + halo) + vec3(core)) * window;
  }
  return light;
}

// 一层雪：把平面切成格子，每格最多一片，片子的活动范围留在格内，不用查邻格。返回到片心的距离、半径与两个随机数。
vec4 flake(vec2 p, float cell, float fall, float seed, float rMin, float rMax) {
  vec2 q = vec2(p.x + sin(uTime * 0.31 + seed) * cell * 0.12, p.y - fall) / cell;
  vec2 id = floor(q);
  vec2 f = q - id;
  id += seed * 17.0;
  float h0 = hash(id);
  float h1 = hash(id + 19.7);
  float h2 = hash(id + 41.3);
  float h3 = hash(id + 73.1);
  float radius = mix(rMin, rMax, h2);
  float room = 0.44 - (rMax + 2.0) / cell;
  vec2 center = vec2(0.5) + (vec2(h1, h3) * 2.0 - 1.0) * room;
  center.x += sin(uTime * (0.55 + 0.5 * h2) + 6.28318 * h1) * 0.05;
  return vec4(length(f - center) * cell, radius, h0, h3);
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  float unit = clamp(min(uSize.x, uSize.y) / 411.0, 0.85, 1.7);
  vec3 light = vec3(0.0);

  if (uExposure > 0.0) {
    vec2 uv = (p - uPlate.xy) / uPlate.zw;

    // 光圈：旋开的六边形，越开越圆；边缘羽化随口径变宽，看不出一道圈。
    vec2 o = p - uFocus;
    float ca = cos(uIris.y);
    float sa = sin(uIris.y);
    vec2 h = vec2(o.x * ca + o.y * sa, -o.x * sa + o.y * ca);
    float hex = max(abs(h.x), max(abs(h.x * 0.5 + h.y * 0.86603), abs(h.x * 0.5 - h.y * 0.86603)));
    float aperture = mix(hex, length(o), 0.45);
    float feather = 14.0 + uIris.x * 0.34;
    float open = (1.0 - smoothstep(uIris.x - feather, uIris.x + feather, aperture)) * smoothstep(0.0, 24.0, uIris.x);

    // 底片四边都缓动融进宇宙，任何屏幕比例都没有硬切边；底片以外由尘埃与远星接续。
    float plate = smoothstep(0.0, 0.18, uv.y) * smoothstep(0.0, 0.27, 1.0 - uv.y)
      * smoothstep(0.0, 0.11, uv.x) * smoothstep(0.0, 0.11, 1.0 - uv.x);

    if (plate > 0.0) {
      // 底片在高分屏上要放大一倍多，双线性会发软：拿四邻做一次轻锐化把星点收紧。
      vec3 c = texture(uNebula, uv).rgb;
      vec3 around = texture(uNebula, uv + vec2(uTexel.x, 0.0)).rgb
        + texture(uNebula, uv - vec2(uTexel.x, 0.0)).rgb
        + texture(uNebula, uv + vec2(0.0, uTexel.y)).rgb
        + texture(uNebula, uv - vec2(0.0, uTexel.y)).rgb;
      c = clamp(c + (c - around * 0.25) * 0.55, 0.0, 1.0);

      // 曝光按累积光量走：先是梯形星团与亮星，然后才是暗弱的尘埃；高光按胶片肩部收住，不死白。
      vec3 exposed = max(toLinear(c) - 0.0032, 0.0) * uExposure * uExposure * 1.65;
      vec3 developed = 1.0 - exp(-exposed);
      float luma = dot(developed, vec3(0.2126, 0.7152, 0.0722));
      developed = max(mix(vec3(luma), developed, 1.10), 0.0);
      // 暗部偏黑曜石蓝，亮部保留底片自己的颜色。
      developed *= mix(vec3(0.84, 0.94, 1.12), vec3(1.0), smoothstep(0.0, 0.10, luma));
      light += developed * plate;
    }

    // 底片以外：极淡的星际尘埃与远星，跟着底片一起推近。
    float beyond = 1.0 - plate;
    if (beyond > 0.0) {
      float scale = uPlate.w / 620.0;
      vec2 sky = uv * vec2(uPlate.z / uPlate.w, 1.0) * 620.0;
      float dust = noise(sky * 0.011) * 0.65 + noise(sky * 0.027 + 7.0) * 0.35;
      vec3 dustTint = mix(vec3(0.0052, 0.0026, 0.0040), vec3(0.0016, 0.0034, 0.0066), smoothstep(0.15, 0.85, uv.y));
      vec2 grid = sky / 27.0;
      vec2 id = floor(grid);
      float pick = hash(id + 3.1);
      vec2 at = 0.18 + 0.64 * vec2(hash(id + 11.9), hash(id + 27.4));
      float d = length(grid - id - at) * 27.0 * scale;
      float size = mix(0.42, 0.95, pick * pick);
      float speck = exp(-d * d / (size * size)) * step(0.46, pick) * mix(0.10, 0.62, hash(id + 61.7));
      vec3 speckTint = mix(vec3(1.0, 0.76, 0.52), vec3(0.74, 0.87, 1.0), hash(id + 87.2));
      light += (dustTint * smoothstep(0.25, 0.85, dust) + speckTint * speck) * beyond * min(uExposure, 1.0);
    }

    // 签名后面压暗一块椭圆，字压在星云上也清楚。
    vec2 hollow = vec2((p.x - uSize.x * 0.5) / max(uSize.x * 0.46, 1.0), (p.y - uHollow.x) / max(uHollow.y, 1.0));
    light *= 1.0 - uHollow.z * exp(-dot(hollow, hollow));

    // 轻暗角，把视线留在焦平面上。
    vec2 corner = o / max(uSize, vec2(1.0)) * vec2(1.05, 0.95);
    light *= 1.0 - 0.38 * smoothstep(0.34, 0.86, length(corner));
    light *= open;

    if (uSpikes > 0.0) {
      // 梯形星团与底片上三颗亮星（底片 uv 坐标），各自错开呼吸。
      vec2 s0 = p - (uPlate.xy + vec2(0.527, 0.497) * uPlate.zw);
      vec2 s1 = p - (uPlate.xy + vec2(0.329, 0.807) * uPlate.zw);
      vec2 s2 = p - (uPlate.xy + vec2(0.5475, 0.8316) * uPlate.zw);
      vec2 s3 = p - (uPlate.xy + vec2(0.654, 0.1408) * uPlate.zw);
      float grow = unit * (0.30 + 0.70 * uSpikes);
      vec3 burst = starburst(s0, 30.0 * grow * (1.0 + 0.05 * sin(uTime * 1.25)), 0.95 * unit, vec3(0.86, 0.94, 1.0))
        + starburst(s1, 15.0 * grow * (1.0 + 0.07 * sin(uTime * 1.55 + 1.7)), 0.72 * unit, vec3(0.72, 0.87, 1.0)) * 0.80
        + starburst(s2, 10.0 * grow * (1.0 + 0.07 * sin(uTime * 1.35 + 3.1)), 0.66 * unit, vec3(1.0, 0.70, 0.40)) * 0.60
        + starburst(s3, 11.0 * grow * (1.0 + 0.07 * sin(uTime * 1.70 + 4.6)), 0.66 * unit, vec3(0.90, 0.92, 1.0)) * 0.62;
      // 星团周围一圈冰蓝泛光，曝光冲过头的那一下它也跟着亮。
      float bloom = exp(-dot(s0, s0) / (2600.0 * unit * unit)) * 0.055 * uExposure;
      light += (burst + vec3(0.62, 0.82, 1.0) * bloom) * uSpikes * open;
    }
  }

  // 平安夜的冬星：暖金核心、三段衰减的光晕、四道细芒，向下的那道最长。
  if (uStar.z > 0.0) {
    vec2 q = (p - uStar.xy) / unit;
    float r = length(q);
    float breath = 1.0 + 0.06 * sin(uTime * 1.1 + 0.6);
    float vertical = q.y > 0.0 ? 62.0 : 34.0;
    float cross_ = exp(-abs(q.x) / 0.62) * exp(-abs(q.y) / (vertical * breath)) * 0.62
      + exp(-abs(q.y) / 0.62) * exp(-abs(q.x) / (21.0 * breath)) * 0.48;
    float glow = 0.110 * exp(-r / 9.0) + 0.026 * exp(-r / 34.0) + 0.0075 * exp(-r / 105.0);
    light += (vec3(1.0, 0.95, 0.86) * exp(-r * r / 6.5) + vec3(1.0, 0.86, 0.64) * cross_ + vec3(1.0, 0.70, 0.40) * glow * breath) * uStar.z;
  }

  // 三层微雪：远处冰晶、中景雪粒、近处焦外光斑。起初被一阵风带着，随后按空气阻尼落到匀速。
  if (uSnow > 0.0) {
    float drop = uTime + 0.8 * (1.0 - exp(-uTime / 0.9));
    vec4 crystal = flake(p, 50.0, drop * 7.0, 1.0, 0.45, 0.95);
    vec4 snowflake = flake(p, 104.0, drop * 15.0, 2.0, 1.1, 2.0);
    vec4 blur = flake(p, 214.0, drop * 28.0, 3.0, 8.0, 17.0);
    float twinkle = 0.55 + 0.45 * sin(uTime * 2.1 + crystal.w * 6.28318);
    float ice = exp(-crystal.x * crystal.x / (crystal.y * crystal.y)) * step(0.42, crystal.z) * twinkle * 0.34;
    float grain = exp(-snowflake.x * snowflake.x / (snowflake.y * snowflake.y)) * step(0.52, snowflake.z) * 0.24;
    // 焦外圆斑：镜头把点光源摊成一个匀亮的圆，边缘略亮。
    float disc = 1.0 - smoothstep(blur.y - 1.4, blur.y + 0.6, blur.x);
    float edge = (blur.x - blur.y + 1.3) / 1.2;
    float bokeh = (disc * 0.0085 + exp(-edge * edge) * 0.0100) * step(0.50, blur.z) * (0.6 + 0.4 * blur.w);
    // 雪自己不发光：离冬星近的映成暖金，远的映着星云的冰蓝。
    float warm = exp(-length(p - uStar.xy) / (230.0 * unit)) * uStar.z;
    vec3 tint = mix(vec3(0.70, 0.86, 1.0), vec3(1.0, 0.78, 0.50), clamp(0.16 + warm * 1.1, 0.0, 1.0));
    light += tint * (ice + grain + bokeh) * uSnow;
  }

  vec3 color = pow(clamp(toLinear(uBase) + light, 0.0, 1.0), vec3(1.0 / 2.2));

  // 按物理像素叠 Interleaved Gradient Noise，消掉 8 位屏暗部的色带。
  vec2 px = floor(p * max(uRatio, 1.0));
  float ign = fract(52.9829189 * fract(0.06711056 * px.x + 0.00583715 * px.y));
  color += (ign - 0.5) * uDither;
  fragColor = vec4(clamp(color, 0.0, 1.0), 1.0);
}
