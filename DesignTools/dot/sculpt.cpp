// Offline orthographic sphere tracer for the character art in Chat/BotProfile.swift.
// Materials: 0 accepts dye, 1 is black enamel, 2 is a bright reflection or sclera, 3 is a glass eye.
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <png.h>
#include <thread>
#include <vector>
using namespace std;
using V = float __attribute__((ext_vector_type(3)));
float dot(V p, V q) {
    V s = p * q;
    return s[0] + s[1] + s[2];
}
float len(V p) { return sqrtf(dot(p, p)); }
V norm(V p) { return p / len(p); }
float sat(float a) { return clamp(a, 0.f, 1.f); }
float sq(float a) { return a * a; }
float mixmin(float a, float b, float k) {
    return min(a, b) - k * .25f * sq(max(1.f - abs(a - b) / k, 0.f));
}
float ell(V p, float x, float y, float z) { return (len(p / V{x, y, z}) - 1) * min({x, y, z}); }
float capsule(V p, V a, V b, float r, float end = 0) {
    if (!end)
        end = r;
    V ab = b - a;
    float t = sat(dot(p - a, ab) / dot(ab, ab));
    return len(p - a - ab * t) - r - (end - r) * t;
}
float ring(V p, float x, float y, float width) {
    return sqrtf(sq((sqrtf(sq(p.x / x) + sq(p.y / y)) - 1) * min(x, y)) + sq(p.z)) - width;
}
struct Mat {
    float d;
    int m;
    void add(float s, int id = 1) {
        if (s < d) {
            m = id;
            d = s;
        }
    }
};
static bool animated = false;
static float turn = 0, tilt = 0, blink = 1;
V local(V p) {
    if (animated) {
        float z = p.z * cosf(turn) - p.x * sinf(turn);
        p.x = p.x * cosf(turn) + p.z * sinf(turn);
        p.z = z * cosf(tilt) - p.y * sinf(tilt);
        p.y = p.y * cosf(tilt) + z * sinf(tilt);
    }
    return p;
}
V world(V p) {
    if (!animated) return p;
    float z = p.y * sinf(tilt) + p.z * cosf(tilt);
    return {p.x * cosf(turn) - z * sinf(turn), p.y * cosf(tilt) - p.z * sinf(tilt),
            p.x * sinf(turn) + z * cosf(turn)};
}
Mat model(V p, int c) {
    float x = abs(p.x), y = p.y, z = p.z;
    V q = {x, y, z};
    Mat a = {5, 0};
    // Dot and Bloom: blend neighbouring lobes before joining them to the core.
    if (c == 0 || c == 3) {
        int n = c == 0 ? 6 : 12;
        float theta = atan2f(p.x, y) + (c == 0 ? .27f : 0.f);
        float f = 6.2831853f / n;
        theta = theta - roundf(theta / f) * f;
        float r = sqrtf(x * x + y * y);
        float offset = c == 0 ? .505f : .63f;
        float petal =
            sqrtf(sq(r - offset) + 2 * r * offset * (1 - cosf(theta)) + sq(z)) - (c == 0 ? .421f : .29f);
        float t2 = f - abs(theta);
        float other =
            sqrtf(sq(r - offset) + 2 * r * offset * (1 - cosf(t2)) + sq(z)) - (c == 0 ? .421f : .29f);
        a.d = mixmin(ell(p, .79, .79, .65), mixmin(petal, other, c == 0 ? .07f : .041f),
                     c == 0 ? .215 : .155);
        if (c == 0)
            a.add(ell(q - V{.183, .18, .604}, .091, .14 * blink, .076), 3);
        else {
            a.add(ell(q - V{.212, .19, .607}, .118, .121, .103));
            a.add(ring(p - V{.212, .19, .715}, .205, .207, .031));
            float t = sat((.018 - y) / .23);
            float u = .371 + .27 * t * t;
            a.add(len(p - V{u, .018f - .23f * t, .714f - .175f * t * t}) - .026f);
            a.add(len(q - V{.171, .236, .697}) - .032f, 2);
        }
    }
    // Sunny and Lumi: tapered capsules, frames and dark lenses.
    if (c == 1 || c == 2) {
        float yy = c == 1 ? y : -y;

        float corner = c == 1 ? .32 : .474;
        float top = c == 1 ? .344 : .416;
        float xx = c == 1 ? .577 : .441;
        float h = c == 1 ? .5 : .453;
        float bot = c == 1 ? -.455 : -.38;
        float k = sat((yy - bot) / (h - bot));
        float dx = x - xx * (1 - k);
        float w = mixmin(len(V{max(x - xx, 0.f), yy - bot, z * .82f}) - corner,
                         len(V{max(dx, 0.f), yy - (bot + k * (h - bot)), z * .82f}) -
                             (corner + (top - corner) * k),
                         .013);
        float edge = capsule(V{x, yy, z * .82f}, V{xx, bot, 0}, V{0, h, 0}, corner, top);
        float body = min(edge, w);
        if (c == 2)
            body =
                mixmin(edge, capsule(V{x, yy, z * .82f}, V{-xx, bot, 0}, V{0, h, 0}, corner, top), .055);
        a.d = mixmin(body, ell(V{x, yy, z}, .57, .566, .576), c == 1 ? .32 : .35);
        if (c == 1) {
            a.add(ring(q - V{.239, .229, .665}, .202, .286, .027));
            a.add(capsule(q, V{.433, .218, .666}, V{.56, .177, .162}, .022));
            a.add(capsule(q, V{0, .23, .667}, V{.049, .23, .667}, .022));
            float u = clamp(x - .239f, -.087f, .087f);
            a.add(len(q - V{.239f + u, .217f + 4.4f * u * u, .659}) - .018);
        } else {
            a.add(ell(q - V{.365, .025, .635}, .248, .238, .119));
            float u = min(.16f, x);
            a.add(len(q - V{u, .085f - 2.5f * u * u, .708}) - .027);
            a.add(capsule(q, V{.566, .041, .56}, V{.733, .031, .239}, .021));
        }
    }
    // Pip: raised eye sockets.
    if (c == 4) {
        a.d = mixmin(ell(p - V{0, -.105, 0}, .91, .624, .612), len(q - V{.417, .429, 0}) - .307, .175);
        a.add(ell(q - V{.417, .426, .286}, .161, .173, .128), 2);
        a.add(ell(q - V{.417, .437, .387}, .112, .128, .084), 3);
    }
    if (c == 4 || c == 1) {
        float yy = c == 4 ? -.691f : -.756f;
        float w = .045f + .382f * clamp(x, 0.f, .413f);
        a.add(ell(V{(x - .232f) * .71f, y - yy, z - .34f}, .153, w, .103));
        a.add(ell(q - V{0, yy, .34}, .063, .069, .082));
    }
    // Echo: ears and headphones.
    if (c == 5) {
        a.d = mixmin(ell(p - V{0, -.196, 0}, .726, .698, .652),
                     ell(V{x - .19f - .21f * (y - .424f), y - .432f - .1f * p.x, z}, .211, .43, .23),
                     .087);
        a.add(ell(q - V{.764, -.17, .124}, .133, .253, .216));
        a.add(ell(q - V{.67, -.17, .124}, .081, .225, .201));
        if (y > -.18)
            a.add(ring(p - V{0, -.18, .338}, .794, .785, .034));
        float u = clamp(x - .238f, -.121f, .121f);
        a.add(len(q - V{.238f + u, -.111f + 5.3f * u * u, .643f - .41f * x * x}) - .026);
        a.add(capsule(q, V{.347, -.048, .594}, V{.445, -.013, .55}, .026, .004));
    }
    // Muse: tilted beret.
    if (c == 6) {
        float theta = atan2f(p.x, y + .129f) + .257f;
        theta -= roundf(theta / 1.04719755f) * 1.04719755f;
        float r = len(V{p.x, y + .129f, 0});
        float petal = sqrtf(sq(r - .42f) + .84f * r * (1 - cosf(theta)) + sq(z)) - .377;
        float t2 = 1.04719755f - abs(theta);
        float other = sqrtf(sq(r - .42f) + .84f * r * (1 - cosf(t2)) + sq(z)) - .377;
        a.d = mixmin(ell(p - V{0, -.129, 0}, .73, .733, .611), mixmin(petal, other, .175), .18);
        a.add(ell(q - V{.194, .078, .571}, .071, .102, .06), 3);
        a.add(ell(V{p.x + .122f, y - .534f - .251f * p.x, z - .07f}, .62, .245, .545));
        a.add(ell(p - V{-.188, .78, .083}, .048, .068, .06));
    }
    // Spark: rounded diamond and sunglasses.
    if (c == 7) {
        float u = (x + abs(y + .181f)) * .707f;
        float v = (x - abs(y + .181f)) * .707f;
        a.d = len(V{max(u - .303f, 0.f), max(abs(v) - .303f, 0.f), z * .647f}) - .295;
        a.d = min(a.d, len(p - V{0, .639, 0}) - .244f);
        float yy = y + .092;
        float xx = x - .262f - .035f * yy;
        float radius = .095;
        a.add(len(V{max(abs(xx) - (.137f + .263f * yy), 0.f), max(abs(yy) - .082f, 0.f), z - .51f}) -
              radius);
        a.add(capsule(q, V{0, .024, .516}, V{.462, .042, .516}, .04, .06));
        a.add(capsule(q, V{.477, .034, .517}, V{.566, .011, .014}, .051, .022));
    }
    // Inky: a soft bell with four scalloped tentacles and a little beak.
    if (c == 8) {
        a.d = ell(p - V{0, .195, 0}, .753, .699, .603);
        a.d = mixmin(a.d, capsule(q, V{.447, -.215, 0}, V{.683, -.529, .05}, .228, .193), .135);
        a.d = mixmin(a.d, capsule(q, V{.199, -.323, .192}, V{.21, -.664, .29}, .224, .203), .096);
        a.add(ell(q - V{.29, .162, .534}, .082, .122, .069), 3);
        a.add(ring(p - V{0, .012, .597}, .099, .088, .040));
    }
    // Mochi: round bear ears, contrasting muzzle and shiny nose.
    if (c == 9) {
        a.d = mixmin(ell(p - V{0, -.121, 0}, .815, .682, .612),
                     len(q - V{.56, .496, -.078}) - .291, .09);
        a.add(ell(q - V{.56, .496, .164}, .168, .164, .061));
        a.add(ell(q - V{.292, .025, .551}, .084, .103, .071), 3);
        a.add(ell(p - V{0, -.269, .562}, .284, .213, .138), 2);
        a.add(ell(p - V{0, -.187, .689}, .122, .079, .055));
        a.add(capsule(p, V{0, -.19, .708}, V{0, -.299, .706}, .018));
        a.add(capsule(q, V{0, -.299, .706}, V{.082, -.34, .683}, .019));
    }
    // Orbit: the band is a real tilted torus, passing behind the head.
    if (c == 10) {
        a.d = len(p) - .657;
        float u = p.x * .875f + y * .484f;
        float v = y * .875f - p.x * .484f;
        a.add(len(V{sqrtf(u*u + sq(z*.938f-v*.346f))-.938f, v*.938f+z*.346f, 0})-.067, 2);
        a.add(ell(q - V{.184, .159, .619}, .073, .122, .064), 3);
        a.add(len(p - V{-.568, .657, .05}) - .139, 0);
        a.add(len(p - V{-.796, .384, .085}) - .067, 2);
    }
    // Miso: pointed ears, sleeping eyes and whisker pads.
    if (c == 11) {
        a.d = mixmin(ell(p - V{0, -.14, 0}, .814, .622, .599),
                     capsule(q, V{.476, .183, 0}, V{.608, .679, -.06}, .327, .115), .12);
        a.d = mixmin(a.d, ell(q - V{.132, -.26, .531}, .179, .149, .142), .043);
        float u = clamp(x-.307f,-.129f,.129f);
        a.add(len(q - V{.307f+u, .038f-4.73f*u*u, .571f-.49f*x*x})-.029);
        a.add(ell(p - V{0, -.157, .638}, .073, .055, .045));
        for (int sign : {-1,1})
            a.add(capsule(q,V{.495,-.23f+.049f*sign,.48},V{.916,-.227f+.14f*sign,.27},.026,.014));
    }
    // Zip: plush bee with pearl wings, a dark belt and two feelers.
    if (c == 12) {
        a.d = ell(p - V{0,-.119,0}, .606, .746, .596);
        a.add(max(a.d-.024f, abs(y+.415f)-.087f));
        a.add(ell(V{x-.633f-.46f*y,y-.034f,z+.067f}, .234, .351, .145),2);
        a.add(ell(q-V{.584,-.244,-.067},.221,.143,.133),2);
        a.add(ell(q-V{.192,.063,.552}, .081,.119,.079), 3);
        a.add(capsule(q,V{.186,.5,.064},V{.363,.785,.075},.025));
        a.add(len(q-V{.363,.785,.075})-.09);
    }
    // Sprout: two asymmetric leaves on a pair of plump cheeks.
    if (c == 13) {
        a.d = mixmin(ell(q-V{.245,-.239,0}, .555,.593,.625),
                     ell(p-V{0,-.182,0}, .57,.566,.619),.168);
        a.d = mixmin(a.d,capsule(p,V{0,.226,0},V{.02,.581,0},.081,.058),.082);
        a.d = min(a.d,ell(V{p.x-.322f,y-.663f-.48f*(p.x-.322f),z},.346,.173,.119));
        a.d = min(a.d,ell(V{p.x+.225f,y-.558f+.344f*(p.x+.225f),z-.062f},.253,.138,.104));
        a.add(ell(q-V{.222,-.106,.621},.078,.103,.077), 3);
        float u = min(x,.089f);
        a.add(len(q-V{u,-.328f+4.66f*u*u,.622})-.022);
    }
    return a;
}
Mat map(V p, int c) { return model(local(p), c); }
unsigned hash32(unsigned x) {
    x ^= x >> 16;
    x *= 0x7feb352d;
    x ^= x >> 15;
    x *= 0x846ca68b;
    x ^= x >> 16;
    return x;
}
float noise(unsigned n) { return (hash32(n) & 65535) / 65535.f - .5f; }
V normal(V p, int c) {
    V n;
    for (int i = 0; i < 3; i++) {
        V u = {};
        u[i] = .0015;
        n[i] = model(p + u, c).d - model(p - u, c).d;
    }
    return norm(n);
}
V trace(float x, float y, int c, float &depth, int &hits) {
    V p = {x, y, 1.15};
    Mat a;
    for (int i = 0; i < 85; i++) {
        a = map(p, c);
        if (a.d < .00016)
            break;
        p.z -= a.d * .9;
        // Trace the back of the tilted orbit, not just the near hemisphere.
        if (p.z < (c == 10 ? -1.1f : -.37f))
            return V{0, 0, 0};
    }
    if (a.d > .00045)
        return V{0, 0, 0};
    ++hits;
    depth = max(depth, p.z);
    V n = world(normal(local(p), c));
    V l = norm(V{-.62, .82, .92});
    float ao = 1, shadow = 1;
    for (float i = .028; i < .46; i *= 2.14)
        ao -= sat(1 - map(p + n * i, c).d / i) * .068f;
    for (float i = .023; i < .52; i *= 1.71)
        shadow = min(shadow, 1.7f * sat(map(p + (n * .3f + l) * i, c).d / i));
    float diffuse = sat((dot(n, l) + .32f) * .76f);
    float rim = powf(1 - sat(n.z), 3);
    float spec = sat(dot(n, norm(l + V{0, 0, 1})));
    // The nap scatters a broad, wrapped key. Cooler bounce from below gives
    // the uncoloured wool volume without a hard specular hotspot on the face.
    if (a.m == 0) {
        float key = sat(.56f + .44f * dot(n, l));
        float fill = sat(.49f - .41f * n.y + .10f * n.x);
        float wrap = ao * (.84f + .16f * shadow);
        float wool = (.552f + .354f * key + .021f * n.y) * wrap;
        float sheen = (.024f + .083f * rim) * wrap;
        return {wool, sheen, (.165f * fill + .03f) * wrap};
    }
    if (a.m == 2) return {0, (.7f + .3f * diffuse) * ao, 0};
    // The little reflective beads have a softbox and one small catchlight.
    float glass = .037f + .041f * diffuse + .065f * rim + .193f * powf(spec, 14);
    if (a.m == 3)
        glass += .79f * powf(sat(dot(n, norm(V{-.39,.22,.84}))), 106);
    return {0, sat(glass) * ao, .053f * diffuse * ao};
}

