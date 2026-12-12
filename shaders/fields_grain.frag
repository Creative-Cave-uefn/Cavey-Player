#version 460 core
#include <flutter/runtime_effect.glsl>

precision highp float;

// Фотографическое зерно «Живого света»: одно зерно — один пиксель экрана, рисунок не повторяется (хэш от
// координаты, без плитки) и не мерцает. Рисуется поверх фона в режиме «перекрытие»: серый 0.5 не меняет
// картинку, поэтому в чёрном зерна почти нет, а в светлых массах оно проступает как часть света.
// Распределение близко к гауссову (сумма трёх равномерных), монохромное с лёгким расхождением каналов.

uniform vec2 uSize;
uniform float uAmount;
uniform float uDpr;

out vec4 fragColor;

float hash12(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

void main() {
  vec2 f = floor(FlutterFragCoord().xy * uDpr);
  float g = (hash12(f) + hash12(f + 71.3) + hash12(f - 39.7)) / 3.0 - 0.5;
  float c = hash12(f * 1.7 + 5.1) - 0.5;
  vec3 v = vec3(g) + vec3(0.06, 0.0, -0.06) * c;
  fragColor = vec4(vec3(0.5) + v * uAmount, 1.0);
}
