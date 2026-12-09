#version 460 core
// 全应用背景云雾单遍着色器（lib/theme/campus_background.dart 的 AtmospherePainter / AtmosphereCache）：
// 在单遍 highp float 中完成基底对角渐变、四团漂移冷暖云雾（主体 + 独立舒展光褶）与珠白光脊的合成，
// 避免 Flutter Impeller 内置 SSBO 渐变着色器对每层叠加 kDitherRate=1/64 的 8×8 Bayer 矩阵（10 层叠加并经
// 480px 离屏贴图放大后在 iOS 深色模式下呈现明显网格与竖条纹），同时将 10 层全屏叠绘压减为 1 遍。
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
uniform float uPhase;
uniform float uHighContrast;
uniform float uDither;
uniform vec3 uBgTop;
uniform vec3 uBgBot;
uniform vec3 uSurface;
uniform vec3 uPearl0;
uniform vec3 uPearl1;
uniform vec3 uPearl2;

out vec4 fragColor;

float fogFalloff(float r) {
  float s0 = mix(1.0, 0.82, clamp(r / 0.34, 0.0, 1.0));
  float s1 = mix(0.82, 0.34, clamp((r - 0.34) / 0.36, 0.0, 1.0));
  float s2 = mix(0.34, 0.0, clamp((r - 0.70) / 0.30, 0.0, 1.0));
  return r < 0.34 ? s0 : (r < 0.70 ? s1 : s2);
}

vec3 blendOval(vec3 dst, vec2 p, vec2 center, float angle, vec2 radius, vec3 pearl, float alpha) {
  vec2 d = p - center;
  float ca = cos(angle);
  float sa = sin(angle);
  vec2 local = vec2(d.x * ca + d.y * sa, -d.x * sa + d.y * ca) / max(radius, vec2(1e-4));
  float r = length(local);
  float a = fogFalloff(r) * alpha;
  return mix(dst, pearl, a);
}

vec3 addCloud(
  vec3 dst,
  vec2 p,
  vec2 size,
  float extent,
  float cx0,
  float cy0,
  float ph,
  float ang0,
  vec3 cWide,
  vec3 cFold
) {
  float drift = uPhase + ph;
  float sD = sin(drift);
  float cD = cos(drift);
  vec2 center = vec2(size.x * (cx0 + 0.27 * sD), size.y * (cy0 + 0.13 * cD));
  float angle = ang0 + 0.42 * sD;
  vec2 wideRadius = vec2(
    extent * (1.04 + 0.18 * sD),
    max(extent * 0.64, size.y * 0.36) * (1.0 + 0.20 * cD)
  );
  dst = blendOval(dst, p, center, angle, wideRadius, cWide, 0.92);

  vec2 foldOffset = vec2(extent * 0.24 * cos(drift + 0.8), extent * 0.20 * sin(drift + 0.8));
  float ca = cos(angle);
  float sa = sin(angle);
  vec2 foldCenter = center + vec2(
    foldOffset.x * ca - foldOffset.y * sa,
    foldOffset.x * sa + foldOffset.y * ca
  );
  float foldAngle = angle + 0.7 * sin(drift + 1.2);
  vec2 foldRadius = vec2(extent * (0.56 + 0.12 * cD), extent * (0.34 + 0.08 * sD));
  return blendOval(dst, p, foldCenter, foldAngle, foldRadius, cFold, 0.40);
}

void main() {
  vec2 size = max(uSize, vec2(1.0));
  vec2 p = FlutterFragCoord().xy;
  vec2 uv = p / size;
  float tBase = clamp(0.5 * (uv.x + uv.y), 0.0, 1.0);
  vec3 col = mix(uBgTop, uBgBot, tBase);

  if (uHighContrast < 0.5) {
    float extent = min(size.x, size.y);
    col = addCloud(col, p, size, extent, 0.06, 0.24, 0.0, -0.5, uPearl0, uPearl1);
    col = addCloud(col, p, size, extent, 0.93, 0.43, 2.1,  0.6, uPearl1, uPearl2);
    col = addCloud(col, p, size, extent, 0.22, 0.79, 4.2, -0.4, uPearl2, uPearl0);
    col = addCloud(col, p, size, extent, 0.91, 0.95, 1.3,  0.5, uPearl0, uPearl1);

    vec2 pearlCenter = vec2(
      size.x * (0.49 + 0.16 * sin(uPhase + 0.7)),
      size.y * (0.52 + 0.12 * cos(uPhase + 0.7))
    );
    col = blendOval(
      col,
      p,
      pearlCenter,
      0.35 * sin(uPhase),
      vec2(extent * 0.53, size.y * 0.69),
      uSurface,
      0.44
    );
  }

  if (uDither > 0.0) {
    vec2 px = floor(p);
    float ign = fract(52.9829189 * fract(0.06711056 * px.x + 0.00583715 * px.y));
    col += (ign - 0.5) * uDither;
  }
  fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}