// Place roots in *model space*. Each pose projects the same hairs to image
// space, avoiding the screen-space noise shimmer of per-frame random fuzz.
void nap(unsigned char *dst, const float *depth, int d, int c) {
    vector<unsigned char> surface(dst, dst + 4 * d * d);
    const float spacing = .008f;
    const float scale = d * .5f;
    for (int i = -124; i <= 124; ++i)
        for (int j = -124; j <= 124; ++j)
            for (int k = -75; k <= 109; ++k) {
                V center = V{float(i),float(j),float(k)} * spacing;
                float distance = abs(model(center, c).d);
                if (distance > 2 * spacing) {
                    k += int(distance / spacing) - 2;
                    continue;
                }
                unsigned seed = hash32(((i+125)*257u + (j+125))*257u + (k+76));
                V root = center + V{noise(seed),noise(seed+1),noise(seed+2)} * spacing;
                Mat hit = model(root, c);
                if (hit.m || abs(hit.d) > spacing * .51f) continue;
                V n = normal(root, c);
                V start = world(root - n * hit.d);
                V outward = world(n);
                if (outward.z < -.16f) continue;
                int x = int((1 + start.x) * scale), y = int((1 - start.y) * scale);
                if (x < 0 || y < 0 || x >= d || y >= d) continue;
                int source = y*d+x;
                if (depth[source] > start.z + .074f || surface[4*source] < 80) continue;
                // Neighbouring strands lean in tufts, with a slight curl at the tips.
                V lay = {.46f*sinf(29*root.y+19*root.z), -.56f+.48f*cosf(28*root.x-25*root.z), .21f};
                lay += .59f * V{noise(seed+3),noise(seed+4),noise(seed+5)};
                V tangent = world(lay - n * dot(lay,n));
                float length = (.028f + .024f * noise(seed+6)) * (c ? .81f : 1.f);
                float shade = .136f * noise(seed+7);
                int steps = max(2,int(1.7f * scale * length));
                for (int t = 1; t <= steps; ++t) {
                    float u = float(t)/steps;
                    V point = start + length*u*(outward + tangent*(.4f + .76f*u));
                    int xx = int((1 + point.x)*scale), yy = int((1 - point.y)*scale);
                    if (xx < 0 || yy < 0 || xx >= d || yy >= d) continue;
                    int q = yy*d+xx;
                    if (depth[q] > point.z + .004f || (surface[q*4+3] && surface[q*4]<80)) continue;
                    float alpha = .716f - .519f*u;
                    auto px = dst + q*4;
                    float back = px[3]/255.f * (1-alpha);
                    float value = surface[4*source] * (.961f + .082f*u + shade);
                    px[0] = roundf(min(255.f,(alpha*value+back*px[0])/(alpha+back)));
                    for (int channel : {1,2})
                        px[channel] = roundf((alpha*surface[4*source+channel]+back*px[channel])/(alpha+back));
                    px[3] = roundf((alpha+back)*255);
                }
            }
}
int main(int argc, char **argv) {
    if (argc != 3 && argc != 6) {
        fprintf(stderr, "usage: sculpt dimension samples-per-axis\n");
        return 1;
    }
    int d = atoi(argv[1]), aa = atoi(argv[2]);
    if (d < 1 || d > 2048 || aa < 1 || aa > 8) {
        fprintf(stderr, "Use 1–2048 pixels and 1–8 samples per axis.\n");
        return 1;
    }
    animated = argc == 6;
    int count = animated ? 1 : 14;
    if (animated) { turn = atof(argv[3]); tilt = atof(argv[4]); blink = max(.12f, float(atof(argv[5]))); }
    atomic<int> row = 0;
    vector<unsigned char> out(d * d * 4 * count);
    vector<float> depth(d*d*count, -1.f);
    vector<thread> workers;
    for (int j = 0; j < 12; j++)
        workers.emplace_back([&]() {
            for (;;) {
                int r = row++;
                if (r >= count * d)
                    break;
                int i = r / d;
                for (int x = 0; x < d; x++) {
                    int hits = 0;
                    V color = {};
                    for (int iy = 0; iy < aa; iy++)
                        for (int ix = 0; ix < aa; ix++)
                            color += trace(2.f * (x + (ix + .5f) / aa) / d - 1,
                                           1 - 2.f * (r % d + (iy + .5f) / aa) / d, i, depth[x+r*d], hits);
                    auto buffer = out.data() + (x + r * d) * 4;
                    if (hits) {
                        buffer[0] = roundf(color.x * 255 / hits);
                        buffer[1] = roundf(color.y * 255 / hits);
                        buffer[2] = roundf(color.z * 255 / hits);
                        buffer[3] = roundf(hits * 255.f / (aa * aa));
                    }
                }
            }
        });
    for (auto &w : workers)
        w.join();
    workers.clear();
    for (int i = 0; i < count; i++)
        workers.emplace_back(nap, out.data() + i*d*d*4, depth.data() + i*d*d, d, i);
    for (auto &w : workers) w.join();
    for (int i = 0; i < count; i++) {
        png_image im = {};
        im.version = PNG_IMAGE_VERSION;
        im.width = d;
        im.height = d;
        im.format = PNG_FORMAT_RGBA;
        char file[80];
        snprintf(file, 80, "Dot%d.png", i);
        if (!png_image_write_to_file(&im, file, 0, out.data() + i * d * d * 4, 0, nullptr)) {
            fprintf(stderr, "%s: %s\n", file, im.message);
            return 1;
        }
    }
}
