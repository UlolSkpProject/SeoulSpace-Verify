#include "edge_checker.h"

#include <algorithm>
#include <cmath>

namespace
{
using namespace SeoulSpaceVerifyEdgeNative;

constexpr double GEOMETRY_TOLERANCE = 1.0e-9;
constexpr double UV_TOLERANCE = 1.0e-5;

bool close(double first, double second, double tolerance)
{
    return std::abs(first - second) <= tolerance;
}

bool coplanar(const FaceData& first, const FaceData& second)
{
    const double first_length = std::sqrt(
        first.plane[0] * first.plane[0] + first.plane[1] * first.plane[1] + first.plane[2] * first.plane[2]
    );
    const double second_length = std::sqrt(
        second.plane[0] * second.plane[0] + second.plane[1] * second.plane[1] +
        second.plane[2] * second.plane[2]
    );
    if (first_length <= GEOMETRY_TOLERANCE || second_length <= GEOMETRY_TOLERANCE)
    {
        return false;
    }
    std::array<double, 4> normalized_first{};
    std::array<double, 4> normalized_second{};
    for (std::size_t index = 0; index < 4; ++index)
    {
        normalized_first[index] = first.plane[index] / first_length;
        normalized_second[index] = second.plane[index] / second_length;
    }
    bool same = true;
    bool opposite = true;
    for (std::size_t index = 0; index < 4; ++index)
    {
        same = same && close(normalized_first[index], normalized_second[index], GEOMETRY_TOLERANCE);
        opposite = opposite && close(normalized_first[index], -normalized_second[index], GEOMETRY_TOLERANCE);
    }
    return same || opposite;
}

std::uint64_t effective_material(const FaceData& face, const PlacementData& placement)
{
    return face.direct_material_id == NO_MATERIAL ? placement.inherited_material_id : face.direct_material_id;
}

bool uv_equivalent(const UvSnapshot& uv)
{
    if (!uv.valid)
    {
        return false;
    }
    const double offset_u = uv.values[6] - uv.values[0];
    const double offset_v = uv.values[7] - uv.values[1];
    if (!close(offset_u, std::round(offset_u), UV_TOLERANCE) ||
        !close(offset_v, std::round(offset_v), UV_TOLERANCE))
    {
        return false;
    }
    for (std::size_t sample = 1; sample < 3; ++sample)
    {
        const std::size_t first = sample * 2;
        const std::size_t second = 6 + sample * 2;
        if (!close(uv.values[first] - uv.values[0], uv.values[second] - uv.values[6], UV_TOLERANCE) ||
            !close(uv.values[first + 1] - uv.values[1], uv.values[second + 1] - uv.values[7], UV_TOLERANCE))
        {
            return false;
        }
    }
    return true;
}
} // namespace

namespace SeoulSpaceVerifyEdgeNative
{
EdgeClassification classify_edge(const GeometryData& geometry, const EdgeData& edge)
{
    if (edge.adjacent_face_count != 2 || edge.first_face >= geometry.faces.size() ||
        edge.second_face >= geometry.faces.size())
    {
        return EdgeClassification::normal;
    }
    const FaceData& first = geometry.faces[static_cast<std::size_t>(edge.first_face)];
    const FaceData& second = geometry.faces[static_cast<std::size_t>(edge.second_face)];
    if (!coplanar(first, second))
    {
        return EdgeClassification::normal;
    }

    bool unnecessary_in_every_placement = true;
    for (const PlacementData& placement : geometry.placements)
    {
        const std::uint64_t first_material = effective_material(first, placement);
        const std::uint64_t second_material = effective_material(second, placement);
        if (first_material != second_material)
        {
            unnecessary_in_every_placement = false;
            break;
        }
        const auto material = geometry.textured_by_material.find(first_material);
        const bool textured = material != geometry.textured_by_material.end() && material->second;
        if (textured && !uv_equivalent(edge.uv))
        {
            unnecessary_in_every_placement = false;
            break;
        }
    }
    if (unnecessary_in_every_placement)
    {
        return EdgeClassification::unnecessary;
    }
    return edge.soft ? EdgeClassification::soft : EdgeClassification::normal;
}

GeometryResult check_geometry(const GeometryData& geometry)
{
    GeometryResult result;
    for (const EdgeData& edge : geometry.edges)
    {
        const EdgeClassification classification = classify_edge(geometry, edge);
        if (classification == EdgeClassification::unnecessary)
        {
            result.unnecessary_edge_ids.push_back(edge.persistent_id);
        }
        else if (classification == EdgeClassification::soft)
        {
            result.soft_edge_ids.push_back(edge.persistent_id);
        }
    }
    return result;
}
} // namespace SeoulSpaceVerifyEdgeNative
