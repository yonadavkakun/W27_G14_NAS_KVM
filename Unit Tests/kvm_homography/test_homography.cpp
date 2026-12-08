// PC unit test for ESP32/nas_controller/homography.h (the KVM calibration math).
// Build and run:  g++ -std=c++17 -O2 -I../../ESP32/nas_controller test_homography.cpp -o test_homography && ./test_homography
#include <cstdio>
#include <cmath>
#include "homography.h"

static int failures = 0;
static void check(bool ok, const char *what) { printf("%s  %s\n", ok ? "PASS" : "FAIL", what); if (!ok) failures++; }
static bool near(double a, double b, double eps = 1e-6) { return fabs(a - b) < eps; }

int main() {
  Homography H; double u, v;

  // 1. Identity: corners at the image corners -> taps map to themselves
  const double full[8] = { 0, 0, 1, 0, 1, 1, 0, 1 };
  check(computeScreenHomography(full, H), "identity: computed");
  applyHomography(H, 0.3, 0.7, u, v);
  check(near(u, 0.3) && near(v, 0.7), "identity: (0.3,0.7) -> (0.3,0.7)");

  // 2. Screen occupies a centered rectangle (camera sees a wall around it)
  const double rect[8] = { 0.2, 0.1, 0.8, 0.1, 0.8, 0.9, 0.2, 0.9 };
  computeScreenHomography(rect, H);
  applyHomography(H, 0.5, 0.5, u, v);
  check(near(u, 0.5) && near(v, 0.5), "rectangle: image center -> screen center");
  applyHomography(H, 0.2, 0.1, u, v);
  check(near(u, 0.0) && near(v, 0.0), "rectangle: top-left corner -> (0,0)");
  applyHomography(H, 0.05, 0.5, u, v);
  check(u < 0, "rectangle: tap on the wall left of the screen -> outside (u < 0)");

  // 3. Trapezoid (camera looking up at the screen: top edge narrower)
  const double trap[8] = { 0.3, 0.2, 0.7, 0.2, 0.9, 0.8, 0.1, 0.8 };
  check(computeScreenHomography(trap, H), "trapezoid: computed");
  const double corners[4][2] = { {0,0}, {1,0}, {1,1}, {0,1} };
  bool allCorners = true;
  for (int i = 0; i < 4; i++) {
    applyHomography(H, trap[2*i], trap[2*i+1], u, v);
    allCorners &= near(u, corners[i][0]) && near(v, corners[i][1]);
  }
  check(allCorners, "trapezoid: each tapped corner maps to its screen corner");
  // Midpoint of the bottom edge is the bottom-center of the screen
  applyHomography(H, 0.5, 0.8, u, v);
  check(near(u, 0.5) && near(v, 1.0), "trapezoid: bottom-edge midpoint -> (0.5, 1)");
  // Perspective: the screen's vertical center is NOT halfway between top and bottom edges in the image
  applyHomography(H, 0.5, 0.5, u, v);
  check(near(u, 0.5) && v > 0.5, "trapezoid: image point halfway up maps below screen center (perspective)");

  // 4. Mirrored image (left/right swapped corners) still works
  const double mirrored[8] = { 0.8, 0.1, 0.2, 0.1, 0.2, 0.9, 0.8, 0.9 };
  computeScreenHomography(mirrored, H);
  applyHomography(H, 0.75, 0.5, u, v);
  check(near(u, 0.0833333, 1e-4) && near(v, 0.5), "mirrored: tap near the right of the image -> left of the screen");

  // 5. Degenerate input (three corners on one line) is rejected
  const double line[8] = { 0, 0, 0.5, 0.5, 1, 1, 0, 1 };
  check(!computeScreenHomography(line, H), "degenerate: 3 collinear corners rejected");

  printf(failures ? "\n%d FAILED\n" : "\nall passed\n", failures);
  return failures ? 1 : 0;
}
