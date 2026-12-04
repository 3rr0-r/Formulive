#include <metal_stdlib>
#include <RealityKit/RealityKit.h>
using namespace metal;

static float windowHash(float3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.zyx + 31.32);
    return fract((p.x + p.y) * p.z);
}

/// Bâtiments éclairés par le soleil, avec des fenêtres allumées la nuit.
/// uv0 : case de la palette de teintes. uv1 : position sur le mur en mètres (le long, en hauteur).
/// Couleur de sommet : largeur et hauteur du mur divisées par 1024 (zéro sur les toits), puis la nature
/// de la surface d'un monument : 0 mate, 1 vitre, 2 surface lumineuse la nuit.
/// custom_parameter.x : intensité des fenêtres, 0 le jour.
[[visible]]
void m3dBuildingSurface(realitykit::surface_parameters params) {
    auto surface = params.surface();
    constexpr sampler tints(filter::nearest, address::clamp_to_edge);
    half3 tint = params.textures().base_color().sample(tints, params.geometry().uv0()).rgb;
    surface.set_base_color(tint * half3(params.material_constants().base_color_tint()));
    float kind = params.geometry().color().z;
    bool glass = kind > 0.5 && kind < 1.5;
    surface.set_roughness(glass ? 0.15h : 1.0h);
    surface.set_specular(glass ? 0.5h : 0.0h);
    surface.set_metallic(0.0h);
    surface.set_opacity(params.material_constants().opacity_scale());

    float glow = params.uniforms().custom_parameter().x;
    float2 at = params.geometry().uv1();
    float2 wall = float2(params.geometry().color().xy) * 1024.0;
    if (glow <= 0.0) return;
    if (kind > 1.5) {
        surface.set_emissive_color(half3(float3(tint) * glow * 0.9));
        return;
    }
    // Une fenêtre par case de 3,6 × 3,4 m ; marge aux bords, au sol et sous le toit.
    // Vitrage d'un monument : le rectangle entier est découpé en carreaux, sans marge.
    float2 cell = float2(3.6, 3.4), pane = float2(0.44, 0.40), margin = float2(1.2, 1.4);
    float2 usable = wall - 2.0 * margin;
    float2 count = floor(usable / cell);
    if (glass) {
        if (wall.x < 0.1 || wall.y < 0.1) return;
        count = max(floor(wall / cell + 0.5), float2(1.0));
        cell = wall / count; usable = wall; margin = float2(0.0); pane = float2(0.82, 0.62);
    }
    if (count.x < 1.0 || count.y < 1.0) return;

    float2 inside = at - margin - (usable - count * cell) * 0.5;
    float2 index = floor(inside / cell);
    if (any(index < 0.0) || any(index >= count)) return;

    float3 normal = params.geometry().normal();
    float seed = floor(wall.x * 7.0) + floor(wall.y * 3.0) * 19.0 + floor(normal.x * 8.0) * 53.0 + floor(normal.z * 8.0) * 131.0;
    // Chaque mur a sa propre part de fenêtres allumées : certains restent presque noirs.
    float share = 0.06 + 0.40 * windowHash(float3(seed, 3.0, 7.0));
    float choice = windowHash(float3(index, seed));
    float tone = windowHash(float3(index.yx + 17.0, seed));
    float3 colour = tone < 0.78 ? float3(1.0, 0.72, 0.38) : float3(0.72, 0.84, 1.0);
    float level = choice < share ? 0.45 + 0.55 * windowHash(float3(seed, index + 5.0)) : 0.0;

    float2 local = fract(inside / cell) - 0.5;
    float2 blur = max(fwidth(at) / cell, float2(0.001));
    float2 edge = 1.0 - smoothstep(pane * 0.5 - blur, pane * 0.5 + blur, abs(local));
    float sharp = edge.x * edge.y * level;
    // De loin, une fenêtre est plus petite qu'un pixel : on passe à la moyenne du mur pour éviter le scintillement.
    float far = saturate((max(blur.x, blur.y) - 0.30) / 0.50);
    float average = share * 0.72 * pane.x * pane.y;
    float3 light = mix(colour * sharp, float3(1.0, 0.75, 0.45) * average, far);
    surface.set_emissive_color(half3(light * glow * 1.35));
}
