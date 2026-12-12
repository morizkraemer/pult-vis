class_name ScatterShaders
extends RefCounted
## GLSL for ScatterFX (compute, compiled at runtime so exports need no import step).

const COMMON := """
#version 450
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

struct Light {
	vec4 pos;   // xyz lens position, w lens radius (m)
	vec4 ax;    // xyz beam-space X axis, w tan(beam angle / 2)
	vec4 ay;    // xyz beam-space Y axis, w extent (cone reach / beam radius)
	vec4 az;    // xyz beam-space Z axis (beam runs along -Z), w profile exponent
	vec4 col;   // rgb linear flux (colour * dimmer * lumen factor), w throw (m)
	vec4 misc;  // x occlusion row (-1 none), y gobo slot (-1 none), z gobo rotation, w unused
};
struct Box {
	vec4 r0; vec4 r1; vec4 r2;   // world -> box local (affine rows)
	vec4 par;                    // half size xyz, density 0..1
	vec4 vr;                     // variation, edge (m)
};
layout(std430, set = 0, binding = 4) restrict readonly buffer ParamBuf {
	mat4 inv_vp;    // NDC -> world (this frame)
	mat4 prev_vp;   // world -> NDC (previous frame)
	vec4 cam;       // xyz camera position, w time (s)
	vec4 sizes;     // full w, full h, half w, half h
	ivec4 counts;   // lights, boxes, steps per beam, glow steps
	vec4 hz;        // x haze scale (Stage haze * 2), y sigma (1/m at density 1), z gain, w noise scale (1/m)
	vec4 misc;      // x phase g, y frame, z max distance (m), w glow gain
	vec4 misc2;     // x temporal blend, y floor albedo, z cone reach multiplier, w history valid
	vec4 misc3;     // x falloff power (2 = inverse square), y scatter resolution divisor
	Box boxes[8];
} P;

const float PI = 3.14159265;

// Scatter texel i samples full pixel i * div + div / 2.
int sdiv() { return int(P.misc3.y + 0.5); }
ivec2 full_px(ivec2 i) { int d = sdiv(); return min(i * d + d / 2, ivec2(P.sizes.xy) - 1); }

vec3 ray_dir(vec2 ndc) {
	vec4 a = P.inv_vp * vec4(ndc, 0.5, 1.0);
	return normalize(a.xyz / a.w - P.cam.xyz);
}

// Distance from the camera to the scene along the pixel ray.
float scene_dist(vec2 ndc, float z) {
	vec4 w = P.inv_vp * vec4(ndc, z, 1.0);
	if (abs(w.w) < 1e-7) return P.misc.z;
	float d = length(w.xyz / w.w - P.cam.xyz);
	return (isnan(d) || isinf(d)) ? P.misc.z : min(d, P.misc.z);
}
"""

