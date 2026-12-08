// Perspective correction for the KVM calibration (stage 3).
//
// The camera sees the monitor as a quadrilateral (usually a trapezoid). During calibration the user taps the
// 4 corners of the screen in the camera image. From them we compute a homography: a 3x3 projective transform
// that maps any point inside that quadrilateral to the matching point on the real screen.
//
// Coordinates are normalized to 0..1: image (0,0) = top-left of the camera image, screen (0,0) = top-left of
// the monitor, (1,1) = bottom-right. Pure C++ with no Arduino dependencies, so it can be unit-tested on a PC.
#pragma once
#include <math.h>

struct Homography {
  double h[8] = {0};   // h[8] (the 9th element) is fixed to 1
  bool valid = false;
};

// Compute the homography that maps src[i] -> dst[i] for 4 points (x0,y0,...,x3,y3).
// Returns false if the points are degenerate (e.g. 3 of them on a line).
static bool computeHomography(const double src[8], const double dst[8], Homography &H) {
  double A[8][9];
  for (int i = 0; i < 4; i++) {
    const double x = src[2 * i], y = src[2 * i + 1], u = dst[2 * i], v = dst[2 * i + 1];
    double *r1 = A[2 * i], *r2 = A[2 * i + 1];
    r1[0] = x; r1[1] = y; r1[2] = 1; r1[3] = 0; r1[4] = 0; r1[5] = 0; r1[6] = -u * x; r1[7] = -u * y; r1[8] = u;
    r2[0] = 0; r2[1] = 0; r2[2] = 0; r2[3] = x; r2[4] = y; r2[5] = 1; r2[6] = -v * x; r2[7] = -v * y; r2[8] = v;
  }
  // Gaussian elimination with partial pivoting on the 8x9 augmented matrix
  for (int col = 0; col < 8; col++) {
    int pivot = col;
    for (int r = col + 1; r < 8; r++) if (fabs(A[r][col]) > fabs(A[pivot][col])) pivot = r;
    if (fabs(A[pivot][col]) < 1e-12) { H.valid = false; return false; }
    if (pivot != col) for (int k = 0; k < 9; k++) { double t = A[col][k]; A[col][k] = A[pivot][k]; A[pivot][k] = t; }
    for (int r = 0; r < 8; r++) {
      if (r == col) continue;
      const double f = A[r][col] / A[col][col];
      for (int k = col; k < 9; k++) A[r][k] -= f * A[col][k];
    }
  }
  for (int i = 0; i < 8; i++) H.h[i] = A[i][8] / A[i][i];
  H.valid = true;
  return true;
}

// Map one point through the homography. Returns false if the point maps to infinity.
static bool applyHomography(const Homography &H, double x, double y, double &u, double &v) {
  const double w = H.h[6] * x + H.h[7] * y + 1.0;
  if (fabs(w) < 1e-12) return false;
  u = (H.h[0] * x + H.h[1] * y + H.h[2]) / w;
  v = (H.h[3] * x + H.h[4] * y + H.h[5]) / w;
  return true;
}

// Convenience for the KVM: corners in image coordinates (TL, TR, BR, BL), mapped to the unit square.
static bool computeScreenHomography(const double corners[8], Homography &H) {
  static const double unitSquare[8] = { 0, 0,  1, 0,  1, 1,  0, 1 };   // TL, TR, BR, BL
  return computeHomography(corners, unitSquare, H);
}
