#include "get_volume.h"
#include "get_intersect.h"

#include <manifold/mesh.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

namespace
{
constexpr double CUBIC_INCH_TO_CUBIC_METER = 0.000016387064;

template <typename T>
std::vector<T> copy_binary_buffer(VALUE buffer, const char* name)
{
    Check_Type(buffer, T_STRING);

    const long byte_count = RSTRING_LEN(buffer);
    if (byte_count < 0 ||
        static_cast<unsigned long long>(byte_count) % sizeof(T) != 0)
    {
        rb_raise(
            rb_eArgError,
            "%s byte length is not a multiple of element size",
            name);
    }

    const std::size_t element_count =
        static_cast<std::size_t>(byte_count) / sizeof(T);

    std::vector<T> values(element_count);
    if (byte_count > 0)
    {
        std::memcpy(
            values.data(),
            RSTRING_PTR(buffer),
            static_cast<std::size_t>(byte_count));
    }

    return values;
}

double linear_determinant(const std::array<double, 16>& matrix)
{
    return
        matrix[0] * (matrix[5] * matrix[10] - matrix[9] * matrix[6]) -
        matrix[4] * (matrix[1] * matrix[10] - matrix[9] * matrix[2]) +
        matrix[8] * (matrix[1] * matrix[6] - matrix[5] * matrix[2]);
}

void apply_sketchup_transform(
    std::vector<double>& vertices,
    const std::array<double, 16>& matrix)
{
    constexpr double MIN_HOMOGENEOUS_W = 1.0e-15;

    for (std::size_t offset = 0; offset < vertices.size(); offset += 3)
    {
        const double x = vertices[offset];
        const double y = vertices[offset + 1];
        const double z = vertices[offset + 2];

        double transformed_x =
            matrix[0] * x + matrix[4] * y + matrix[8] * z + matrix[12];
        double transformed_y =
            matrix[1] * x + matrix[5] * y + matrix[9] * z + matrix[13];
        double transformed_z =
            matrix[2] * x + matrix[6] * y + matrix[10] * z + matrix[14];
        const double transformed_w =
            matrix[3] * x + matrix[7] * y + matrix[11] * z + matrix[15];

        if (std::abs(transformed_w) < MIN_HOMOGENEOUS_W)
        {
            rb_raise(rb_eArgError, "transform produced a zero homogeneous W");
        }

        if (transformed_w != 1.0)
        {
            transformed_x /= transformed_w;
            transformed_y /= transformed_w;
            transformed_z /= transformed_w;
        }

        vertices[offset] = transformed_x;
        vertices[offset + 1] = transformed_y;
        vertices[offset + 2] = transformed_z;
    }
}
} // namespace

