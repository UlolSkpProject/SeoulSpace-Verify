#pragma once

#include <ruby.h>
#include <manifold/manifold.h>

namespace SeoulSpaceVerifyNative
{
manifold::Manifold manifold_from_ruby_solid
(
    VALUE solid_id_value,
    VALUE vertex_buffer,
    VALUE triangle_buffer,
    VALUE transform_buffer
);

double manifold_volume_m3(const manifold::Manifold& solid);
const char* manifold_error_name(manifold::Manifold::Error error);
} // namespace SeoulSpaceVerifyNative

VALUE native_solid_volume_m3
(
    VALUE self,
    VALUE solid_id,
    VALUE vertex_buffer,
    VALUE triangle_buffer,
    VALUE transform_buffer
);

extern "C" __declspec(dllexport) void Init_seoulspace_verify_native();
