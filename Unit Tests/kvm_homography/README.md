# Unit test – KVM calibration math (runs on a PC, no board needed)

**What it tests:** the firmware code that turns a tap on the camera image into a mouse position on the real screen.
It runs on a PC and on GitHub (the "Unit tests" workflow), on every push that changes it.

Tests `ESP32/nas_controller/homography.h`: the perspective transform from the 4 screen corners seen in the camera image to
the real screen.

```bash
g++ -std=c++17 -O2 -I../../ESP32/nas_controller test_homography.cpp -o test_homography && ./test_homography
```

Cases: identity, a screen with a wall around it (and a tap on the wall = outside), a trapezoid in perspective
(every corner maps to its screen corner, and the perspective shift is right), a mirrored image, and rejection of
degenerate corners. **Result 27/11/2026: all 11 checks pass.**
