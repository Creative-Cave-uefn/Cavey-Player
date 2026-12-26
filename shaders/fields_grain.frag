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
out vec4 fragColor;
float hash12(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}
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
  float g = (hash12(f) + hash12(f + 71.3) + hash12(floor(f * 0.58) - 39.7)) / 3.0 - 0.5;
  float lum = dot(col, vec3(0.2126, 0.7152, 0.0722));
  float response = (0.14 + 0.86 * sqrt(lum)) * (1.0 - 0.28 * smoothstep(0.72, 1.0, lum));
  float c = (hash12(f + 5.1) - 0.5) * 0.055;
  col += (vec3(g) + vec3(c, 0.0, -c)) * uAmount * response;
  fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}
