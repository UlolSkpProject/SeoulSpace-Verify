#include "get_intersect.h"
#include "get_volume.h"

#include <manifold/manifold.h>

#include <cmath>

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
