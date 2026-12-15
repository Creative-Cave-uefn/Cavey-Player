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
uniform float uFast; // reduced optical sampling for balanced/low quality
uniform sampler2D uBg;

out vec4 fragColor;

float hash12(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

// Analytic value-noise gradient: eight hashes for two octaves instead of 24.
vec3 noiseGrad(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  vec2 u = f * f * (3.0 - 2.0 * f), du = 6.0 * f * (1.0 - f);
  float a = hash12(i), b = hash12(i + vec2(1.0, 0.0));
  float c = hash12(i + vec2(0.0, 1.0)), d = hash12(i + vec2(1.0, 1.0));
  return vec3(mix(mix(a,b,u.x),mix(c,d,u.x),u.y),
    mix(b-a,d-c,u.y)*du.x, mix(c-a,d-b,u.x)*du.y);
}

// Кадр фона: сэмплер шейдера берёт ближайший пиксель, поэтому билинейная выборка вручную
vec3 bgAt(vec2 uv) {
  uv = clamp(uv, vec2(0.0), vec2(1.0));
  vec2 px = clamp(uv * uTex - 0.5, vec2(0.0), uTex - 1.0);
  vec2 i = floor(px);
  vec2 f = px - i;
  vec2 inv = 1.0 / uTex;
  vec3 a = texture(uBg, (i + vec2(0.5, 0.5)) * inv).rgb;
  vec2 j = min(i + 1.0, uTex - 1.0);
  vec3 b = texture(uBg, (vec2(j.x, i.y) + 0.5) * inv).rgb;
  vec3 c = texture(uBg, (vec2(i.x, j.y) + 0.5) * inv).rgb;
  vec3 d = texture(uBg, (j + 0.5) * inv).rgb;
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

  vec2 center = local - uSize * 0.5;
  float radius = min(uRadius, min(uSize.x, uSize.y) * 0.5);
  float d = sdRound(center, uSize * 0.5, radius);
  if (d >= 0.5) { fragColor = vec4(0.0); return; }

  // One octave in the reduced-cost path; retain material response.
  vec2 m = local * uDpr / max(uMat.y, 0.5);
  vec3 fine = noiseGrad(m);
  vec3 coarse = vec3(0.5, 0.0, 0.0);
  if (uFast < 0.5) coarse = noiseGrad(m * 0.37 + 13.1);
  float h = fine.x * 0.62 + coarse.x * 0.38;
  vec2 n = -(fine.yz * 0.62 + coarse.yz * 0.1406) * uMat.z * 1.55;
  vec2 edge = abs(center) - uSize * 0.5 + radius;
  vec2 outNormal = max(edge, 0.0);
  if (length(outNormal) < 0.001) outNormal = edge.x > edge.y ? vec2(1.0,0.0) : vec2(0.0,1.0);
  outNormal = sign(center) * normalize(outNormal);
  float bevel = 1.0 - smoothstep(0.0, min(24.0, max(5.0, radius * 0.85)), max(-d, 0.0));
  bevel *= bevel;

  vec2 toUv = uSpan / uSize; // логический пиксель → координаты кадра
  vec2 uv = uOrigin + local * toUv;
  vec3 col;
  float lum = 0.0;
  if (uScatter.w > 0.5) {
    // Микропреломление: выборка смещается по нормали неровности
    float macro = min(32.0, uMat.w * 1.75);
    vec2 ruv = uv + (n * min(2.6, uMat.w * 0.2) - outNormal * macro * bevel) * toUv;
    vec3 base = bgAt(ruv);
    // Неоднородное рассеивание: радиус зависит от шероховатости и меняется по полю неровностей,
    // шесть выборок по спирали, повёрнутой своим углом в каждой точке (рисунок стоит на месте)
    float r = uScatter.x * (0.35 + rough) * (1.0 + uScatter.y * (h - 0.5) * 2.0);
    col = base;
    if (r > 0.05 && rough > 0.01) {
      // Four fixed taps: no per-pixel trigonometry, square roots or loop.
      vec2 stepUv = r * toUv;
      vec3 acc = bgNear(ruv + vec2(0.85, 0.31) * stepUv)
               + bgNear(ruv + vec2(-0.85, -0.31) * stepUv);
      float taps = 2.0;
      if (uFast < 0.5) {
        acc += bgNear(ruv + vec2(-0.31, 0.85) * stepUv)
             + bgNear(ruv + vec2(0.31, -0.85) * stepUv);
        taps = 4.0;
      }
      col = mix(base, acc / taps, smoothstep(0.0, 0.72, rough));
    }
    if (uFast < 0.5 && bevel > 0.12 && uMat.w > 0.01) {
      vec2 split = outNormal * toUv * min(2.6, uMat.w * 0.14) * bevel;
      vec3 rSample = bgNear(ruv + split);
      vec3 bSample = bgNear(ruv - split);
      col += vec3(rSample.r - base.r, 0.0, bSample.b - base.b) * bevel * 0.55;
    }
    lum = dot(col, vec3(0.2126, 0.7152, 0.0722));
    // Пропускание: часть света — собственный оттенок стекла
    col = mix(uTint.rgb, col, uScatter.z);
  } else {
    col = uTint.rgb;
    lum = 0.25;
  }

  // Микротень неровностей: чуть меняет локальный контраст — матовая, «травлёная» фактура
  col *= 1.0 + (h - 0.5) * 0.28 * uMat.z * rough;

  // Сатиновая поверхность: широкое мягкое отражение сверху и по наклону неровностей; оно подсвечивается
  // светом фона (ярче над яркой материей), а не живёт само по себе
  float top = 1.0 - clamp(local.y / max(uSize.y, 1.0), 0.0, 1.0);
  float satin = uSurf.x * (0.55 * top * top + 0.45 * clamp(0.5 + n.y * 2.0, 0.0, 1.0)) * (0.25 + 1.3 * lum) * (0.3 + 0.9 * rough);
  col += vec3(satin);

  // Тонкая световая кромка внутри края, сверху сильнее
  float rim = smoothstep(-1.6, -0.2, d) * (0.45 + 0.55 * top);
  col += vec3(uSurf.y * rim * (0.35 + 1.2 * lum));

  // Защита контраста: под текстом стекло не бывает слишком светлым
  float L = dot(col, vec3(0.2126, 0.7152, 0.0722));
  float maxL = mix(1.0, 0.36, uSurf.w);
  col *= L > maxL ? maxL / L : 1.0;

  // Зерно стекла — вторично и слабее зерна фона
  if (uSurf.z > 0.0) {
    float grain = (hash12(phys + 17.0) + hash12(floor(phys * 0.65) - 12.0)) * 0.5 - 0.5;
    col += grain * uSurf.z * (0.4 + 0.6 * sqrt(clamp(lum, 0.0, 1.0)));
  }
  col = clamp(col, 0.0, 1.0);

  float alpha = (1.0 - smoothstep(-0.5, 0.5, d)) * uTint.a;
  fragColor = vec4(col * alpha, alpha);
}
