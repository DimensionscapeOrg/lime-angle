lime-angle
==========

ANGLE, which runs OpenGL ES on Direct3D 11, built for 64-bit and 32-bit Windows. Lime uses it in place of the GPU's own OpenGL in applications built with the `angle` define, where it gives an OpenGL ES 3.0 context.

Lime includes this library itself on Windows when `angle` is defined, and copies `libEGL.dll` and `libGLESv2.dll` beside the executable from the folder for its architecture:

 * `ndll/Windows64/`, for x64
 * `ndll/Windows/`, for x86

Lime's native library has to be rebuilt with the define as well, which builds it against the headers in `include/`:

    lime rebuild windows -Dangle

ANGLE compiles shaders with the `d3dcompiler_47.dll` that comes with Windows 10 and later, so it is not included. Where a GPU's Direct3D feature level is too old for OpenGL ES 3.0, Lime asks ANGLE for 2.0.

    haxelib install lime-angle


Source
======

ANGLE has no binary releases, so these are built here. The binaries are ANGLE at the commit in `ANGLE_COMMIT`, the head of the `chromium/8127` branch that Chrome 158 was released from, built for x64 and x86 by `scripts/Build.hx` with only the Direct3D 11 back end and with the C runtime linked in. The `Build ANGLE` workflow runs the script on GitHub Actions, and the files here come from its `lime-angle` artifact. The headers in `include/` are ANGLE's own at that commit.

The script runs with Haxe 4, from this folder, on Windows:

    haxe -cp scripts --run Build windows x64

`haxe -cp scripts --run Build package <build folder>...` puts builds together as they are here. The script's own comment lists what a build needs.

To move to another ANGLE, change `ANGLE_COMMIT`, and replace `ndll/`, `include/` and `LICENSE.md` with what the workflow builds.


License
=======

ANGLE is under a BSD license. See [LICENSE.md](LICENSE.md) for it and the licenses of what ANGLE is built with.
