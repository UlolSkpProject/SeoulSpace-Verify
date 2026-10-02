#pragma once

#include <ruby.h>

extern "C" __declspec(dllexport) void Init_seoulspace_verify_native();

VALUE native_solid_volume_m3(
    VALUE self,
    VALUE solid_id,
    VALUE vertex_buffer,
    VALUE triangle_buffer,
    VALUE transform_buffer);
