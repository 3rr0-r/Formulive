#include <metal_stdlib>
#include <RealityKit/RealityKit.h>
using namespace metal;

// Mêmes portées que M3DWaterField.
constant float waterShoreRange = 64.0;
constant float waterBeachRange = 200.0;
/// Hauteur des berges et des quais au-dessus de l'eau, en mètres.
constant float waterBankDepth = 5.0;

struct WaterField { float shore; float beach; float sea; float built; };

// Mêmes portées que M3DRoadField.
constant float roadEdgeRange = 32.0;
constant float roadMarkingRange = 8.0;

struct RoadField { float asphalt; float path; float marking; float texel; };
/// Gris des routes du fond de carte (blanc 0,14 en sRGB).
constant float3 quietRoad = float3(0.0175);

static RoadField roadField(texture2d<half> data, float2 at, float3 frame) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(at.x - frame.x, -at.y - frame.y) * frame.z + 0.5;
    uv.y = 1.0 - uv.y;
    float3 c = (float3(data.sample(smooth, uv, level(0.0)).rgb) - 0.5) * 2.0;
    float3 d = c * abs(c);
    return { d.r * roadEdgeRange, d.g * roadEdgeRange, d.b * roadMarkingRange,
             1.0 / (frame.z * float(data.get_width())) };
}

/// `at` : (est, sud) en mètres, le repère du maillage du sol. `frame` : centre est, centre nord, 1 / diamètre.
static WaterField waterField(texture2d<half> data, float2 at, float3 frame) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float2 uv = float2(at.x - frame.x, -at.y - frame.y) * frame.z + 0.5;
    uv.y = 1.0 - uv.y;
    // Niveau fixe : les lectures décalées de la berge ne doivent pas changer de mip.
    float4 t = float4(data.sample(smooth, uv, level(0.0)));
    float c = (t.r - 0.5) * 2.0;
    // Bleu : 1 = mer, 0,5 = berge construite, 0 = berge naturelle. La mer garde ses rives dures.
    return { c * abs(c) * waterShoreRange, t.g * t.g * waterBeachRange,
             saturate(t.b * 2.0 - 1.0), saturate(t.b * 2.0) };
}

static float waterHash(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

/// Bruit de valeur et sa pente.
static float3 waterNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    // Raccord de degré 5 : la pente reste lisse, sans trame carrée dans les reflets.
    float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0), du = 30.0 * f * f * (f * (f - 2.0) + 1.0);
    float a = waterHash(i), b = waterHash(i + float2(1, 0)), c = waterHash(i + float2(0, 1)), d = waterHash(i + float2(1, 1));
    float k = a - b - c + d;
    return float3(a + (b - a) * u.x + (c - a) * u.y + k * u.x * u.y,
                  du * float2(b - a + k * u.y, c - a + k * u.x));
}

/// Pente de la surface (selon est et sud). Les rides plus fines qu'un pixel s'effacent : pas de scintillement au loin.
static float2 waterSlope(float2 at, float time, float footprint, float sea) {
    // Les deux dernières tailles n'apparaissent que de près.
    const float lengths[6] = { 70.0, 23.0, 9.0, 3.6, 1.35, 0.5 };
    const float2 drift[6] = { float2(0.9, 0.4), float2(-0.5, 0.8), float2(0.7, -0.7), float2(-0.9, -0.3),
                              float2(0.2, 0.98), float2(0.98, -0.2) };
    float2 slope = 0.0;
    // Chaque taille a sa trame tournée (37° de plus à chaque fois) : aucune direction de grille ne ressort.
    float2 turn = float2(1.0, 0.0);
    for (int i = 0; i < 6; i++) {
        turn = float2(turn.x * 0.7986 - turn.y * 0.6018, turn.x * 0.6018 + turn.y * 0.7986);
        float fade = saturate(1.4 - footprint * 3.0 / lengths[i]);
        float steep = i == 0 ? 0.07 * sea : i < 4 ? 0.075 + 0.035 * sea : i == 4 ? 0.05 : 0.035;
        if (fade <= 0.0 || steep <= 0.0) continue;
        float speed = 0.35 * sqrt(lengths[i]) + (i < 4 ? 0.6 : 0.1);
        float2 p = (at - drift[i] * speed * time) / lengths[i];
        float3 n = waterNoise(float2(turn.x * p.x - turn.y * p.y, turn.y * p.x + turn.x * p.y));
        // Pente ramenée dans le repère du sol.
        slope += float2(turn.x * n.y + turn.y * n.z, -turn.y * n.y + turn.x * n.z) * steep * fade;
    }
    return slope;
}

