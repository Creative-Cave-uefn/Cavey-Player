#version 460 core

// Переливы (Cavey Wrapped и фон всего плеера): размытые радужные дуги на тёмном фоне,
// как в Spotify Wrapped 2026. Две группы колец — сверху и снизу — медленно плывут,
// поле слегка искривлено шумом, у полос лёгкое расхождение цветов, как у плёнки.
// [uSwirl] вкручивает в середину эллиптическую воронку. Удары трека (uBeat) раздувают и подсвечивают полосы.
// Ограничения Flutter: без производных, циклы с постоянной длиной, хеш без sin().

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;     // размер в логических пикселях
uniform float uTime;    // секунды
uniform float uBeat;    // удар 0..1
uniform float uLevel;   // громкость 0..1
uniform vec3 uC0;       // четыре цвета полос
uniform vec3 uC1;
uniform vec3 uC2;
uniform vec3 uC3;
uniform vec3 uBg;       // цвет фона
uniform float uGrain;   // сила зерна 0..1
uniform float uSeed;    // у каждой истории свой рисунок
uniform float uSwirl;   // 0 — дуги сверху и снизу, 1 — воронка в центре
uniform float uDpr;     // плотность пикселей: зерно — по одному на физический пиксель
uniform float uGlow;    // общая яркость полос

out vec4 fragColor;

const float TAU = 6.28318530718;

// Хеш без sin() (Dave Hoskins): одинаков на всех видеокартах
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

float fbm(vec2 p) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 4; i++) {
        v += a * noise(p);
        p = p * 2.03 + vec2(17.1, 9.2);
        a *= 0.5;
    }
    return v;
}

// Цвет по кругу из четырёх: 0..1 → C0 → C1 → C2 → C3 → C0
vec3 band(float x) {
    x = fract(x) * 4.0;
    vec3 c = mix(uC0, uC1, smoothstep(0.0, 1.0, x));
    c = mix(c, uC2, smoothstep(1.0, 2.0, x));
    c = mix(c, uC3, smoothstep(2.0, 3.0, x));
    c = mix(c, uC0, smoothstep(3.0, 4.0, x));
    return c;
}

// Группа колец вокруг [c] радиусом [r]: огибающая шириной [w], внутри — полосы.
// Каналы берут цвет с небольшим сдвигом — радужная кромка
vec3 rings(vec2 p, vec2 c, float r, float w, float phase, float squash) {
    vec2 q = (p - c) * vec2(squash, 1.0);
    float d = length(q);
    float x = (d - r) / w;
    float env = exp(-x * x * 1.6);
    float ph = d * 11.0 - phase;
    float s = 0.55 + 0.45 * cos(ph);
    s = s * s;
    float k = ph / TAU * 0.35;
    vec3 col = vec3(band(k + 0.035).r, band(k).g, band(k - 0.035).b);
    return col * env * (0.35 + 0.65 * s);
}

void main() {
    vec2 frag = FlutterFragCoord().xy;
    vec2 uv = (frag - 0.5 * uSize) / uSize.y;
    float t = uTime;
    float beat = clamp(uBeat, 0.0, 1.0);

    // Поле течёт: искривление шумом
    vec2 w = vec2(fbm(uv * 1.4 + vec2(t * 0.045, uSeed)), fbm(uv * 1.4 + vec2(uSeed * 1.7, -t * 0.038)));
    vec2 p = uv + (w - 0.5) * 0.42;

    float aspect = uSize.x / uSize.y;
    float squash = 1.0 / max(1.0, aspect * 0.9);
    float grow = 0.035 * beat + 0.02 * uLevel;
    float phase = t * 0.55 + uSeed * 3.0;

    // Дуги сверху и снизу
    vec3 col = vec3(0.0);
    vec2 cTop = vec2(0.18 * sin(t * 0.07 + uSeed), 1.18 + 0.05 * sin(t * 0.11));
    vec2 cBot = vec2(-0.2 * cos(t * 0.06 + uSeed * 2.0), -1.22 + 0.05 * cos(t * 0.09));
    vec3 arcs = rings(p, cTop, 0.86 + grow, 0.2, phase, squash) + rings(p, cBot, 0.9 + grow, 0.22, phase + 1.7, squash);

    // Воронка в середине
    vec2 cMid = vec2(0.06 * sin(t * 0.2 + uSeed), 0.04 * cos(t * 0.17));
    vec2 pm = p - cMid;
    float ang = atan(pm.y, pm.x + 1e-4);
    vec2 pw = cMid + pm + 0.05 * vec2(cos(ang * 3.0 + t * 0.6), sin(ang * 2.0 - t * 0.5));
    vec3 swirl = rings(pw, cMid, 0.32 + grow * 2.0, 0.26, phase * 1.4, 0.62);

    col = mix(arcs, swirl + arcs * 0.35, clamp(uSwirl, 0.0, 1.0));

    // Удар подсвечивает, громкость слегка добавляет яркости
    col *= uGlow * (0.85 + 0.55 * beat + 0.2 * uLevel);

    // Мягкие блики: экспонента не даёт пересветиться до белого
    col = 1.0 - exp(-col * 1.35);

    vec3 bg = uBg;
    // Фон чуть светлее у краёв полос и темнее в центре — глубина
    float vign = smoothstep(1.15, 0.2, length(uv * vec2(0.8, 1.0)));
    bg *= 0.75 + 0.35 * vign;

    vec3 outc = bg + col * (1.0 - bg);

    // Плёночное зерно: по зерну на физический пиксель, меняется 24 раза в секунду
    vec2 gp = floor(frag * uDpr) + floor(t * 24.0) * vec2(37.0, 17.0);
    float g = hash12(gp) + hash12(gp + 71.3) - 1.0;
    outc += g * 0.09 * uGrain * (0.4 + 0.6 * (1.0 - dot(outc, vec3(0.333))));

    // Дизеринг против ступенек в тёмных градиентах
    outc += (hash12(frag + 13.7) - 0.5) / 255.0;

    fragColor = vec4(clamp(outc, 0.0, 1.0), 1.0);
}
