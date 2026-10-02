#pragma once
#include <ruby.h>

extern "C" __declspec(dllexport) void Init_seoulspace_verify_native();
VALUE native_vertices_to_string(VALUE self, VALUE vertices);