/// Sol des circuits avec de l'eau. uv0 : peinture du sol. custom : texture de distances.
/// custom_parameter : centre est, centre nord, 1 / diamètre, intensité (0 = vue à plat).
static void groundWater(realitykit::surface_parameters params, bool lit) {
    auto surface = params.surface();
    constexpr sampler paint(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
    float2 uv = params.geometry().uv0();
    uv.y = 1.0 - uv.y;
    float3 ground = float3(params.textures().base_color().sample(paint, uv).rgb)
        * float3(params.material_constants().base_color_tint());
    float4 frame = params.uniforms().custom_parameter();
    float3 position = params.geometry().model_position();
    float2 at = position.xz;
    float time = params.uniforms().time();
    float footprint = max(length(dfdx(at)), length(dfdy(at)));
    texture2d<half> data = params.textures().custom();
    WaterField here = waterField(data, at, frame.xyz);

    float3 colour = ground;
    float3 normal = float3(0.0, 0.0, 1.0);   // repère tangent : est, nord, haut
    float roughness = 1.0, specular = 0.0, water = 0.0, foam = 0.0;
    float lampStep = floor(frame.w / 16.0 + 0.001);
    float strength = (frame.w - 16.0 * lampStep) / 12.0;
    float lamps = lampStep / 32.0;
    RoadField road = roadField(params.textures().roughness(), at, frame.xyz);
    float3 glow = 0.0;
    // Routes redessinées là où la texture est assez fine ; au loin, la peinture du sol suffit.
    float fine = saturate((1.2 - road.texel) * 2.0);
    if (fine > 0.0 && strength > 0.0) {
        float edge = max(footprint * 0.6, road.texel * 0.3);
        float close = saturate(1.4 - footprint * 2.8);
        float asphalt = smoothstep(-edge, edge, road.asphalt);
        float verge = (1.0 - smoothstep(1.6 - edge, 1.6 + edge, -road.asphalt)) * (1.0 - asphalt);
        float patch = waterNoise(at / 13.0).x;
        float grain = close > 0.0 ? close * (waterNoise(at / 0.45).x - 0.5) : 0.0;
        float3 tarmac = float3(0.021, 0.024, 0.031) * (0.86 + 0.28 * patch + 0.45 * grain);
        float3 built = mix(ground, float3(0.052, 0.049, 0.044) * (1.0 + 0.4 * grain), verge * 0.85);
        built = mix(built, tarmac, asphalt);
        // Bordure claire juste à l'intérieur de la chaussée.
        float kerb = asphalt * (1.0 - smoothstep(0.35 - edge, 0.35 + edge, road.asphalt));
        built = mix(built, float3(0.115, 0.110, 0.100), kerb * saturate(1.5 - footprint * 1.6));
        float dash = smoothstep(-0.14 - edge, -0.14 + edge, road.marking) * asphalt * saturate(1.4 - footprint * 3.0);
        built = mix(built, float3(0.40, 0.40, 0.37), dash);
        // Canal vert plein : sol de piste réel affiché, les routes gardent le gris sombre du fond de carte.
        if (road.path > 16.0) built = mix(ground, quietRoad * (0.94 + 0.2 * grain), asphalt);
        ground = mix(ground, built, fine * strength);
        colour = ground;
    }
    if (lamps > 0.0) {
        // Distance à la voie la plus proche : les lumières se rejoignent sans jamais se soustraire ni se doubler.
        float reach = saturate((road.asphalt + 9.0) / 10.0);
        float uneven = 0.82 + 0.36 * waterNoise(at / 24.0).x;
        glow = float3(1.0, 0.72, 0.42) * (reach * reach) * uneven * lamps * 0.05;
    }
    float3 toEye = normalize(params.geometry().view_direction());
    if (toEye.y < 0.0) toEye = -toEye;

    if (strength > 0.0 && here.shore > -90.0) {
        float beachHere = saturate(1.0 - (here.beach - 6.0) / 30.0);
        float soft = max(footprint * 0.7, 0.6);
        water = smoothstep(-soft, soft, here.shore);

        // Terre : sable des plages, ou margelle claire en haut des berges.
        float3 land = ground;
        float sand = (1.0 - smoothstep(0.0, 5.0, here.beach)) * smoothstep(-80.0, -45.0, here.shore);
        // 1 de près, 0 quand un pixel couvre plus d'un demi-mètre.
        float close = saturate(1.4 - footprint * 2.8);
        float grain = 0.88 + 0.24 * waterNoise(at / 2.2).x + close * 0.2 * (waterNoise(at / 0.35).x - 0.5);
        float wet = smoothstep(-11.0, -2.0, here.shore);
        land = mix(land, mix(float3(0.17, 0.125, 0.07), float3(0.07, 0.052, 0.032), wet) * grain, sand);
        float coping = smoothstep(-4.5, -2.5, here.shore) * (1.0 - smoothstep(-soft, soft, here.shore));
        land = mix(land, float3(0.075, 0.072, 0.066), coping * (1.0 - beachHere) * here.built * 0.85);
        // Berge naturelle : un liseré de végétation humide à la place de la margelle.
        float reeds = coping * (1.0 - beachHere) * (1.0 - here.built);
        land = mix(land, float3(0.014, 0.021, 0.011) * grain, reeds * 0.8);

        // Plage : la vague monte puis se retire sur le sable.
        float surge = 0.5 + 0.5 * sin(time * 0.85 + 6.2832 * waterNoise(at / 55.0).x);
        float reach = 2.0 + 9.0 * surge * surge;
        float inland = -here.shore;
        float swash = beachHere * (1.0 - smoothstep(reach - 1.2, reach, inland)) * step(0.0, inland);
        land = mix(land, float3(0.045, 0.12, 0.12), swash * 0.55);
        float lip = beachHere * exp(-pow((inland - reach + 0.8) / 0.9, 2.0)) * step(0.0, inland);

        // Eau : elle est plus basse que le sol. Le rayon descend jusqu'à son niveau ; s'il sort de l'eau avant,
        // il frappe la paroi de la berge d'en face.
        // Une berge naturelle descend à peine : pas de mur visible.
        float depth = waterBankDepth * (1.0 - beachHere) * mix(0.1, 1.0, here.built);
        float2 drop = -toEye.xz / max(toEye.y, 0.3) * depth;
        float2 surfaceAt = at + drop;
        float wall = 0.0, hit = 1.0;
        if (water > 0.0 && depth > 0.2) {
            float previous = here.shore;
            for (int i = 1; i <= 8; i++) {
                float f = float(i) / 8.0;
                float shore = waterField(data, at + drop * f, frame.xyz).shore;
                if (shore < 0.0) {
                    hit = f - 0.125 * saturate(-shore / max(previous - shore, 0.001));
                    wall = 1.0;
                    break;
                }
                previous = shore;
            }
        }
        WaterField below = waterField(data, surfaceAt, frame.xyz);
        float sea = below.sea;
        float beach = saturate(1.0 - (below.beach - 10.0) / 40.0);

        float2 slope = waterSlope(surfaceAt, time, footprint, sea);
        float shallow = beach * (1.0 - smoothstep(0.0, 50.0, below.shore));
        float3 liquid = mix(float3(0.0045, 0.022, 0.042), float3(0.006, 0.030, 0.055), sea);
        liquid = mix(liquid, float3(0.035, 0.15, 0.135), shallow);
        liquid *= 0.82 + 0.36 * waterNoise((surfaceAt + time * float2(1.3, 0.6)) / 120.0).x;
        // Ombre de la berge au pied du mur.
        liquid *= mix(1.0, mix(0.35, 1.0, smoothstep(0.0, 14.0, below.shore)), 1.0 - beach);

        // Rouleaux d'écume qui avancent vers la plage.
        float ragged = waterNoise(surfaceAt / 11.0 + time * float2(0.05, -0.04)).x;
        float phase = fract((below.shore + time * 3.2 + 9.0 * waterNoise(surfaceAt / 47.0).x) / 19.0);
        float front = smoothstep(0.0, 0.07, phase) * (1.0 - smoothstep(0.07, 0.42, phase));
        float surf = beach * front * (1.0 - smoothstep(12.0, 55.0, below.shore)) * smoothstep(0.25, 0.7, ragged);
        // Clapot blanc contre les côtes rocheuses et les digues de mer.
        float lap = sea * (1.0 - beach) * (1.0 - smoothstep(0.3, 2.8, below.shore))
            * smoothstep(0.55, 0.85, waterNoise(surfaceAt / 3.5 + time * float2(0.18, 0.11)).x);
        foam = saturate(max(surf, lap * 0.3)) * water * (1.0 - wall);
        // De près, l'écume se déchire en bulles et filets au lieu de former des pâtés.
        float lace = close > 0.0 ? waterNoise(surfaceAt / 0.8 + time * float2(0.35, 0.2)).x * 0.65
            + waterNoise(surfaceAt / 0.3 - time * float2(0.25, 0.4)).x * 0.35 : 0.5;
        foam *= mix(1.0, 1.5 * smoothstep(0.25, 0.75, lace), close);

        // Éclairée par la scène, l'eau doit rester plus sombre que sa teinte à plat : la nuit, la ville domine.
        float3 wet3 = lit ? liquid * float3(0.45, 0.5, 0.55) : liquid;
        float3 wetNormal = normalize(float3(-slope.x, slope.y, 1.0));
        if (wall > 0.5) {
            // Paroi : pierre sombre, assises horizontales, liseré humide au niveau de l'eau ; orientée vers l'eau.
            float2 impact = at + drop * hit;
            float course = 0.85 + 0.15 * step(0.18, fract(hit * depth / 1.25));
            wet3 = mix(float3(0.016, 0.020, 0.012), float3(0.070, 0.062, 0.052) * course, here.built)
                * mix(1.15, 0.35, hit) * (0.8 + 0.4 * waterNoise(impact / 3.0).x
                + close * 0.25 * (waterNoise(impact / 0.5 + hit * depth).x - 0.5));
            float e = 4.0;
            float2 grad = float2(waterField(data, impact + float2(e, 0), frame.xyz).shore - waterField(data, impact - float2(e, 0), frame.xyz).shore,
                                 waterField(data, impact + float2(0, e), frame.xyz).shore - waterField(data, impact - float2(0, e), frame.xyz).shore);
            grad = length(grad) > 0.001 ? normalize(grad) : float2(0.0);
            wetNormal = normalize(float3(grad.x * 0.85, -grad.y * 0.85, 0.55));
        }
        float landFoam = saturate(lip * (0.35 + 0.65 * smoothstep(0.2, 0.7, waterNoise(at / 4.0 + time * 0.2).x))
            * mix(1.0, 0.55 + 0.9 * waterNoise(at / 0.45 + time * 0.3).x, close));
        colour = mix(land, wet3, water);
        float white = max(foam, landFoam * (1.0 - water));
        colour = mix(colour, float3(0.45, 0.52, 0.55), white * 0.85);
        normal = normalize(mix(float3(0.0, 0.0, 1.0), wetNormal, water));
        float gloss = water * (1.0 - wall) * (1.0 - white);
        gloss = max(gloss, swash * (1.0 - water) * 0.7);
        roughness = mix(1.0, 0.24 + 0.14 * saturate(footprint / 12.0), gloss);
        // Reflet volontairement retenu : le ciel de la scène, renforcé pour le sol, blanchissait la mer.
        specular = 0.14 * gloss;

        // Sans éclairage physique : reflet du ciel et éclat d'une lumière fixe.
        if (!lit) {
        float3 worldNormal = normalize(float3(-slope.x, 1.0, -slope.y));
        float fresnel = 0.03 + 0.97 * pow(1.0 - saturate(dot(worldNormal, toEye)), 5.0);
        float3 light = normalize(float3(-0.45, 0.62, 0.64));
        float glint = pow(saturate(dot(reflect(-toEye, worldNormal), light)), 90.0);
        float3 flatColour = colour;
        flatColour = mix(flatColour, float3(0.045, 0.095, 0.15), saturate(fresnel * 1.6) * gloss);
        flatColour += gloss * (glint * float3(0.20, 0.24, 0.28) + (slope.x - slope.y) * float3(0.006, 0.014, 0.022));
        colour = max(flatColour, 0.0);
        }
        colour = mix(ground, colour, strength);
        roughness = mix(1.0, roughness, strength);
        specular *= strength;
        normal = normalize(mix(float3(0.0, 0.0, 1.0), normal, strength));
    }

    surface.set_opacity(params.material_constants().opacity_scale());
    // Matériau non éclairé : seule la couleur émise compte.
    if (!lit) {
        surface.set_emissive_color(half3(colour));
        return;
    }
    surface.set_base_color(half3(colour));
    // Lumière des lampadaires : sur la terre seulement, et bornée.
    float3 emitted = 0.0;
    if (lamps > 0.0 && water < 0.5) {
        emitted = clamp(glow * (1.0 + 12.0 * saturate(ground)), 0.0, 0.2);
    }
    surface.set_emissive_color(half3(emitted));
    surface.set_normal(normal);
    surface.set_roughness(half(roughness));
    surface.set_specular(half(specular));
    surface.set_metallic(0.0h);
}

[[visible]]
void m3dGroundWaterLit(realitykit::surface_parameters params) { groundWater(params, true); }

[[visible]]
void m3dGroundWaterFlat(realitykit::surface_parameters params) { groundWater(params, false); }

// MARK: - Sol de piste (M3DTrackGround)

/// Même ordre que M3DTrackGround.kinds. Couleurs linéaires, dans la même plage que le sol des circuits ci-dessus.
/// 32 natures possibles, 31 utilisées (la dernière case ne sert pas).
constant float3 trackPalette[32] = {
    float3(0.0060, 0.0113, 0.0059),  // rough : exactement le vert de la végétation de la carte
    float3(0.0060, 0.0113, 0.0059),  // grass : de même
    float3(0.0300, 0.0220, 0.0135),  // dirt
    float3(0.0240, 0.0250, 0.0290),  // tarmac
    float3(0.0360, 0.0360, 0.0380),  // paved
    float3(0.0480, 0.0470, 0.0450),  // concrete
    float3(0.0820, 0.0620, 0.0350),  // gravel
    float3(0.0120, 0.0320, 0.0950),  // painted
    float3(0.0185, 0.0200, 0.0245),  // track
    float3(0.3600, 0.3600, 0.3350),  // line
    float3(0.2100, 0.0170, 0.0110),  // kerbRed
    float3(0.3600, 0.3600, 0.3350),  // kerbWhite
    float3(0.0100, 0.0140, 0.0340),  // kerbDark
    float3(0.1500, 0.0170, 0.0110),  // paintRed
    float3(0.2000, 0.2000, 0.1900),  // paintWhite
    float3(0.0120, 0.0320, 0.0950),  // paintBlue
    float3(0.0270, 0.0285, 0.0330),  // pit
    float3(0.2400, 0.2350, 0.2200),  // wall
    float3(0.1700, 0.1780, 0.1900),  // metal
    float3(0.0045, 0.0050, 0.0070),  // tyre
    float3(0.4200, 0.0450, 0.0150),  // tecpro
    float3(0.3000, 0.3000, 0.2900),  // belt
    float3(0.5500, 0.5500, 0.5200),  // lamp
    float3(0.0180, 0.0800, 0.0680),  // paintGreen
    float3(0.2600, 0.2100, 0.0250),  // paintYellow
    float3(0.0140, 0.0800, 0.1150),  // paintCyan
    float3(0.3600, 0.1100, 0.0080),  // kerbOrange
    float3(0.0070, 0.0075, 0.0095),  // paintBlack : béton resurfacé / peinture noire
    float3(0.3000, 0.0700, 0.0080),  // tyreOrange : piles de pneus peintes
    float3(0.0150, 0.0700, 0.2400),  // tyreBlue
    float3(0.0060, 0.0110, 0.0500)   // tyreNavy
};
/// Grain visible de près : fort sur le gravier, presque nul sur la peinture.
constant float trackGrain[32] = { 0.0, 0.0, 0.55, 0.45, 0.35, 0.30, 0.75, 0.10, 0.45, 0.08, 0.12, 0.12, 0.12, 0.10, 0.10, 0.10, 0.40, 0.20, 0.10, 0.60, 0.10, 0.10, 0.0, 0.10, 0.10, 0.10, 0.12, 0.10, 0.30, 0.30, 0.30, 0.0 };

/// custom_parameter : comme le sol des circuits. metallic_scale : nature de la surface / 32.
static void trackGround(realitykit::surface_parameters params, bool lit) {
    auto surface = params.surface();
    float4 frame = params.uniforms().custom_parameter();
    float2 at = params.geometry().model_position().xz;
    float footprint = max(length(dfdx(at)), length(dfdy(at)));
    int code = int(round(params.material_constants().metallic_scale() * 64.0));
    bool floodlit = code >= 32;
    int kind = clamp(floodlit ? code - 32 : code, 0, 31);
    float close = saturate(1.4 - footprint * 2.8);
    float grain = close > 0.0 ? close * (waterNoise(at / 0.45).x - 0.5) : 0.0;
    float broad = waterNoise(at / 13.0).x - 0.5;
    float middle = saturate(1.4 - footprint * 0.5) * (waterNoise(at / 3.0).x - 0.5);
    float spread = trackGrain[kind];
    float3 colour = trackPalette[kind] * (1.0 + spread * (0.45 * broad + 0.3 * middle) + spread * grain);
    // Les routes de la carte passent par-dessus les sols qui les entourent (natures 0 à 5 : herbe, terre, revêtements).
    if (kind <= 5) {
        RoadField map = roadField(params.textures().roughness(), at, frame.xyz);
        float edge = max(footprint * 0.6, map.texel * 0.3);
        float strength = saturate((frame.w - 16.0 * floor(frame.w / 16.0 + 0.001)) / 12.0);
        // Comme autour : les routes qui ne servent pas à la course restent d'un gris sombre.
        float asphalt = smoothstep(-edge, edge, map.asphalt);
        colour = mix(colour, quietRoad * (0.94 + 0.2 * grain), asphalt * strength);
    }

    surface.set_opacity(params.material_constants().opacity_scale());
    if (!lit) {
        surface.set_emissive_color(half3(colour));
        return;
    }
    surface.set_base_color(half3(colour));
    // Lumière des lampadaires : la même formule que le sol voisin, pour qu'aucune couture n'apparaisse la nuit.
    float lamps = floor(frame.w / 16.0 + 0.001) / 32.0;
    float3 emitted = 0.0;
    if (lamps > 0.0) {
        RoadField road = roadField(params.textures().roughness(), at, frame.xyz);
        float reach = saturate((road.asphalt + 9.0) / 10.0);
        float uneven = 0.82 + 0.36 * waterNoise(at / 24.0).x;
        float3 glow = float3(1.0, 0.72, 0.42) * (reach * reach) * uneven * lamps * 0.05;
        emitted = clamp(glow * (1.0 + 12.0 * saturate(colour)), 0.0, 0.2);
    }
    // Projecteurs : la piste et ses abords sont éclairés presque comme de jour, avec de légères variations.
    if (lamps > 0.0 && floodlit) {
        float beams = 0.85 + 0.3 * waterNoise(at / 21.0).x;
        emitted = max(emitted, colour * float3(1.0, 0.98, 0.93) * (7.0 * beams * lamps));
    }
    // Têtes des projecteurs : allumées la nuit.
    if (kind == 22) emitted = float3(2.2, 2.15, 1.95) * lamps;
    surface.set_emissive_color(half3(emitted));
    surface.set_roughness(1.0h);
    surface.set_specular(0.0h);
    surface.set_metallic(0.0h);
}

[[visible]]
void m3dTrackGroundLit(realitykit::surface_parameters params) { trackGround(params, true); }

[[visible]]
void m3dTrackGroundFlat(realitykit::surface_parameters params) { trackGround(params, false); }
