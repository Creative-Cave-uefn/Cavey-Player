#version 460 core
#include <flutter/runtime_effect.glsl>
precision highp float;
uniform vec2 uSize;
uniform float uAmount;
uniform float uDpr;
uniform vec2 uTex;
uniform float uBright;
uniform float uGrainFrame;
uniform sampler2D uScene;
uniform sampler2D uNoise; // белый шум 256×256, см. lib/ui/fields/noise.dart
out vec4 fragColor;
vec3 scene(vec2 uv) {
  vec2 px = clamp(uv * uTex - 0.5, vec2(0.0), uTex - 1.0);
  vec2 i = floor(px), f = fract(px), inv = 1.0 / uTex;
  vec2 a = (i + 0.5) * inv;
  vec2 b = (min(i + 1.0, uTex - 1.0) + 0.5) * inv;
  return mix(mix(texture(uScene,a).rgb, texture(uScene,vec2(b.x,a.y)).rgb,f.x),
             mix(texture(uScene,vec2(a.x,b.y)).rgb, texture(uScene,b).rgb,f.x),f.y);
}
void main() {
  vec2 coord = FlutterFragCoord().xy;
  vec3 col = clamp(scene(coord / uSize) * uBright, 0.0, 1.0);
  vec2 f = floor(coord * uDpr) + vec2(mod(uGrainFrame * 97.0, 256.0), mod(uGrainFrame * 61.0, 256.0));
  vec3 n = texture(uNoise, fract((f + 0.5) / 256.0)).rgb;
  float coarse = texture(uNoise, fract((floor(f * 0.58) + 40.5) / 256.0)).r;
  float g = (n.r + n.g + coarse) / 3.0 - 0.5;
  float lum = dot(col, vec3(0.2126, 0.7152, 0.0722));
  float response = (0.14 + 0.86 * sqrt(lum)) * (1.0 - 0.28 * smoothstep(0.72, 1.0, lum));
  float c = (n.b - 0.5) * 0.055;
  col += (vec3(g) + vec3(c, 0.0, -c)) * uAmount * response;
  fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}
