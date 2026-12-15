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
// xy: animated center, z: inverse squared radius (calculated once on CPU).
uniform vec3 uSpot0;
uniform vec3 uSpot1;
uniform vec3 uSpot2;
uniform vec3 uSpot3;
uniform vec3 uSpot4;
uniform vec3 uSpot5;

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

// Вклад одного пятна: цвет × вес и сам вес (гауссиана)
vec4 blob(vec2 p, vec3 spot, vec3 col, float aspect) {
    vec2 d = (p - spot.xy) * vec2(aspect, 1.0);
    float w = exp(-dot(d, d) * spot.z);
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
    acc += blob(p, uSpot0, uP0, aspect);
    acc += blob(p, uSpot1, uP1, aspect);
    acc += blob(p, uSpot2, uP2, aspect);
    acc += blob(p, uSpot3, uP3, aspect);
    acc += blob(p, uSpot4, uP4, aspect);
    acc += blob(p, uSpot5, uP5, aspect);
    vec3 sum = acc.rgb;
    float wsum = acc.a;
    vec3 outc = sum / max(wsum, 1e-4);

    // Едва заметное дыхание на ударах
    outc *= uGlow * (1.0 + 0.035 * clamp(uBeat, 0.0, 1.0));

    // Зерно и дизеринг
    // The downsampled desktop mesh always disables grain. Avoid calculating
    // two extra hashes per pixel when the effect is disabled.
    if (uGrain > 0.0) {
        vec2 gp = floor(frag * uDpr) + floor(t * 24.0) * vec2(37.0, 17.0);
        float g = hash12(gp) + hash12(gp + 71.3) - 1.0;
        outc += g * 0.05 * uGrain;
    }
    outc += (hash12(frag + 13.7) - 0.5) / 255.0;

    fragColor = vec4(clamp(outc, 0.0, 1.0), 1.0);
}