const SCATTER := """
layout(set = 0, binding = 0) uniform sampler2D depth_tex;
layout(rgba16f, set = 0, binding = 1) uniform restrict writeonly image2D out_scatter;
layout(r32f, set = 0, binding = 2) uniform restrict writeonly image2D out_depth;
layout(std430, set = 0, binding = 3) restrict readonly buffer LightBuf { Light lights[]; };
layout(set = 0, binding = 5) uniform sampler3D noise_tex;
layout(set = 0, binding = 6) uniform sampler2D occ_tex;
layout(set = 0, binding = 7) uniform sampler2D gobo_tex;

const int OCC_N = 12;
const int GOBO_GRID = 4;

float ign(vec2 p) {
	return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

float hg(float c, float g) {
	float g2 = g * g;
	return (1.0 - g2) / (4.0 * PI * pow(max(1.0 + g2 - 2.0 * g * c, 1e-4), 1.5));
}

vec3 box_local(int b, vec3 p) {
	vec4 q = vec4(p, 1.0);
	return vec3(dot(P.boxes[b].r0, q), dot(P.boxes[b].r1, q), dot(P.boxes[b].r2, q));
}

// Ray / box (OBB) interval.
vec2 box_hit(int b, vec3 ro, vec3 rd) {
	vec3 o = box_local(b, ro);
	vec3 d = vec3(dot(P.boxes[b].r0.xyz, rd), dot(P.boxes[b].r1.xyz, rd), dot(P.boxes[b].r2.xyz, rd));
	vec3 h = P.boxes[b].par.xyz;
	vec3 inv = 1.0 / mix(d, vec3(1e-7), lessThan(abs(d), vec3(1e-7)));
	vec3 t0 = (-h - o) * inv;
	vec3 t1 = (h - o) * inv;
	vec3 tmin = min(t0, t1), tmax = max(t0, t1);
	return vec2(max(max(tmin.x, tmin.y), tmin.z), min(min(tmax.x, tmax.y), tmax.z));
}

// Haze density at a world point (1.0 = a box at density 0.5 with Stage haze 0.5).
float density(vec3 p) {
	float dens = 0.0;
	float vari = 0.65;
	if (P.counts.y > 0) {
		vari = 0.0;
		for (int b = 0; b < P.counts.y; b++) {
			vec3 lp = box_local(b, p);
			vec3 d = P.boxes[b].par.xyz - abs(lp);
			if (min(d.x, min(d.y, d.z)) <= 0.0) continue;
			vec3 f = smoothstep(vec3(0.0), vec3(P.boxes[b].vr.y), d);
			float k = f.x * f.y * f.z * P.boxes[b].par.w * 2.0;
			dens += k;
			vari = max(vari, P.boxes[b].vr.x);
		}
		if (dens <= 1e-4) return 0.0;
	} else {
		dens = 1.0;
	}
	float tm = P.cam.w;
	vec3 q = p * P.hz.w;
	float n1 = textureLod(noise_tex, q + vec3(tm * 0.02, tm * 0.008, -tm * 0.013), 0.0).r;
	float n2 = textureLod(noise_tex, q * 2.7 - vec3(tm * 0.03, 0.0, tm * 0.02), 0.0).r;
	float hzn = mix(1.0, clamp(0.25 + 1.6 * n1 * (0.6 + 0.8 * n2), 0.0, 2.5), vari);
	return dens * hzn * P.hz.x;
}

float occ_fetch(int row, int ix, int iy) {
	ix = clamp(ix, 0, OCC_N - 1);
	iy = clamp(iy, 0, OCC_N - 1);
	return texelFetch(occ_tex, ivec2(iy * OCC_N + ix, row), 0).r;
}

float occ_depth(int row, vec2 q) {
	vec2 g = clamp(q * 0.5 + 0.5, 0.0, 1.0) * float(OCC_N - 1);
	ivec2 i0 = ivec2(floor(g));
	vec2 f = g - vec2(i0);
	float a = occ_fetch(row, i0.x, i0.y);
	float b = occ_fetch(row, i0.x + 1, i0.y);
	float c = occ_fetch(row, i0.x, i0.y + 1);
	float d = occ_fetch(row, i0.x + 1, i0.y + 1);
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// Same solid cone as BeamFX: x^2 + y^2 <= (k w)^2, w = s0 - z in [s0, s0 + L].
vec2 cone_hit(vec3 o, vec3 d, float k, float s0, float L) {
	float ow = s0 - o.z;
	float dw = -d.z;
	float k2 = k * k;
	float A = d.x * d.x + d.y * d.y - k2 * dw * dw;
	float B = 2.0 * (o.x * d.x + o.y * d.y - k2 * ow * dw);
	float C = o.x * o.x + o.y * o.y - k2 * ow * ow;
	float ta, tb;
	if (abs(dw) < 1e-6) {
		if (ow < s0 || ow > s0 + L) return vec2(1.0, 0.0);
		ta = -1e9; tb = 1e9;
	} else {
		float t_a = (s0 - ow) / dw;
		float t_b = (s0 + L - ow) / dw;
		ta = min(t_a, t_b); tb = max(t_a, t_b);
	}
	float disc = B * B - 4.0 * A * C;
	float c0 = -1e9, c1 = 1e9;
	if (abs(A) < 1e-7) {
		if (abs(B) < 1e-7) {
			if (C > 0.0) return vec2(1.0, 0.0);
		} else {
			float r = -C / B;
			if (B > 0.0) c1 = r; else c0 = r;
		}
	} else if (disc < 0.0) {
		if (A > 0.0) return vec2(1.0, 0.0);
	} else {
		float sq = sqrt(disc);
		float r0 = (-B - sq) / (2.0 * A);
		float r1 = (-B + sq) / (2.0 * A);
		float lo = min(r0, r1), hi = max(r0, r1);
		if (A > 0.0) {
			c0 = lo; c1 = hi;
		} else {
			vec2 i1 = vec2(ta, min(lo, tb));
			vec2 i2 = vec2(max(hi, ta), tb);
			return (i1.y - i1.x) >= (i2.y - i2.x) ? i1 : i2;
		}
	}
	return vec2(max(c0, ta), min(c1, tb));
}

vec2 bi[8];   // haze box intervals along this ray

// Optical depth from the camera to t (box densities, noise ignored).
float tau(float t) {
	float sig = P.hz.y * P.hz.x;
	if (P.counts.y == 0) return sig * t;
	float s = 0.0;
	for (int b = 0; b < P.counts.y; b++) {
		float a = max(bi[b].x, 0.0);
		float e = min(bi[b].y, t);
		if (e > a) s += (e - a) * P.boxes[b].par.w * 2.0;
	}
	return sig * s;
}

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	ivec2 hs = ivec2(P.sizes.zw);
	if (px.x >= hs.x || px.y >= hs.y) return;
	vec2 full = P.sizes.xy;
	ivec2 fp = full_px(px);
	vec2 ndc = (vec2(fp) + 0.5) / full * 2.0 - 1.0;
	float z = texelFetch(depth_tex, fp, 0).r;
	float dist = scene_dist(ndc, z);
	imageStore(out_depth, px, vec4(dist));
	vec3 ro = P.cam.xyz;
	vec3 rd = ray_dir(ndc);

	// Where the ray is in haze.
	float hmin = 1e9, hmax = -1.0;
	if (P.counts.y == 0) {
		hmin = 0.0; hmax = dist;
	} else {
		for (int b = 0; b < P.counts.y; b++) {
			bi[b] = box_hit(b, ro, rd);
			if (bi[b].y > max(bi[b].x, 0.0)) {
				hmin = min(hmin, max(bi[b].x, 0.0));
				hmax = max(hmax, bi[b].y);
			}
		}
		hmax = min(hmax, dist);
	}
	if (hmax <= hmin || P.hz.x <= 0.0) {
		imageStore(out_scatter, px, vec4(0.0, 0.0, 0.0, 1.0));
		return;
	}
	float sigma = P.hz.y;
	float jit = ign(vec2(px) + vec2(5.588238 * P.misc.y, 0.0));
	vec3 acc = vec3(0.0);

	// 1. Single scattering out of every beam (GDTF profile, occlusion, gobo).
	for (int i = 0; i < P.counts.x; i++) {
		Light L = lights[i];
		vec3 rel = ro - L.pos.xyz;
		vec3 o = vec3(dot(rel, L.ax.xyz), dot(rel, L.ay.xyz), dot(rel, L.az.xyz));
		vec3 d = vec3(dot(rd, L.ax.xyz), dot(rd, L.ay.xyz), dot(rd, L.az.xyz));
		float tn = max(L.ax.w, 1e-3);
		float ext = L.ay.w;
		float nexp = max(L.az.w, 0.5);
		float s0 = max(L.pos.w, 0.005) / tn;
		float reach = ext * P.misc2.z;
		vec2 seg = cone_hit(o, d, tn * reach, s0, L.col.w);
		float t0 = max(seg.x, hmin);
		float t1 = min(seg.y, hmax);
		if (t1 <= t0) continue;
		// Washes (beam over 90 deg): smooth profile, no edge to resolve, but the
		// cone fills the whole view. A third of the samples (jittered and
		// blended over frames) looks the same and keeps tubes/washes cheap.
		int ns = tn > 1.0 ? max(3, P.counts.z / 3) : P.counts.z;
		float dt = (t1 - t0) / float(ns);
		float field_r = pow(3.3219, 1.0 / nexp);
		int row = int(L.misc.x);
		int slot = int(L.misc.y);
		float cr = cos(L.misc.z), sr = sin(L.misc.z);
		vec3 la = vec3(0.0);
		for (int j = 0; j < ns; j++) {
			float t = t0 + (float(j) + jit) * dt;
			vec3 p = o + d * t;
			float w = max(s0 - p.z, s0);
			vec2 xy = p.xy / (tn * w);
			float rn = length(xy);
			float core = exp(-0.6931 * pow(rn, nexp));
			float halo = 0.05 * exp(-max(rn - 1.0, 0.0) * 2.5) * (1.0 - smoothstep(reach * 0.75, reach, rn));
			float prof = core + halo * (1.0 - core);
			if (prof <= 1e-4) continue;
			if (row >= 0) {
				float od = occ_depth(row, xy / ext);
				prof *= 1.0 - smoothstep(od - 0.05, od + 0.12, w - s0);
				if (prof <= 0.0) continue;
			}
			vec3 wp = ro + rd * t;
			float dens = density(wp);
			if (dens <= 1e-4) continue;
			vec3 g = vec3(1.0);
			if (slot >= 0) {
				vec2 q = xy / field_r;
				q = vec2(cr * q.x - sr * q.y, sr * q.x + cr * q.y);
				if (max(abs(q.x), abs(q.y)) >= 1.0) {
					g = vec3(0.0);
				} else {
					vec2 cell = vec2(float(slot % GOBO_GRID), float(slot / GOBO_GRID));
					vec2 uv = (cell + 0.5 + q * 0.49) / float(GOBO_GRID);
					g = textureLod(gobo_tex, uv, 0.0).rgb;
				}
			}
			vec3 lw = normalize(vec3(p.xy, -w));
			float c = dot(lw, -d);
			float ph = 0.75 * hg(c, P.misc.x) + 0.25 * hg(c, -0.15);
			float tr = exp(-tau(t) - sigma * dens * (w - s0));
			la += g * (prof * ph * dens * tr * pow(s0 / w, P.misc3.x));
		}
		acc += L.col.rgb * la * (dt * sigma / (PI * tn * tn * s0 * s0));
	}

	// 2. Glow: haze lit by light scattered out of each beam (beam as a line
	// source) and by its pool (floor / wall bounce as a disc source).
	int gs = P.counts.w;
	if (gs > 0 && P.misc.w > 0.0) {
		float gdt = (hmax - hmin) / float(gs);
		vec3 gacc = vec3(0.0);
		for (int j = 0; j < gs; j++) {
			float t = hmin + (float(j) + fract(jit + 0.37)) * gdt;
			vec3 x = ro + rd * t;
			float dens = density(x);
			if (dens <= 1e-4) continue;
			vec3 e = vec3(0.0);
			for (int i = 0; i < P.counts.x; i++) {
				Light L = lights[i];
				vec3 axis = -L.az.xyz;
				float len = L.col.w;
				float tn = max(L.ax.w, 1e-3);
				float s0 = max(L.pos.w, 0.005) / tn;
				vec3 v = x - L.pos.xyz;
				float along = dot(v, axis);
				float perp2 = max(dot(v, v) - along * along, 0.0);
				float rb = tn * L.ay.w * (s0 + clamp(along, 0.0, len));
				float dd = sqrt(perp2 + rb * rb) + 0.05;
				float th = atan(len - along, dd) - atan(-along, dd);
				float line = sigma * dens * th / (4.0 * PI * dd);
				vec3 vc = x - (L.pos.xyz + axis * len);
				float dc2 = dot(vc, vc);
				float cb = dot(vc, -axis) * inversesqrt(dc2 + 1e-4);
				float rp = tn * L.ay.w * (s0 + len);
				float bounce = P.misc2.y * clamp(0.3 + 0.7 * cb, 0.0, 1.0) / (PI * (dc2 + rp * rp));
				e += L.col.rgb * (line + bounce);
			}
			gacc += e * (dens * exp(-tau(t)));
		}
		acc += gacc * (gdt * sigma * P.misc.w / (4.0 * PI));
	}
	float T = exp(-tau(hmax));
	acc *= P.hz.z;
	if (any(isnan(acc)) || any(isinf(acc))) acc = vec3(0.0);
	imageStore(out_scatter, px, vec4(min(acc, vec3(512.0)), T));
}
"""

