#version 460 core

// Визуализатор «Рельеф»: звук как топографическая карта. Не линии на чёрном, а цветовые поля между
// горизонталями: рельеф (поле высот из шума, медленно течёт) разложен на мягкие террасы,
// внутри каждой свет нарастает к её кромке — так видны вложенные контуры. Цвет террасы — по шкале
// из десяти цветов, нелинейной, как у тепловизора: цвет появляется, уходит в тень и возвращается.
// Низины — чёрное пустое пространство. На кромках — спектральная кайма (каналы берут цвет с
// небольшим сдвигом), поверх — мягкое свечение несглаженного рельефа; зерно — отдельным слоем.
// Звук: бас поднимает рельеф волной из середины, верха — рябь и шире кайма, громкость — ярче свет.
// Удары нарастают быстро и гаснут медленно (см. TopoDrive), как реверберация.
// Ограничения Flutter: без производных, циклы с постоянной длиной, хеш без sin().

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;     // размер кадра шейдера
uniform float uTime;    // время рельефа (течёт быстрее, когда много середины)
uniform float uBass;    // удар низов 0..1, с медленным затуханием
uniform float uLevel;   // громкость 0..1
uniform float uTreble;  // верха 0..1
uniform vec3 uK0;       // шкала цвета снизу вверх (ниже K0 — чёрное)
uniform vec3 uK1;
uniform vec3 uK2;
uniform vec3 uK3;
uniform vec3 uK4;
uniform vec3 uK5;
uniform vec3 uK6;
uniform vec3 uK7;
uniform vec3 uK8;
uniform vec3 uK9;
uniform float uSteps;   // сколько террас на всю высоту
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
    float a = hash12(i);
    float b = hash12(i + vec2(1.0, 0.0));
    float c = hash12(i + vec2(0.0, 1.0));
    float d = hash12(i + vec2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm3(vec2 p) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 3; i++) {
        v += a * noise(p);
        p = p * 2.02 + vec2(7.3, 1.9);
        a *= 0.5;
    }
    return v;
}

float fbm4(vec2 p) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 4; i++) {
        v += a * noise(p);
        p = p * 2.02 + vec2(7.3, 1.9);
        a *= 0.5;
    }
    return v;
}

// Высота рельефа в точке
float height(vec2 p, float t) {
    // Поле течёт: искривление шумом
    vec2 w = vec2(fbm3(p * 0.9 + vec2(t * 0.05, 4.1)), fbm3(p * 0.9 + vec2(9.2, -t * 0.04)));
    vec2 q = p + (w - 0.5) * 1.1;
    float h = fbm4(q * 1.15 + vec2(2.0, -1.0));
    // Бас: середина поднимается горой — горизонтали расходятся кольцами
    float r2 = dot(p, p);
    h += uBass * 0.10 * exp(-r2 * 1.5);
    // Верха: мелкая рябь по линиям
    h += uTreble * 0.012 * (noise(p * 22.0 + vec2(t * 3.0, 0.0)) - 0.5);
    return h;
}

// Шкала цвета: 0 — чёрное, дальше десять цветов в постоянных точках
vec3 ramp(float x) {
    x = clamp(x, 0.0, 1.0);
    vec3 c = vec3(0.0);
    c = mix(c, uK0, smoothstep(0.0, 0.30, x));
    c = mix(c, uK1, smoothstep(0.30, 0.40, x));
    c = mix(c, uK2, smoothstep(0.40, 0.48, x));
    c = mix(c, uK3, smoothstep(0.48, 0.53, x));
    c = mix(c, uK4, smoothstep(0.53, 0.58, x));
    c = mix(c, uK5, smoothstep(0.58, 0.70, x));
    c = mix(c, uK6, smoothstep(0.70, 0.77, x));
    c = mix(c, uK7, smoothstep(0.77, 0.85, x));
    c = mix(c, uK8, smoothstep(0.85, 0.92, x));
    c = mix(c, uK9, smoothstep(0.92, 1.0, x));
    return c;
}

void main() {
    vec2 frag = FlutterFragCoord().xy;
    vec2 uv = (frag - 0.5 * uSize) / uSize.y;
    float level = clamp(uLevel, 0.0, 1.0);

    // Высота 0..1 (шум лежит примерно в 0,2..0,8)
    float hn = clamp((height(uv, uTime) - 0.22) / 0.56, 0.0, 1.0);

    // Мягкие террасы
    float s = hn * uSteps;
    float fs = fract(s);
    float q = (floor(s) + smoothstep(0.38, 0.62, fs)) / uSteps;

    // Спектральная кайма на кромках террас: каналы берут цвет чуть выше и чуть ниже
    float d = 0.012 + 0.01 * uTreble;
    vec3 col = vec3(ramp(q + d).r, ramp(q).g, ramp(q - d).b);

    // Вложенные контуры: внутри террасы свет нарастает к её верхней кромке
    float inner = 0.45 + 0.55 * pow(smoothstep(0.05, 0.92, fs), 1.6);
    col *= inner;

    // Свечение несглаженного рельефа — ярче с громкостью
    vec3 bloom = ramp(hn) * (0.18 + 0.25 * level);
    col = col * (0.8 + 0.3 * level) + bloom * 0.7;
    col *= uGlow;
    col = 1.0 - exp(-col * 1.3);

    // Виньетка: края уходят в черноту
    float vign = smoothstep(1.25, 0.3, length(uv * vec2(0.7, 1.0)));
    col *= 0.3 + 0.7 * vign;

    // Дизеринг против ступенек
    col += (hash12(frag + 13.7) - 0.5) / 255.0;

    fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}