namespace SeoulSpaceVerifyNative
{
const char* manifold_error_name(manifold::Manifold::Error error)
{
    using Error = manifold::Manifold::Error;

    switch (error)
    {
    case Error::NoError:
        return "NoError";
    case Error::NonFiniteVertex:
        return "NonFiniteVertex";
    case Error::NotManifold:
        return "NotManifold";
    case Error::VertexOutOfBounds:
        return "VertexOutOfBounds";
    case Error::PropertiesWrongLength:
        return "PropertiesWrongLength";
    case Error::MissingPositionProperties:
        return "MissingPositionProperties";
    case Error::MergeVectorsDifferentLengths:
        return "MergeVectorsDifferentLengths";
    case Error::MergeIndexOutOfBounds:
        return "MergeIndexOutOfBounds";
    case Error::TransformWrongLength:
        return "TransformWrongLength";
    case Error::RunIndexWrongLength:
        return "RunIndexWrongLength";
    case Error::FaceIDWrongLength:
        return "FaceIDWrongLength";
    case Error::InvalidConstruction:
        return "InvalidConstruction";
    case Error::ResultTooLarge:
        return "ResultTooLarge";
    case Error::InvalidTangents:
        return "InvalidTangents";
    case Error::Cancelled:
        return "Cancelled";
    default:
        return "Unknown";
    }
}

manifold::Manifold manifold_from_ruby_solid(
    VALUE solid_id_value,
    VALUE vertex_buffer,
    VALUE triangle_buffer,
    VALUE transform_buffer)
{
    const unsigned long long solid_id = NUM2ULL(solid_id_value);

    std::vector<double> vertices =
        copy_binary_buffer<double>(vertex_buffer, "vertex_buffer");
    std::vector<std::uint64_t> triangles =
        copy_binary_buffer<std::uint64_t>(triangle_buffer, "triangle_buffer");
    std::vector<double> transform_values =
        copy_binary_buffer<double>(transform_buffer, "transform_buffer");

    if (vertices.empty() || vertices.size() % 3 != 0)
    {
        rb_raise(
            rb_eArgError,
            "solid %llu: vertex buffer must contain xyz triples",
            solid_id);
    }

    if (triangles.empty() || triangles.size() % 3 != 0)
    {
        rb_raise(
            rb_eArgError,
            "solid %llu: triangle buffer must contain index triples",
            solid_id);
    }

    if (transform_values.size() != 16)
    {
        rb_raise(
            rb_eArgError,
            "solid %llu: transform buffer must contain exactly 16 doubles",
            solid_id);
    }

    const std::size_t vertex_count = vertices.size() / 3;
    for (std::uint64_t index : triangles)
    {
        if (index >= vertex_count)
        {
            rb_raise(
                rb_eArgError,
                "solid %llu: triangle index %llu is outside vertex range",
                solid_id,
                static_cast<unsigned long long>(index));
        }
    }

    std::array<double, 16> transform{};
    std::copy(transform_values.begin(), transform_values.end(), transform.begin());

    apply_sketchup_transform(vertices, transform);

    if (linear_determinant(transform) < 0.0)
    {
        for (std::size_t offset = 0; offset < triangles.size(); offset += 3)
        {
            std::swap(triangles[offset + 1], triangles[offset + 2]);
        }
    }

    manifold::MeshGL64 mesh;
    mesh.numProp = 3;
    mesh.vertProperties = std::move(vertices);
    mesh.triVerts = std::move(triangles);

    manifold::Manifold solid(mesh);
    const manifold::Manifold::Error status = solid.Status();

    if (status != manifold::Manifold::Error::NoError)
    {
        rb_raise(
            rb_eRuntimeError,
            "solid %llu: Manifold rejected mesh (%s)",
            solid_id,
            manifold_error_name(status));
    }

    return solid;
}

double manifold_volume_m3(const manifold::Manifold& solid)
{
    const double volume_cubic_inches = std::abs(solid.Volume());
    const double volume_m3 =
        volume_cubic_inches * CUBIC_INCH_TO_CUBIC_METER;

    if (!std::isfinite(volume_m3))
    {
        rb_raise(
            rb_eRuntimeError,
            "calculated volume is not finite");
    }

    return volume_m3;
}
} // namespace SeoulSpaceVerifyNative

VALUE native_solid_volume_m3(
    VALUE self,
    VALUE solid_id_value,
    VALUE vertex_buffer,
    VALUE triangle_buffer,
    VALUE transform_buffer)
{
    (void)self;

    manifold::Manifold solid =
        SeoulSpaceVerifyNative::manifold_from_ruby_solid(
            solid_id_value,
            vertex_buffer,
            triangle_buffer,
            transform_buffer);

    return DBL2NUM(
        SeoulSpaceVerifyNative::manifold_volume_m3(solid));
}

extern "C" __declspec(dllexport)
void Init_seoulspace_verify_native()
{
    VALUE root_module = rb_define_module("SeoulSpaceVerify");
    VALUE native_module = rb_define_module_under(root_module, "Native");

    rb_define_singleton_method(
        native_module,
        "solid_volume_m3",
        native_solid_volume_m3,
        4);

    rb_define_singleton_method(
        native_module,
        "intersect_volume_m3",
        native_intersect_volume_m3,
        8);

    rb_define_singleton_method(
        native_module,
        "intersect_geometry",
        native_intersect_geometry,
        8);
}
