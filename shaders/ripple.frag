#version 320 es
precision highp float;

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uTime;

out vec4 fragColor;

float hash(vec2 p) {
  return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453123);
}

float noise(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  vec2 u = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash(i + vec2(0.0, 0.0)), hash(i + vec2(1.0, 0.0)), u.x),
             mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x),
             u.y);
}

float fbm(vec2 p) {
  float v = 0.0;
  float a = 0.5;
  mat2 rot = mat2(0.8, 0.6, -0.6, 0.8);
  for (int i = 0; i < 5; i++) {
    v += a * noise(p);
    p = rot * p * 2.0;
    a *= 0.5;
  }
  return v;
}

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  vec2 p = uv;
  p.x *= uSize.x / uSize.y;

  float t = uTime * 0.06;

  vec2 q = vec2(fbm(p * 1.6 + vec2(0.0, t * 1.7)),
                fbm(p * 1.6 + vec2(5.2, 1.3) - t * 1.3));
  vec2 r = vec2(fbm(p * 1.6 + 2.0 * q + vec2(1.7, 9.2) + 0.15 * t),
                fbm(p * 1.6 + 2.0 * q + vec2(8.3, 2.8) - 0.12 * t));
  float f = fbm(p * 1.6 + 2.5 * r);

  vec3 deep = vec3(0.012, 0.020, 0.070);
  vec3 base = vec3(0.035, 0.070, 0.200);
  vec3 mid = vec3(0.105, 0.220, 0.470);
  vec3 teal = vec3(0.070, 0.400, 0.470);
  vec3 hi = vec3(0.620, 0.780, 0.960);

  vec3 col = mix(deep, base, smoothstep(0.05, 0.55, f));
  col = mix(col, mid, smoothstep(0.45, 0.78, length(q) * 0.9));
  col = mix(col, teal, smoothstep(0.55, 0.95, r.y * 0.85));

  float ridge = pow(smoothstep(0.55, 0.95, f), 3.0);
  col += hi * ridge * 0.55;

  float vig = smoothstep(1.25, 0.35, length(uv - 0.5) * 1.4);
  col *= mix(0.72, 1.0, vig);

  fragColor = vec4(col, 1.0);
}
