#version 460 core

// Фон плеера «Цвета обложки», как в Apple Music: шесть крупных мягких пятен настоящих цветов обложки.
// Каждое пятно стоит там, где этот цвет был на обложке (сетка 3×2), и медленно плавает; поле слегка искривлено,
// поэтому границы между цветами текут, а не стоят кругами. Цвета не усредняются в серое: вес пятна — гауссиана,
// и рядом с центром пятна его цвет остаётся чистым. Музыка лишь едва заметно «дышит» яркостью.

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
uniform float uTime;
uniform float uBeat;    // 0..1, используется очень слабо
uniform vec3 uP0;       // цвета зон: верхний ряд слева направо, потом нижний
uniform vec3 uP1;
uniform vec3 uP2;
uniform vec3 uP3;
uniform vec3 uP4;
uniform vec3 uP5;
uniform float uGrain;
uniform float uDpr;
uniform float uGlow;    // яркость (ползунок «Яркость»)

out vec4 fragColor;

float hash12(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

float noise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash12(i), hash12(i + vec2(1.0, 0.0)), u.x), mix(hash12(i + vec2(0.0, 1.0)), hash12(i + vec2(1.0, 1.0)), u.x), u.y);
}

float fbm(vec2 p) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 3; i++) {
        v += a * noise(p);
        p = p * 2.1 + vec2(11.3, 4.7);
        a *= 0.5;
    }
    return v;
}

// Центр пятна: своё место в сетке плюс медленная «восьмёрка»
vec2 spot(vec2 home, float i, float t) {
    return home + vec2(0.16 * sin(t * (0.11 + 0.017 * i) + i * 1.9), 0.14 * sin(t * (0.083 + 0.013 * i) * 2.0 + i * 2.7));
}

// Вклад одного пятна: цвет × вес и сам вес (гауссиана)
vec4 blob(vec2 p, vec2 c, vec3 col, float i, float t, float aspect) {
    vec2 d = (p - c) * vec2(aspect, 1.0);
    float r = 0.42 + 0.05 * sin(t * 0.13 + i);
    float w = exp(-dot(d, d) / (r * r));
    return vec4(col * w, w);
}

void main() {
    vec2 frag = FlutterFragCoord().xy;
    vec2 uv = frag / uSize;                 // 0..1, y вниз
    float aspect = uSize.x / uSize.y;
    float t = uTime;

    // Мягкое искривление: границы цветов текут
    vec2 warp = vec2(fbm(uv * 2.2 + vec2(t * 0.03, 0.0)), fbm(uv * 2.2 + vec2(7.1, -t * 0.025))) - 0.5;
    vec2 p = uv + warp * 0.22;

    vec4 acc = vec4(0.0);
    acc += blob(p, spot(vec2(0.15, 0.2), 0.0, t), uP0, 0.0, t, aspect);
    acc += blob(p, spot(vec2(0.5, 0.15), 1.0, t), uP1, 1.0, t, aspect);
    acc += blob(p, spot(vec2(0.85, 0.2), 2.0, t), uP2, 2.0, t, aspect);
    acc += blob(p, spot(vec2(0.15, 0.8), 3.0, t), uP3, 3.0, t, aspect);
    acc += blob(p, spot(vec2(0.5, 0.85), 4.0, t), uP4, 4.0, t, aspect);
    acc += blob(p, spot(vec2(0.85, 0.8), 5.0, t), uP5, 5.0, t, aspect);
    vec3 sum = acc.rgb;
    float wsum = acc.a;
    vec3 outc = sum / max(wsum, 1e-4);

    // Едва заметное дыхание на ударах
    outc *= uGlow * (1.0 + 0.035 * clamp(uBeat, 0.0, 1.0));

    // Зерно и дизеринг
    vec2 gp = floor(frag * uDpr) + floor(t * 24.0) * vec2(37.0, 17.0);
    float g = hash12(gp) + hash12(gp + 71.3) - 1.0;
    outc += g * 0.05 * uGrain;
    outc += (hash12(frag + 13.7) - 0.5) / 255.0;

    fragColor = vec4(clamp(outc, 0.0, 1.0), 1.0);
}
