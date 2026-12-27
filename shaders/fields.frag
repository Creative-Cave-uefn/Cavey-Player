#version 460 core
#include <flutter/runtime_effect.glsl>

precision highp float;

// «Живой свет» (Living Optical Fields): одно непрерывное поле плотности цветовой материи.
// Три источника (анизотропные гауссовы массы с изгибом) + одно отрицательное поле («пустота»).
// Все шесть визуальных состояний — это разные значения этих uniform: морфинг между ними — интерполяция
// параметров на стороне Dart, а поле само плавно сливается и разделяется.
// Уровни: геометрия (поле) → внутренний цвет (OKLab) → оптика (рассеивание, дисперсия) → тон.
// Зерно — отдельный проход во всё разрешение (fields_grain.frag), стекло сэмплирует этот кадр без зерна.

uniform vec2 uSize;
uniform float uTime;
// Источник: A = центр x (в долях ширины, -0.5..0.5), центр y (-0.5..0.5), размер по длине, по ширине (в долях высоты)
//           B = угол, изгиб (складка), вес, цвет (0 — основной, 1 — второй)
uniform vec4 uA0;
uniform vec4 uB0;
uniform vec4 uA1;
uniform vec4 uB1;
uniform vec4 uA2;
uniform vec4 uB2;
uniform vec4 uVoid;   // центр x, y, радиус, сила
uniform vec4 uShape;  // амплитуда деформации, частота деформации, мягкость кромки, порог тела
uniform vec4 uOptic;  // атмосферное рассеивание, спектральная дисперсия, частота внутренних областей, их сила
uniform vec4 uTone;   // экспозиция, негативное пространство, спокойствие (профиль), свет в точке контакта
uniform vec4 uLight;  // смещение шума x, y (seed трека), направление рассеивания x, y
uniform vec4 uAudio;  // бас, середина, верха, общий уровень (уже сглаженные и ограниченные)
uniform vec4 uMask;   // защита интерфейса: снизу (плеер), слева (панель), сверху, сила
// Палитра в OKLab
uniform vec3 uBase;
uniform vec3 uShadow;
uniform vec3 uAmbient;
uniform vec3 uPrimary;
uniform vec3 uSecondary;
uniform vec3 uHighlight;
uniform vec3 uAccent;
uniform vec4 uCurve0;
uniform vec4 uCurve1;
uniform vec4 uCurve2;
uniform vec4 uMaterial; // focus, contrast, spread, real third hue strength
uniform vec4 uContentRect;
uniform float uContentStrength;
uniform float uDebug;
uniform sampler2D uNoise; // узлы шума: R — (x, y), G — (x + 1, y); см. lib/ui/fields/noise.dart

out vec4 fragColor;

