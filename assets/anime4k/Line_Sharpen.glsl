// Final line sharpener. Adapted from a GPL-3.0 project.
//!DESC Line-Sharpen
//!HOOK MAIN
//!BIND HOOKED
#define SHARPEN_STRENGTH 10.0
#define SHARPEN_OVERSHOOT 0.45
float line_luma(vec3 rgb) { return dot(rgb, vec3(0.2126, 0.7152, 0.0722)); }
float line_tap(float x, float y) { return line_luma(HOOKED_mul * texture(HOOKED_raw, HOOKED_pos + HOOKED_pt * vec2(x, y)).rgb); }
vec4 hook() {
    vec4 center = HOOKED_mul * texture(HOOKED_raw, HOOKED_pos + HOOKED_pt * vec2(0.0, 0.0));
    float c = line_luma(center.rgb);
    float n = line_tap(0.0, -1.0);
    float s = line_tap(0.0, 1.0);
    float w = line_tap(-1.0, 0.0);
    float e = line_tap(1.0, 0.0);
    float nw = line_tap(-1.0, -1.0);
    float ne = line_tap(1.0, -1.0);
    float sw = line_tap(-1.0, 1.0);
    float se = line_tap(1.0, 1.0);
    float n2 = line_tap(0.0, -2.0);
    float s2 = line_tap(0.0, 2.0);
    float w2 = line_tap(-2.0, 0.0);
    float e2 = line_tap(2.0, 0.0);
    float blur = (36.0 * c + 24.0 * (n + s + w + e) + 16.0 * (nw + ne + sw + se) + 6.0 * (n2 + s2 + w2 + e2)) / 220.0;
    float lo = min(c, min(min(min(n, s), min(w, e)), min(min(nw, ne), min(sw, se))));
    float hi = max(c, max(max(max(n, s), max(w, e)), max(max(nw, ne), max(sw, se))));
    float range = hi - lo;
    float sharpened = clamp(c + SHARPEN_STRENGTH * (c - blur), lo - SHARPEN_OVERSHOOT * range, hi + SHARPEN_OVERSHOOT * range);
    return vec4(clamp(center.rgb + (sharpened - c), 0.0, 1.0), center.a);
}
