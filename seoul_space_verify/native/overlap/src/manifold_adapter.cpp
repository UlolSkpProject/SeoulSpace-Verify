#include "manifold_adapter.h"
#include "overlap_thickness.h"

#include <manifold/mesh.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <stdexcept>
#include <utility>

namespace
{
constexpr double CUBIC_INCH_TO_CUBIC_METER = 0.000016387064;
double linear_determinant(const double* matrix)
{
    return matrix[0] * (matrix[5] * matrix[10] - matrix[9] * matrix[6])
        - matrix[4] * (matrix[1] * matrix[10] - matrix[9] * matrix[2])
        + matrix[8] * (matrix[1] * matrix[6] - matrix[5] * matrix[2]);
}

bool apply_sketchup_transform(std::vector<double>& vertices, const double* matrix)
{
    constexpr double MIN_HOMOGENEOUS_W = 1.0e-15;
    for (std::size_t offset = 0; offset < vertices.size(); offset += 3)
    {
        const double x = vertices[offset];
        const double y = vertices[offset + 1];
        const double z = vertices[offset + 2];
        double transformed_x = matrix[0] * x + matrix[4] * y + matrix[8] * z + matrix[12];
        double transformed_y = matrix[1] * x + matrix[5] * y + matrix[9] * z + matrix[13];
        double transformed_z = matrix[2] * x + matrix[6] * y + matrix[10] * z + matrix[14];
        const double transformed_w = matrix[3] * x + matrix[7] * y + matrix[11] * z + matrix[15];
        if (!std::isfinite(transformed_w) || std::abs(transformed_w) < MIN_HOMOGENEOUS_W)
        {
            return false;
        }
        if (transformed_w != 1.0)
        {
            transformed_x /= transformed_w;
            transformed_y /= transformed_w;
            transformed_z /= transformed_w;
        }
        if (!std::isfinite(transformed_x) || !std::isfinite(transformed_y) || !std::isfinite(transformed_z))
        {
            return false;
        }
        vertices[offset] = transformed_x;
        vertices[offset + 1] = transformed_y;
        vertices[offset + 2] = transformed_z;
    }
    return true;
}
} // namespace

namespace SeoulSpaceVerifyNative
{
bool is_positive_overlap_volume(double cubic_meter_volume)
{
    return std::isfinite(cubic_meter_volume) && cubic_meter_volume > 0.0;
}

std::optional<manifold::Manifold> build_manifold(ParsedSolid solid)
{
    if (solid.key.empty() || solid.vertices.empty() || solid.vertices.size() % 3 != 0 ||
        solid.triangles.empty() || solid.triangles.size() % 3 != 0)
    {
        return std::nullopt;
    }
    const std::size_t vertex_count = solid.vertices.size() / 3;
    if (std::any_of(solid.triangles.begin(), solid.triangles.end(), [vertex_count](std::uint64_t index) {
            return index >= vertex_count;
        }))
    {
        return std::nullopt;
    }
    if (!apply_sketchup_transform(solid.vertices, solid.transform))
    {
        return std::nullopt;
    }
    if (linear_determinant(solid.transform) < 0.0)
    {
        for (std::size_t offset = 0; offset < solid.triangles.size(); offset += 3)
        {
            std::swap(solid.triangles[offset + 1], solid.triangles[offset + 2]);
        }
    }

    manifold::MeshGL64 mesh;
    mesh.numProp = 3;
    mesh.vertProperties = std::move(solid.vertices);
    mesh.triVerts = std::move(solid.triangles);
    manifold::Manifold result(mesh);
    if (result.Status() != manifold::Manifold::Error::NoError)
    {
        return std::nullopt;
    }
    return result;
}

std::optional<OverlapResult> intersect_manifolds(
    const manifold::Manifold& first,
    const manifold::Manifold& second,
    double thin_threshold,
    double direct_overlap_threshold,
    OverlapDisposition* disposition
)
{
    if (!std::isfinite(thin_threshold) || thin_threshold <= 0.0)
    {
        throw std::invalid_argument("thin threshold must be finite and positive");
    }
    if (!std::isfinite(direct_overlap_threshold) || direct_overlap_threshold <= thin_threshold)
    {
        throw std::invalid_argument("direct overlap threshold must be greater than the thin threshold");
    }

    manifold::Manifold intersection = first ^ second;
    if (intersection.Status() != manifold::Manifold::Error::NoError)
    {
        throw std::runtime_error("Manifold intersection failed");
    }
    if (intersection.IsEmpty())
    {
        if (disposition)
        {
            *disposition = OverlapDisposition::NonPositiveVolume;
        }
        return std::nullopt;
    }

    std::vector<manifold::Manifold> components = intersection.Decompose();
    if (components.empty())
    {
        if (disposition)
        {
            *disposition = OverlapDisposition::Uncertain;
        }
        components.push_back(intersection);
    }

    std::vector<manifold::Manifold> retained_components;
    retained_components.reserve(components.size());
    double retained_volume = 0.0;
    bool has_positive_component = false;
    bool has_direct_component = false;
    bool has_uncertain_component = false;

    for (const manifold::Manifold& component : components)
    {
        const double component_volume = component.Volume() * CUBIC_INCH_TO_CUBIC_METER;
        if (!is_positive_overlap_volume(component_volume))
        {
            continue;
        }
        has_positive_component = true;

        const ThicknessResult thin_classification = classify_overlap_thickness(
            component,
            thin_threshold
        );
        if (thin_classification == ThicknessResult::Thin)
        {
            continue;
        }

        const ThicknessResult direct_classification = classify_overlap_thickness(
            component,
            direct_overlap_threshold
        );
        if (direct_classification == ThicknessResult::Thick)
        {
            has_direct_component = true;
        }
        else if (thin_classification == ThicknessResult::Thick &&
                 direct_classification == ThicknessResult::Thin)
        {
            // This component remains a second-stage verification candidate.
        }
        else
        {
            has_uncertain_component = true;
        }

        retained_volume += component_volume;
        retained_components.push_back(component);
    }

    if (retained_components.empty())
    {
        if (disposition)
        {
            *disposition = has_positive_component
                ? OverlapDisposition::Thin
                : OverlapDisposition::NonPositiveVolume;
        }
        return std::nullopt;
    }

    if (disposition)
    {
        *disposition = has_direct_component
            ? OverlapDisposition::DirectOverlap
            : (has_uncertain_component
                ? OverlapDisposition::Uncertain
                : OverlapDisposition::Thick);
    }

    manifold::Manifold retained = retained_components.size() == 1
        ? retained_components.front()
        : manifold::Manifold::Compose(retained_components);
    if (retained.Status() != manifold::Manifold::Error::NoError)
    {
        throw std::runtime_error("Manifold overlap component composition failed");
    }

    manifold::MeshGL64 mesh = retained.GetMeshGL64();
    OverlapResult result;
    result.volume = retained_volume;
    result.direct_overlap = has_direct_component;
    result.vertices.reserve(static_cast<std::size_t>(mesh.NumVert()) * 3);
    for (std::size_t index = 0; index < static_cast<std::size_t>(mesh.NumVert()); ++index)
    {
        const auto point = mesh.GetVertPos(index);
        result.vertices.push_back(point.x);
        result.vertices.push_back(point.y);
        result.vertices.push_back(point.z);
    }
    result.triangles.assign(mesh.triVerts.begin(), mesh.triVerts.end());
    return result;
}
} // namespace SeoulSpaceVerifyNative
