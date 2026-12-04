#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Fond « plis de verre » : crêtes lumineuses qui dérivent lentement sur un fond sombre, aux couleurs du Grand Prix.
[[ stitchable ]] half4 glassFold(float2 position, half4 current, float2 size, float time, half4 colA, half4 colB) {
    float2 uv = position / size.y * 1.7;               // unités = hauteur d'écran, pas de déformation
    float t = time * 0.07;
    float v = 0.0;
    for (int i = 0; i < 4; i++) {
        float f = float(i);
        float a = sin(uv.x * (1.6 + f * 0.7) + uv.y * (1.1 + f * 0.5) + t * (1.0 + f * 0.4) + f * 1.7);
        float b = sin(uv.y * (2.2 + f * 0.6) - uv.x * 0.8 + t * (0.8 + f * 0.3) + f * 2.3);
        v += a * b / (1.0 + f);
    }
    v = v * 0.5 + 0.5;
    float ridge = pow(1.0 - abs(v * 2.0 - 1.0), 6.0);   // fines arêtes claires
    float body = smoothstep(0.25, 0.95, v);
    float depth = 1.0 - 0.55 * (position.y / size.y);   // plus clair en haut, sous la carte principale
    half3 dark = mix(colA.rgb * 0.03h, colB.rgb * 0.24h, half(body * body));
    half3 glint = mix(colA.rgb, half3(1.0h), 0.45h) * half(ridge * 0.30);
    half3 colour = (dark + glint) * half(0.55 + 0.45 * depth);
    return half4(colour, 1.0h);
}

// MARK: - Carte topographique

static float topoHash(float3 p) {
    p = fract(p * 0.3183099 + 0.1); p *= 17.0;
    return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}
static float topoNoise(float3 x) {
    float3 i = floor(x), f = fract(x);
    f = f * f * (3.0 - 2.0 * f);
    float a = mix(mix(topoHash(i), topoHash(i + float3(1, 0, 0)), f.x), mix(topoHash(i + float3(0, 1, 0)), topoHash(i + float3(1, 1, 0)), f.x), f.y);
    float b = mix(mix(topoHash(i + float3(0, 0, 1)), topoHash(i + float3(1, 0, 1)), f.x), mix(topoHash(i + float3(0, 1, 1)), topoHash(i + float3(1, 1, 1)), f.x), f.y);
    return mix(a, b, f.z);
}
/// Relief (en niveaux de courbes) au point p (unités = hauteur d'écran) : bruit 3D dont la 3e dimension est le temps, donc des sommets
/// naissent, fusionnent (le « 8 ») et se séparent tout seuls. Les touchers (x, y, départ, force) ne font que déformer les courbes.
static float topoHeight(float2 p, float2 size, float z, float time, float levels, device const float *touch, int touches) {
    float zl = z;
    // Un toucher ne crée ni ne supprime de relief : il déplace seulement le point d'échantillonnage (les courbes ondulent).
    float2 warp = float2(0.0);
    for (int i = 0; i < touches; i++) {
        float4 tc = float4(touch[i * 4], touch[i * 4 + 1], touch[i * 4 + 2], touch[i * 4 + 3]);
        float age = time - tc.z;
        if (tc.w <= 0.0 || age < 0.0 || age > 6.0) continue;
        float2 v = p - tc.xy / size.y;
        float d = max(length(v), 1e-4);
        warp += (v / d) * tc.w * 0.012 * sin(d * 30.0 - age * 6.0) * exp(-d * 4.0) * exp(-age / 1.4) * smoothstep(0.0, 0.25, age);
    }
    p += warp;
    float2x2 rot = float2x2(0.80, -0.60, 0.60, 0.80);
    float2 q = p * 2.1;
    float s = 0.0, a = 0.55;
    for (int o = 0; o < 3; o++) {
        s += a * topoNoise(float3(q, zl * (1.0 + 0.35 * float(o))));
        q = rot * q * 2.03 + 11.7; a *= 0.5;
    }
    return (s - 0.1) * levels / 0.9;
}

[[ stitchable ]] half4 topoMap(float2 position, half4 current, float2 size, float time, half4 colA, half4 colB,
                               float speed, float levels, device const float *touch, int count) {
    float2 p = position / size.y;
    float z = time * 0.045 * speed;
    float v = topoHeight(p, size, z, time, levels, touch, count / 4);
    float2 e = float2(1.0, 0.0) / size.y;
    float gx = topoHeight(p + e.xy, size, z, time, levels, touch, count / 4) - v;
    float gy = topoHeight(p + e.yx, size, z, time, levels, touch, count / 4) - v;
    float grad = max(length(float2(gx, gy)), 1e-4);          // variation par point écran
    float nearest = round(v);
    float dpx = abs(v - nearest) / grad;                     // distance à la courbe, en points
    bool index = fmod(fabs(nearest), 5.0) < 0.5;
    float w = index ? 1.35 : 0.8;
    float line = 1.0 - smoothstep(w - 0.6, w + 0.6, dpx);
    float elev = clamp(v / levels, 0.0, 1.0);
    float3 ca = float3(colA.rgb), cb = float3(colB.rgb);
    float3 bg = mix(ca * 0.14, cb * 0.28, elev * 0.8 + 0.1 * (1.0 - position.y / size.y));
    float3 ink = mix(cb, float3(1.0), 0.55) * (0.6 + 0.4 * elev) * (index ? 1.0 : 0.7);
    return half4(half3(mix(bg, ink, line)), 1.0h);
}
