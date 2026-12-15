// Force-included (/FI) when building flutter_js's quickjs_c_bridge.dll for
// Windows ARM64 with MSVC; see .github/workflows/windows-arm64.yml.
// flutter_js only ships an x64 build of that DLL, which an ARM64 process
// cannot load. Its source is https://github.com/abner/quickjs-c-bridge.

#include <math.h>
#include <malloc.h>

// On ARM64, MSVC treats these as intrinsics, so QuickJS's Math function table
// cannot take their addresses ("C2099: initializer is not a constant").
// Use the CRT functions instead.
#pragma function(fabs, floor, ceil, sqrt, acos, asin, atan, atan2, cos, exp, log, sin, tan, cosh, sinh, tanh, log2, log10)

// QuickJS calls alloca(), which only links as _alloca on ARM64.
#ifndef alloca
#define alloca _alloca
#endif
