#version 460 core
#include <flutter/runtime_effect.glsl>

precision highp float;

// Микротравлёное стекло Cavey (Micro-Etched / Satin Glass).
// Стекло не рисует шум поверх: оно само пропускает свет фона «Живого света» (кадр без зерна) через
// поле микронеровностей. Неровности дают: микросмещение выборки (преломление), разный радиус рассеивания
// в разных точках, мягкую сатиновую реакцию поверхности и тонкую световую кромку. Поэтому поверхность
// отличается от гладкого стекла даже без зерна. Микроструктура привязана к координатам самого стекла
// (FlutterFragCoord — локальные координаты): фон течёт, а рисунок неровностей стоит на месте.
// Текст и иконки рисуются поверх и не преломляются.

uniform vec2 uSize;      // размер панели, логические пиксели
uniform vec2 uOrigin;    // левый верхний угол панели в координатах кадра фона (0..1)
uniform vec2 uSpan;      // размер панели в координатах кадра фона
uniform vec2 uTex;       // размер кадра фона в его пикселях
uniform float uRadius;   // радиус скругления
uniform float uDpr;
uniform vec4 uMat;       // шероховатость, размер микронеровности (физ. пикс.), сила неровностей, преломление (лог. пикс.)
uniform vec4 uScatter;   // радиус рассеивания (лог. пикс.), его разброс, пропускание, есть ли фон (0/1)
uniform vec4 uTint;      // оттенок поверхности rgb, непрозрачность панели
uniform vec4 uSurf;      // сатиновое отражение, кромка, зерно стекла, защита контраста
uniform sampler2D uBg;

out vec4 fragColor;

float hash12(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

float vnoise(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  vec2 u = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash12(i), hash12(i + vec2(1.0, 0.0)), u.x), mix(hash12(i + vec2(0.0, 1.0)), hash12(i + vec2(1.0, 1.0)), u.x), u.y);
}

// Высота микрорельефа: мелкая «травлёная» зернистость + чуть более крупная сатиновая волна
float height(vec2 m) {
  return vnoise(m) * 0.62 + vnoise(m * 0.37 + 13.1) * 0.38;
}

// Кадр фона: сэмплер шейдера берёт ближайший пиксель, поэтому билинейная выборка вручную
vec3 bgAt(vec2 uv) {
  uv = clamp(uv, vec2(0.0), vec2(1.0));
  vec2 px = uv * uTex - 0.5;
  vec2 i = floor(px);
  vec2 f = px - i;
  vec2 inv = 1.0 / uTex;
  vec3 a = texture(uBg, (i + vec2(0.5, 0.5)) * inv).rgb;
  vec3 b = texture(uBg, (i + vec2(1.5, 0.5)) * inv).rgb;
  vec3 c = texture(uBg, (i + vec2(0.5, 1.5)) * inv).rgb;
  vec3 d = texture(uBg, (i + vec2(1.5, 1.5)) * inv).rgb;
  return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

vec3 bgNear(vec2 uv) {
  return texture(uBg, clamp(uv, vec2(0.0), vec2(1.0))).rgb;
}

float sdRound(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

void main() {
  vec2 local = FlutterFragCoord().xy;
  vec2 phys = floor(local * uDpr);
  float rough = uMat.x;

  // Поле микронеровностей → нормаль
  vec2 m = local * uDpr / max(uMat.y, 0.5);
  float h = height(m);
  float hx = height(m + vec2(1.0, 0.0));
  float hy = height(m + vec2(0.0, 1.0));
  vec2 n = vec2(h - hx, h - hy) * uMat.z * 2.5;

  vec2 toUv = uSpan / uSize; // логический пиксель → координаты кадра
  vec2 uv = uOrigin + local * toUv;
  vec3 col;
  float lum = 0.0;
  if (uScatter.w > 0.5) {
    // Микропреломление: выборка смещается по нормали неровности
    vec2 ruv = uv + n * uMat.w * toUv;
    vec3 base = bgAt(ruv);
    // Неоднородное рассеивание: радиус зависит от шероховатости и меняется по полю неровностей,
    // шесть выборок по спирали, повёрнутой своим углом в каждой точке (рисунок стоит на месте)
    float r = uScatter.x * (0.35 + rough) * (1.0 + uScatter.y * (h - 0.5) * 2.0);
    float rot = hash12(phys) * 6.2831;
    vec3 acc = vec3(0.0);
    for (int i = 0; i < 6; i++) {
      float fi = float(i) + 0.5;
      float rr = r * sqrt(fi / 6.0);
      float a = fi * 2.39996 + rot;
      acc += bgNear(ruv + vec2(cos(a), sin(a)) * rr * toUv);
    }
    acc /= 6.0;
    col = mix(base, acc, clamp(rough * 1.25, 0.0, 0.9));
    lum = dot(col, vec3(0.2126, 0.7152, 0.0722));
    // Пропускание: часть света — собственный оттенок стекла
    col = mix(uTint.rgb, col, uScatter.z);
  } else {
    col = uTint.rgb;
    lum = 0.25;
  }

  // Микротень неровностей: чуть меняет локальный контраст — матовая, «травлёная» фактура
  col *= 1.0 + (h - 0.5) * 0.16 * uMat.z * (0.4 + rough);

  // Сатиновая поверхность: широкое мягкое отражение сверху и по наклону неровностей; оно подсвечивается
  // светом фона (ярче над яркой материей), а не живёт само по себе
  float top = 1.0 - clamp(local.y / max(uSize.y, 1.0), 0.0, 1.0);
  float satin = uSurf.x * (0.55 * top * top + 0.45 * clamp(0.5 + n.y * 2.0, 0.0, 1.0)) * (0.25 + 1.3 * lum);
  col += vec3(satin);

  // Тонкая световая кромка внутри края, сверху сильнее
  float d = sdRound(local - uSize * 0.5, uSize * 0.5, uRadius);
  float rim = smoothstep(-1.6, -0.2, d) * (0.45 + 0.55 * top);
  col += vec3(uSurf.y * rim * (0.35 + 1.2 * lum));

  // Защита контраста: под текстом стекло не бывает слишком светлым
  float L = dot(col, vec3(0.2126, 0.7152, 0.0722));
  float maxL = mix(1.0, 0.36, uSurf.w);
  col *= L > maxL ? maxL / L : 1.0;

  // Зерно стекла — вторично и слабее зерна фона
  col += (hash12(phys + 17.0) - 0.5) * uSurf.z;

  float alpha = (1.0 - smoothstep(-0.5, 0.5, d)) * uTint.a;
  fragColor = vec4(col * alpha, alpha);
}