const RESOLVE := """
layout(set = 0, binding = 0) uniform sampler2D cur_tex;     // nearest
layout(set = 0, binding = 1) uniform sampler2D cur_depth;   // nearest
layout(set = 0, binding = 2) uniform sampler2D hist_tex;    // linear
layout(rgba16f, set = 0, binding = 3) uniform restrict writeonly image2D out_img;

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	ivec2 hs = ivec2(P.sizes.zw);
	if (px.x >= hs.x || px.y >= hs.y) return;
	vec4 s = texelFetch(cur_tex, px, 0);
	if (P.misc2.w < 0.5) {
		imageStore(out_img, px, s);
		return;
	}
	vec4 mn = s, mx = s;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec4 n = texelFetch(cur_tex, clamp(px + ivec2(x, y), ivec2(0), hs - 1), 0);
			mn = min(mn, n); mx = max(mx, n);
		}
	}
	vec2 full = P.sizes.xy;
	ivec2 fp = full_px(px);
	vec2 ndc = (vec2(fp) + 0.5) / full * 2.0 - 1.0;
	float d = texelFetch(cur_depth, px, 0).r;
	vec3 wp = P.cam.xyz + ray_dir(ndc) * d;
	vec4 pc = P.prev_vp * vec4(wp, 1.0);
	vec4 o = s;
	if (pc.w > 1e-5) {
		vec2 pn = pc.xy / pc.w;
		vec2 puv = pn * 0.5 + 0.5;
		if (all(greaterThan(puv, vec2(0.0))) && all(lessThan(puv, vec2(1.0)))) {
			vec2 hc = (puv * full - 0.5 - float(sdiv() / 2)) / float(sdiv());
			vec4 h = textureLod(hist_tex, (hc + 0.5) / vec2(hs), 0.0);
			h = clamp(h, mn, mx);
			o = mix(h, s, P.misc2.x);
		}
	}
	imageStore(out_img, px, o);
}
"""

