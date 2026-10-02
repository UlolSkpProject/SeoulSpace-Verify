#include "get_intersect.h"
#include "get_volume.h"

#include <manifold/manifold.h>
#include <manifold/mesh.h>

#include <cmath>
#include <cstdint>
#include <limits>
#include <vector>

namespace
{
manifold::Manifold build_intersection(
    VALUE first_solid_id,
    VALUE first_vertex_buffer,
    VALUE first_triangle_buffer,
    VALUE first_transform_buffer,
    VALUE second_solid_id,
    VALUE second_vertex_buffer,
    VALUE second_triangle_buffer,
    VALUE second_transform_buffer)
{
    manifold::Manifold first =
        SeoulSpaceVerifyNative::manifold_from_ruby_solid(
            first_solid_id,
            first_vertex_buffer,
            first_triangle_buffer,
            first_transform_buffer);

    manifold::Manifold second =
        SeoulSpaceVerifyNative::manifold_from_ruby_solid(
            second_solid_id,
            second_vertex_buffer,
            second_triangle_buffer,
            second_transform_buffer);

    manifold::Manifold intersection = first ^ second;
    const manifold::Manifold::Error status = intersection.Status();

    if (status != manifold::Manifold::Error::NoError)
    {
        rb_raise(
            rb_eRuntimeError,
            "Manifold intersection failed (%s)",
            SeoulSpaceVerifyNative::manifold_error_name(status));
    }

    return intersection;
}

template <typename T>
VALUE vector_to_binary_string(const std::vector<T>& values)
{
    if (values.empty())
    {
        return rb_str_new("", 0);
    }

    const std::size_t byte_count = values.size() * sizeof(T);
    if (byte_count > static_cast<std::size_t>(std::numeric_limits<long>::max()))
    {
        rb_raise(rb_eRangeError, "native intersection buffer is too large");
    }

    return rb_str_new(
        reinterpret_cast<const char*>(values.data()),
        static_cast<long>(byte_count));
}

VALUE empty_intersection_result()
{
    VALUE result = rb_ary_new_capa(3);
    rb_ary_push(result, DBL2NUM(0.0));
    rb_ary_push(result, rb_str_new("", 0));
    rb_ary_push(result, rb_str_new("", 0));
    return result;
}
} // namespace

VALUE native_intersect_volume_m3(
    VALUE self,
    VALUE first_solid_id,
    VALUE first_vertex_buffer,
    VALUE first_triangle_buffer,
    VALUE first_transform_buffer,
    VALUE second_solid_id,
    VALUE second_vertex_buffer,
    VALUE second_triangle_buffer,
    VALUE second_transform_buffer)
{
    (void)self;

    manifold::Manifold intersection =
        build_intersection(
            first_solid_id,
            first_vertex_buffer,
            first_triangle_buffer,
            first_transform_buffer,
            second_solid_id,
            second_vertex_buffer,
            second_triangle_buffer,
            second_transform_buffer);

    if (intersection.IsEmpty())
    {
        return DBL2NUM(0.0);
    }

    const double volume_m3 =
        SeoulSpaceVerifyNative::manifold_volume_m3(intersection);

    if (volume_m3 <= 0.0 || !std::isfinite(volume_m3))
    {
        return DBL2NUM(0.0);
    }

    return DBL2NUM(volume_m3);
}

VALUE native_intersect_geometry(
    VALUE self,
    VALUE first_solid_id,
    VALUE first_vertex_buffer,
    VALUE first_triangle_buffer,
    VALUE first_transform_buffer,
    VALUE second_solid_id,
    VALUE second_vertex_buffer,
    VALUE second_triangle_buffer,
    VALUE second_transform_buffer)
{
    (void)self;

    manifold::Manifold intersection =
        build_intersection(
            first_solid_id,
            first_vertex_buffer,
            first_triangle_buffer,
            first_transform_buffer,
            second_solid_id,
            second_vertex_buffer,
            second_triangle_buffer,
            second_transform_buffer);

    if (intersection.IsEmpty())
    {
        return empty_intersection_result();
    }

    const double volume_m3 =
        SeoulSpaceVerifyNative::manifold_volume_m3(intersection);

    if (volume_m3 <= 0.0 || !std::isfinite(volume_m3))
    {
        return empty_intersection_result();
    }

    manifold::MeshGL64 mesh = intersection.GetMeshGL64();

    std::vector<double> vertices;
    vertices.reserve(static_cast<std::size_t>(mesh.NumVert()) * 3);

    for (std::size_t index = 0;
         index < static_cast<std::size_t>(mesh.NumVert());
         ++index)
    {
        const auto point = mesh.GetVertPos(index);
        vertices.push_back(point.x);
        vertices.push_back(point.y);
        vertices.push_back(point.z);
    }

    std::vector<std::uint64_t> triangles(
        mesh.triVerts.begin(),
        mesh.triVerts.end());

    VALUE result = rb_ary_new_capa(3);
    rb_ary_push(result, DBL2NUM(volume_m3));
    rb_ary_push(result, vector_to_binary_string(vertices));
    rb_ary_push(result, vector_to_binary_string(triangles));

    return result;
}
