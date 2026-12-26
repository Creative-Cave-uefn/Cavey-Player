#version 460 core

// Фон «Призма»: свет, прошедший через стекло. Две огромные световые линзы касаются в одной точке
// («песочные часы»), ярче всего — у кромки возле касания, внутрь линзы свет мягко гаснет,
// наружу обрывается почти резко. По кромке — тонкая радужная кайма, как от призмы.
// Всё очень медленно поворачивается и дышит. Зерно рисуется отдельным слоем (см. PrismPainter):
// шейдер считается в уменьшенном кадре, и зерно в нём расплылось бы.
// Ограничения Flutter: без производных, циклы с постоянной длиной, хеш без sin().

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;     // размер кадра шейдера
uniform float uTime;    // секунды (часы фона)
uniform vec3 uBg;       // фон
uniform vec3 uDeep;     // тень света
uniform vec3 uBody;     // основной цвет света
uniform vec3 uCore;     // почти белое ядро
uniform float uFringe;  // доля спектральных цветов в кайме 0..1 (из палитры)
uniform float uSharp;   // форма: 1 — линзы, 0.15 — рассеянный блик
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

float fbm(vec2 p) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 3; i++) {
        v += a * noise(p);
        p = p * 2.07 + vec2(11.3, 5.1);
        a *= 0.5;
    }
    return v;
}

// Спектр: 0 — синий, 0.5 — зелёный, 0.75 — жёлтый/оранжевый, 1 — красный
vec3 spectrum(float x) {
    x = clamp(x, 0.0, 1.0);
    return clamp(vec3(1.6 - abs(4.0 * x - 3.2), 1.5 - abs(4.0 * x - 2.0), 1.5 - abs(4.0 * x - 0.8)), 0.0, 1.0);
}

// Одна линза: круг с центром [c] и радиусом [r]. [toward] — направление на точку касания:
// кромка светится сильнее всего там и гаснет по дуге. Возвращает (свет, кайма-положение, вес каймы)
vec3 lens(vec2 p, vec2 c, float r, vec2 toward, float soft, float edge) {
    vec2 q = p - c;
    float len = length(q);
    float d = len - r; // < 0 — внутри
    vec2 dir = q / max(len, 1e-4);
    // Вдоль кромки: ярче всего у касания, к противоположной стороне гаснет.
    // В самом центре круга направление не определено — там вес ровный, без точки-излома
    float along = 0.5 + 0.5 * dot(dir, toward);
    along = 0.5 + (along - 0.5) * smoothstep(0.0, 0.35, len);
    float arc = pow(along, 4.0);
    // Гладкий |d|: без излома на самой кромке (в мягких палитрах он рисовал острые лучи)
    float k = edge * 2.0 + 0.02;
    float sa = sqrt(d * d + k * k);
    float inside = exp(-(sa - d) * 0.5 / soft);   // внутрь — мягко
    float outside = 1.0 / (1.0 + exp(d / edge));  // наружу — обрыв
    float light = inside * outside * arc;
    // Дымка вокруг: свет «рассеивается в воздухе»
    light += exp(-sa / (soft * 2.0)) * arc * 0.08;
    // Кайма — узкая полоса чуть снаружи кромки
    float band = edge * 2.5 + 0.01;
    float x = d / band;
    float fw = exp(-(x - 0.6) * (x - 0.6) * 1.2) * pow(along, 2.0);
    return vec3(light, x, fw);
}

void main() {
    vec2 frag = FlutterFragCoord().xy;
    vec2 uv = (frag - 0.5 * uSize) / uSize.y;
    float t = uTime;

    // Поле слегка течёт — формы живые, а не циркульные
    vec2 w = vec2(fbm(uv * 1.3 + vec2(t * 0.03, 3.7)), fbm(uv * 1.3 + vec2(8.1, -t * 0.027)));
    vec2 p = uv + (w - 0.5) * 0.16;

    // Точка касания медленно плавает, линия касания поворачивается
    vec2 k = vec2(0.12 * sin(t * 0.041) + 0.05, 0.06 * cos(t * 0.033) - 0.02);
    float ang = 0.62 + 0.32 * sin(t * 0.027) + 0.12 * sin(t * 0.071);
    vec2 n = vec2(cos(ang), sin(ang));
    float r1 = 0.62 + 0.04 * sin(t * 0.05);
    float r2 = 0.5 + 0.04 * cos(t * 0.043);
    float gap = 0.015 * sin(t * 0.09); // линзы то чуть расходятся, то чуть заходят друг на друга
    vec2 c1 = k - n * (r1 + gap);
    vec2 c2 = k + n * (r2 + gap);

    float sharp = clamp(uSharp, 0.0, 1.0);
    float soft = mix(0.36, 0.17, sharp);
    float edge = mix(0.16, 0.012, sharp);

    vec3 a = lens(p, c1, r1, n, soft, edge);
    vec3 b = lens(p, c2, r2, -n, soft * 0.9, edge);

    // Рассеянный блик: больше мягкого света, без яркого ядра у кромки
    float light = (a.x + b.x) * uGlow * (1.25 - 0.25 * sharp);

    // Свет → цвет: тень → основной → почти белое ядро. Экспонента не даёт выгореть в чистый белый
    float e = 1.0 - exp(-light * 1.25);
    vec3 col = uBg;
    col = mix(col, uDeep, smoothstep(0.0, 0.28, e));
    col = mix(col, uBody, smoothstep(0.18, 0.62, e));
    col = mix(col, uCore, smoothstep(0.45, 0.92, e) * 0.92);

    // Радужная кайма: снаружи оранжево-красная, к кромке — жёлтая и зелёная (без малинового поверх синего)
    vec3 fr = spectrum(0.6 + 0.3 * clamp(a.y - 0.6, -1.0, 1.0)) * a.z + spectrum(0.6 + 0.3 * clamp(b.y - 0.6, -1.0, 1.0)) * b.z;
    // Форма определяет видимость кромки, палитра — её цвет.
    // Кобальт + линзы оставляем без изменений; нейтральные обложки не
    // получают искусственной радуги, но сохраняют округлые границы.
    vec3 tintedRim = mix(uCore, uBody, 0.65) * (a.z + b.z);
    vec3 rim = mix(tintedRim, fr, clamp(uFringe, 0.0, 1.0));
    col += rim * 0.42 * uGlow * smoothstep(0.15, 1.0, sharp);

    // Виньетка: углы уходят в черноту
    float vign = smoothstep(1.25, 0.35, length(uv * vec2(0.75, 1.0)));
    col = mix(uBg * 0.6, col, 0.55 + 0.45 * vign);

    // Дизеринг против ступенек в тёмных градиентах
    col += (hash12(frag + 13.7) - 0.5) / 255.0;

    fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}
