#version 460 core
// 云雾离屏贴图上屏着色器：硬件双线性采样离屏云雾贴图，并在原生屏幕物理像素尺度叠加 ±0.5/255
// Interleaved Gradient Noise 蓝噪式微抖动，避免离屏贴图放大出现粗噪点，同时彻底消除 8-bit 屏幕与截图上的暗色阶色带。
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
uniform float uRatio;
uniform float uDither;
uniform sampler2D uFog;

out vec4 fragColor;

void main() {
  vec2 size = max(uSize, vec2(1.0));
  vec2 p = FlutterFragCoord().xy;
  vec2 uv = clamp(p / size, vec2(0.0), vec2(1.0));
  vec3 col = texture(uFog, uv).rgb;
  if (uDither > 0.0) {
    vec2 px = floor(p * max(uRatio, 1.0));
    float ign = fract(52.9829189 * fract(0.06711056 * px.x + 0.00583715 * px.y));
    col += (ign - 0.5) * uDither;
  }
  fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}