float hash12(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

float vnoise(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
  vec2 at = fract((i + 0.5) / 256.0);
  vec2 ab = texture(uNoise, at).rg;
  vec2 cd = texture(uNoise, vec2(at.x, fract(at.y + 1.0 / 256.0))).rg;
  vec2 e = mix(ab, cd, u.y);
  return mix(e.x, e.y, u.x);
}

float fbm(vec2 p) {
  float v = 0.0;
  float a = 0.5;
  for (int i = 0; i < 3; i++) {
    v += a * vnoise(p);
    p = vec2(1.6 * p.x - 1.2 * p.y, 1.2 * p.x + 1.6 * p.y) + 3.7;
    a *= 0.5;
  }
  return v / 0.875;
}

vec3 oklabToLinear(vec3 c) {
  float l_ = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
  float m_ = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
  float s_ = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
  float l = l_ * l_ * l_;
  float m = m_ * m_ * m_;
  float s = s_ * s_ * s_;
  return max(vec3(
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), vec3(0.0));
}

// One exposure shoulder for all three channels. Unlike per-channel
// compression, this preserves linear RGB ratios at high light intensity.
vec3 colorShoulder(vec3 c) {
  float peak = max(c.r, max(c.g, c.b));
  return c * ((1.0 - exp(-peak)) / max(peak, 0.00001));
}

float aspect;

// Shared density, broad light and analytic local gradient.
vec4 source(vec2 q, vec4 A, vec4 B, vec4 C, float grow) {
  if (B.z <= 0.0001) return vec4(0.0);
  vec2 d = q - vec2(A.x * aspect, A.y);
  float c = cos(B.x), s = sin(B.x);
  mat2 rot = mat2(c, -s, s, c);
  d = rot * d;
  vec2 sz = max(A.zw * grow, vec2(0.002));
  float x = d.x / sz.x, x2 = x * x;
  float curve = clamp(C.x, 0.0, 1.0);
  float twist = clamp(C.y,-1.2,1.2);
  float denominator = 1.0 + x2;
  float center = sz.x * (B.y * x2 + twist * x * x2 / denominator);
  float slope = 2.0 * B.y * x + twist * x2 * (3.0 + x2) / (denominator * denominator);
  float residual = d.y - center;
  // Approximate normal distance to the continuous centerline. Width varies
  // along and across it, so the two sides can have different falloff.
  float normalScale = mix(1.0, inversesqrt(1.0 + slope*slope), curve);
  float taper = 1.0 + clamp(C.z,0.0,1.0) * (-0.55 + 1.15 * x2 / denominator);
  float side = 1.0 + clamp(C.w,-1.0,1.0) * 0.65 * residual / (abs(residual) + sz.y);
  float invWidth = normalScale / max(sz.y * taper * side, 0.002);
  float crossCoord = residual * invWidth;
  float longitudinal = mix(x2, x2*x2*0.35, curve);
  float density = max(B.z, 0.0) * exp(-longitudinal - crossCoord*crossCoord);
  vec2 localLight = rot * uLight.zw;
  float wideCross = crossCoord - localLight.y * 0.07 * invWidth;
  float wide = max(B.z, 0.0) * exp(-longitudinal*0.22 - wideCross*wideCross*0.23);
  float longGrad = mix(2.0*x, 1.4*x*x2, curve) / sz.x;
  // First-order gradient: variation of normalScale/width is intentionally
  // ignored. No extra evaluations of the warped field.
  vec2 lg = -density * vec2(longGrad - 2.0*crossCoord*slope*invWidth, 2.0*crossCoord*invWidth);
  return vec4(density, wide, c*lg.x - s*lg.y, s*lg.x + c*lg.y);
}

float pinch(float a, float b) {
  float s = a + b;
  float bal = 2.0 * sqrt(a * b) / max(s, 1e-4);
  return pow(bal, 5.0) * smoothstep(0.2, 0.7, s) * min(s, 1.2);
}

// Тело массы: кромка мягче или резче в разных местах — [soft] меняется по полю
float body(float D, float thr, float soft) {
  return smoothstep(thr - soft, thr + soft, D);
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  aspect = uSize.x / uSize.y;
  vec2 p = (frag - 0.5 * uSize) / uSize.y;
  vec2 uv = frag / uSize;
  float t = uTime;

  // Деформация пространства: два уровня шума, медленное течение. Seed трека — непрерывное смещение
  vec2 sp = p * uShape.y + uLight.xy;
  vec2 w1 = vec2(fbm(sp + vec2(0.0, t * 0.045)), fbm(sp + vec2(5.2, 1.3) - vec2(t * 0.038, 0.0))) - 0.5;
  vec2 q = p + w1 * uShape.x;
  vec2 w2 = vec2(vnoise(q * 3.1 + vec2(t * 0.06, 2.0)), vnoise(q * 3.1 + vec2(7.0, -t * 0.05))) - 0.5;
  q += w2 * uShape.x * 0.28 * (1.0 + 0.6 * uAudio.y);

  // Бас чуть раздувает массы, середина добавляет кривизны — 10–20% движения, остальное автономно
  float grow = 1.0 + 0.07 * uAudio.x;
  vec4 B0 = uB0;
  vec4 B1 = uB1;
  vec4 B2 = uB2;
  float bendK = 1.0 + 0.3 * uAudio.y;
  B0.y *= bendK;
  B1.y *= bendK;
  B2.y *= bendK;

  vec4 a0 = source(q, uA0, B0, uCurve0, grow);
  vec4 a1 = source(q, uA1, B1, uCurve1, grow);
  vec4 a2 = source(q, uA2, B2, uCurve2, grow);
  float d0 = a0.x, d1 = a1.x, d2 = a2.x;
  vec4 sumField = a0 + a1 + a2;
  float D = sumField.x, Dw = sumField.y;
  vec2 grad = sumField.zw;
  float curveAmount = clamp(dot(vec3(d0,d1,d2), vec3(uCurve0.x,uCurve1.x,uCurve2.x)) / max(D,0.0001),0.0,1.0);

  // Пустота: отрицательное поле с рваной (по шуму) границей вытесняет материю
  vec2 vd = q - vec2(uVoid.x * aspect, uVoid.y);
  float vr = max(uVoid.z, 0.01) * (0.85 + 0.3 * fbm(q * 2.2 + 11.0));
  float vk = clamp(uVoid.w,0.0,1.0) * exp(-dot(vd, vd) / (vr * vr));
  // Product rule; local void radius is treated as constant for this approximation.
  grad = grad * (1.0 - vk) + D * vk * 2.0 * vd / (vr * vr);
  D *= 1.0 - vk;
  Dw *= 1.0 - 0.8 * vk;

  // Какой массе принадлежит точка — от этого её основной цвет
  float mixv = (d0 * B0.w + d1 * B1.w + d2 * B2.w) / max(d0 + d1 + d2, 1e-4);
  // Контакт: светлее там, где две массы перекрываются (геометрическое среднее велико только в зоне касания)
  // Точка сжатия: только там, где две массы равны по силе (на «талии» между ними), а не вдоль всего перекрытия
  float con = max(max(pinch(d0, d1), pinch(d0, d2)), pinch(d1, d2));
  con *= 1.0 - vk;

  float n1 = vnoise(q * 2.3 + 17.0 + t * 0.02);
  float n2 = vnoise(q * 1.4 - 4.0 - t * 0.015);
  float n3 = vnoise(q * 1.9 + 31.0);

  float thr = uShape.w;
  float side = clamp((Dw - D) * 1.6, 0.0, 1.0);
  float gmag = length(grad);
  vec2 normal = grad / max(gmag, 0.001);
  float lightFacing = clamp(dot(normal, uLight.zw / max(length(uLight.zw), 0.001)),-1.0,1.0);
  float focus = smoothstep(0.3, 0.8, n1) * (0.25 + 0.75 * smoothstep(0.25, 1.5, gmag));
  focus = clamp(focus * (0.35 + 0.9*uMaterial.x) + 0.35 * con, 0.0, 1.0);
  float directional = 0.5 + 0.5 * lightFacing;
  float materialSpread = clamp(uMaterial.z,0.0,1.0);
  float soft = max(0.006, uShape.z * mix(1.0, 0.32, focus) * (0.65 + 1.35 * side) * mix(0.70,1.45,directional*materialSpread));
  float cG = body(D, thr, soft);
  float spectralMask = focus * smoothstep(0.08, 0.65, abs(lightFacing)) * smoothstep(0.30, 0.75, n2);
  // First-order spatial displacement: no repeat evaluation of the expensive field.
  float disp = min(soft * 0.8, uOptic.y * 0.012 * gmag * spectralMask);
  float cR = body(D + disp * lightFacing, thr, soft);
  float cB = body(D - disp * lightFacing, thr, soft);
  float x = clamp((D - thr) / max(1.15 - thr, 0.05), 0.0, 1.0);
  vec2 chroma = q + vec2(n1 - 0.5, n2 - 0.5) * 0.36;
  float phase = chroma.x * 2.7 + chroma.y * 1.8 + (n3 - 0.5) * 2.4 + t * 0.025;
  float chromaticField = 0.5 + 0.5 * sin(phase * (0.7 + 0.18 * uOptic.z));
  float imask = clamp(uOptic.w, 0.0, 1.0);
  float xs = mix(x, smoothstep(0.12, 0.88, chromaticField), imask * 0.72);
  float illumination = smoothstep(0.20, 0.85, n1 * 0.58 + n2 * 0.42);

  // Цвет в OKLab. Оттенок массы (основной или второй) с лёгким дрейфом по полю; соседние вложенные
  // области чередуют цвета палитры — цвет появляется, уходит и возвращается внутри одной формы
  // Preserve actual cover hues in spatial regions. Only a narrow
  // continuous transition mixes them, avoiding a screen-wide third hue.
  // A continuous curve may have only one strong density source. Its
  // internal color field can still reveal the second observed cover hue.
  float colorFieldWeight = mix(0.22 + 0.27*imask, 0.62 + 0.24*imask, curveAmount);
  float colorCoord = mix(mixv, chromaticField, colorFieldWeight);
  float own = smoothstep(0.43, 0.57, colorCoord);
  vec3 hue = mix(uPrimary, uSecondary, own);
  float third = uMaterial.w * smoothstep(0.76,0.90,n3) * smoothstep(0.17,0.42,D);
  hue = mix(hue,uAccent,third);
  float localTone = mix(xs, xs*xs*(3.0-2.0*xs), uMaterial.y);
  // Light intensity is independent of material chromaticity.
  vec3 hueLin = oklabToLinear(hue);
  float huePeak = max(hueLin.r, max(hueLin.g,hueLin.b));
  float vivid = smoothstep(0.025,0.12,max(length(uPrimary.yz),length(uSecondary.yz)));
  float shadowScale = clamp(uShadow.x / max(hue.x,0.05),0.0,1.0);
  shadowScale = shadowScale*shadowScale*shadowScale;
  float tone = smoothstep(0.0,0.75,localTone);
  vec3 colorBody = hueLin * mix(shadowScale, 1.0, tone) * (0.65+0.65*illumination);
  // Keep the gentle neutral highlight behaviour for monochrome artwork.
  vec3 neutralHighlight = vec3(uHighlight.x, hue.yz*0.24);
  vec3 neutralBody = mix(vec3(uShadow.x,hue.yz*0.48),hue,tone);
  neutralBody = mix(neutralBody,neutralHighlight,illumination*0.32);
  vec3 bodyLin = mix(oklabToLinear(neutralBody),colorBody,vivid);
  vec3 colorHi = hueLin * (0.68 / max(huePeak,0.001));
  vec3 hi = mix(oklabToLinear(neutralHighlight),colorHi,vivid);

  vec3 col = oklabToLinear(uBase);
  // Атмосфера: свет вокруг масс, быстро растворяется в негативном пространстве
  float atmos = pow(clamp(Dw, 0.0, 2.0), 2.2) * uOptic.x * (0.35 + 0.8 * n2) * smoothstep(uTone.y + 0.1, uTone.y + 0.7, Dw);
  float ambientScale = clamp(uAmbient.x / max(hue.x,0.05),0.0,1.0);
  vec3 ambLin = mix(oklabToLinear(vec3(uAmbient.x,hue.yz*0.65)),
      hueLin*ambientScale*ambientScale*ambientScale,vivid);
  col += ambLin * atmos * 0.22;
  // Свет за кромкой: тело светит наружу и гаснет к черноте (рассеивание, а не обводка)
  // Хвост света берёт цвет окружения палитры: у тёплых оттенков он уведён к красному, поэтому
  // оранжевое не гаснет через коричневое
  float halo = pow(smoothstep(thr * 0.30, thr, D), 2.0) * (1.0 - cG);
  halo *= mix(1.0,0.20 + 0.80*directional,materialSpread);
  col += mix(ambLin * 1.6, hueLin, 0.35) * halo * (0.16 + 0.32 * side) * uOptic.x;
  // Само тело: каналы с разными порогами дают хроматическое разделение там, где включена дисперсия
  vec3 cov = vec3(cR, cG, cB);
  // A curve emits continuously across its profile instead of a filled flat disk.
  vec3 energy = max(vec3(D + disp*lightFacing,D,D - disp*lightFacing),vec3(0.0));
  energy = energy / (vec3(0.55) + energy);
  cov = mix(cov,energy,curveAmount*0.80);
  col += bodyLin * cov * (0.45 + 0.75 * illumination + 0.35 * xs);
  // Локальные световые максимумы: зона контакта и самые плотные ядра
  float contactEnergy = pow(clamp(con,0.0,1.2),2.2)*uTone.w*0.32*(0.6+0.8*n1);
  contactEnergy = mix(contactEnergy,min(contactEnergy,0.34),vivid);
  col += hi * contactEnergy * cG;
  col += hi * pow(illumination,3.0) * mix(0.24,0.13,vivid) * cG * (1.0+0.5*uAudio.z);
  // Спектральный акцент — только там, где каналы разошлись
  float fringe = abs(cR - cB);
  float ridge = mix(exp(-abs(D-thr)/max(soft*0.48,0.006)), pow(clamp(D/1.2,0.0,1.0),3.0),curveAmount);
  float edgeLight = smoothstep(0.08,0.78,directional) * illumination;
  col += hi * ridge * focus * edgeLight * 0.20;
  vec3 fringeColor = mix(hi,oklabToLinear(uAccent),mix(1.0,0.16+0.55*uMaterial.w,vivid));
  col += fringeColor * fringe * edgeLight * 0.22;
  // Neutral specular glints are exceptional, local details, not a light wash.
  col += vec3(0.55) * vivid * pow(clamp(focus*edgeLight,0.0,1.0),5.0) * ridge * 0.035;

  // Экспозиция: общий уровень звука добавляет света, профиль экрана убавляет
  float expo = uTone.x * (1.0 + 0.12 * uAudio.w) * (1.0 - 0.45 * uTone.z);
  // Защита интерфейса: под плеером, у панели слева и под шапкой свет ограничен
  float m = max(max(smoothstep(1.0 - max(uMask.x, 0.001), 1.0, uv.y) * step(0.001, uMask.x), (1.0 - smoothstep(0.0, max(uMask.y, 0.001), uv.x)) * step(0.001, uMask.y)),
                (1.0 - smoothstep(0.0, max(uMask.z, 0.001), uv.y)) * step(0.001, uMask.z));
  vec2 contentDistance = abs(uv-uContentRect.xy) / max(uContentRect.zw,vec2(.01));
  float contentMask = 1.0-smoothstep(.55,1.0,max(contentDistance.x,contentDistance.y));
  // Reduce local light, not the entire composition; the profile interpolates.
  expo *= (1.0 - uMask.w * m) * (1.0 - uContentStrength*contentMask);
  if (uDebug > 0.5) {
    float diagnostic = uDebug < 1.5 ? D/(D+.5) : uDebug < 2.5 ? focus*cG : uDebug < 3.5 ? min(1.0,fringe*8.0) : max(m*uMask.w,contentMask*uContentStrength);
    fragColor = vec4(vec3(clamp(diagnostic,0.0,1.0)),1.0);
    return;
  }
  col = max(col * max(expo,0.0),vec3(0.0));
  // Compress intensity without independently driving every channel to white.
  col = colorShoulder(col);
  // Виньетка — глубина и фокус
  vec2 vp = p / vec2(aspect, 1.0);
  col *= 1.0 - 0.38 * smoothstep(0.32, 0.78, length(vp * vec2(1.0, 1.15)));

  col = mix(12.92 * col, 1.055 * pow(max(col, vec3(0.0)), vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), col));
  col += (hash12(frag) - 0.5) / 255.0;
  fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}