const COMPOSITE := """
layout(rgba16f, set = 0, binding = 0) uniform restrict image2D color_img;
layout(set = 0, binding = 1) uniform sampler2D depth_tex;
layout(set = 0, binding = 2) uniform sampler2D scat_tex;    // nearest, half res
layout(set = 0, binding = 3) uniform sampler2D sdepth_tex;  // nearest, half res

void main() {
	ivec2 px = ivec2(gl_GlobalInvocationID.xy);
	vec2 full = P.sizes.xy;
	if (px.x >= int(full.x) || px.y >= int(full.y)) return;
	ivec2 hs = ivec2(P.sizes.zw);
	vec2 ndc = (vec2(px) + 0.5) / full * 2.0 - 1.0;
	float dist = scene_dist(ndc, texelFetch(depth_tex, px, 0).r);
	// Scatter texel footprint (bilinear) + depth weights.
	vec2 hp = max(vec2(px - sdiv() / 2) / float(sdiv()), vec2(0.0));
	ivec2 i0 = ivec2(floor(hp));
	vec2 f = hp - vec2(i0);
	vec4 sum = vec4(0.0);
	float wsum = 0.0;
	vec4 best = vec4(0.0, 0.0, 0.0, 1.0);
	float best_d = 1e9;
	for (int k = 0; k < 4; k++) {
		ivec2 o = ivec2(k & 1, k >> 1);
		ivec2 idx = clamp(i0 + o, ivec2(0), hs - 1);
		vec4 s = texelFetch(scat_tex, idx, 0);
		float dh = texelFetch(sdepth_tex, idx, 0).r;
		float wb = (o.x == 1 ? f.x : 1.0 - f.x) * (o.y == 1 ? f.y : 1.0 - f.y);
		float rel = abs(dh - dist) / max(dist, 0.3);
		float w = (wb + 1e-3) * exp(-rel * rel * 400.0);
		sum += s * w;
		wsum += w;
		if (abs(dh - dist) < best_d) { best_d = abs(dh - dist); best = s; }
	}
	vec4 sc = wsum > 1e-4 ? sum / wsum : best;
	vec4 c = imageLoad(color_img, px);
	imageStore(color_img, px, vec4(c.rgb * sc.a + sc.rgb, c.a));
}
"""
