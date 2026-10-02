#pragma once

#include <ruby.h>

VALUE native_intersect_volume_m3
(
    VALUE self,
    VALUE first_solid_id,
    VALUE first_vertex_buffer,
    VALUE first_triangle_buffer,
    VALUE first_transform_buffer,
    VALUE second_solid_id,
    VALUE second_vertex_buffer,
    VALUE second_triangle_buffer,
    VALUE second_transform_buffer
);

VALUE native_intersect_geometry
(
    VALUE self,
    VALUE first_solid_id,
    VALUE first_vertex_buffer,
    VALUE first_triangle_buffer,
    VALUE first_transform_buffer,
    VALUE second_solid_id,
    VALUE second_vertex_buffer,
    VALUE second_triangle_buffer,
    VALUE second_transform_buffer
);
