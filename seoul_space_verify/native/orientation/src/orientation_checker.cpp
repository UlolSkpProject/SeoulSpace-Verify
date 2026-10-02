#include "orientation_checker.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <unordered_map>
#include <utility>
#include <vector>

namespace
{
using namespace SeoulSpaceVerifyOrientationNative;

constexpr double VOLUME_EPSILON = 1.0e-9;
constexpr double RAY_EPSILON = 1.0e-9;
constexpr std::array<Vec3, 3> RAY_DIRECTIONS = {
    Vec3{1.0, 0.371, 0.529},
    Vec3{0.419, 1.0, 0.613},
    Vec3{0.557, 0.293, 1.0}
};

struct EdgeKey
{
    std::uint64_t first = 0;
    std::uint64_t second = 0;

    bool operator==(const EdgeKey& other) const
    {
        return first == other.first && second == other.second;
    }
};

struct EdgeKeyHash
{
    std::size_t operator()(const EdgeKey& key) const
    {
        const std::size_t first = std::hash<std::uint64_t>{}(key.first);
        const std::size_t second = std::hash<std::uint64_t>{}(key.second);
        return first ^ (second + 0x9e3779b9 + (first << 6) + (first >> 2));
    }
};

struct IncidentFace
{
    std::size_t face_index = 0;
    int direction = 0;
};

struct AdjacentFace
{
    std::size_t face_index = 0;
    int relation = 0;
};

using EdgeMap = std::unordered_map<EdgeKey, std::vector<IncidentFace>, EdgeKeyHash>;
using Adjacency = std::vector<std::vector<AdjacentFace>>;

Vec3 subtract(const Vec3& left, const Vec3& right)
{
    return Vec3{left.x - right.x, left.y - right.y, left.z - right.z};
}

Vec3 cross(const Vec3& left, const Vec3& right)
{
    return Vec3{
        left.y * right.z - left.z * right.y,
        left.z * right.x - left.x * right.z,
        left.x * right.y - left.y * right.x
    };
}

double dot(const Vec3& left, const Vec3& right)
{
    return left.x * right.x + left.y * right.y + left.z * right.z;
}

EdgeMap build_edge_map(const SolidData& solid)
{
    EdgeMap edges;
    for (std::size_t face_index = 0; face_index < solid.faces.size(); ++face_index)
    {
        for (const std::vector<std::uint64_t>& loop : solid.faces[face_index].loops)
        {
            if (loop.size() < 2)
            {
                continue;
            }
            for (std::size_t vertex_index = 0; vertex_index < loop.size(); ++vertex_index)
            {
                const std::uint64_t from = loop[vertex_index];
                const std::uint64_t to = loop[(vertex_index + 1) % loop.size()];
                if (from == to)
                {
                    continue;
                }
                const EdgeKey key{std::min(from, to), std::max(from, to)};
                const int direction = from == key.first ? 1 : -1;
                edges[key].push_back(IncidentFace{face_index, direction});
            }
        }
    }
    return edges;
}

Adjacency build_adjacency(const SolidData& solid)
{
    Adjacency adjacency(solid.faces.size());
    const EdgeMap edges = build_edge_map(solid);
    for (const auto& entry : edges)
    {
        const std::vector<IncidentFace>& incidents = entry.second;
        for (std::size_t first = 0; first < incidents.size(); ++first)
        {
            for (std::size_t second = first + 1; second < incidents.size(); ++second)
            {
                const IncidentFace& left = incidents[first];
                const IncidentFace& right = incidents[second];
                if (left.face_index == right.face_index)
                {
                    continue;
                }
                const int relation = -left.direction * right.direction;
                adjacency[left.face_index].push_back(AdjacentFace{right.face_index, relation});
                adjacency[right.face_index].push_back(AdjacentFace{left.face_index, relation});
            }
        }
    }
    return adjacency;
}

std::vector<std::vector<std::size_t>> face_components(const Adjacency& adjacency)
{
    std::vector<bool> remaining(adjacency.size(), true);
    std::vector<std::vector<std::size_t>> components;
    for (std::size_t seed = 0; seed < adjacency.size(); ++seed)
    {
        if (!remaining[seed])
        {
            continue;
        }
        remaining[seed] = false;
        std::vector<std::size_t> component;
        std::vector<std::size_t> stack{seed};
        while (!stack.empty())
        {
            const std::size_t face = stack.back();
            stack.pop_back();
            component.push_back(face);
            for (const AdjacentFace& adjacent : adjacency[face])
            {
                if (remaining[adjacent.face_index])
                {
                    remaining[adjacent.face_index] = false;
                    stack.push_back(adjacent.face_index);
                }
            }
        }
        components.push_back(std::move(component));
    }
    return components;
}

bool propagated_orientation_signs
(
    const std::vector<std::size_t>& component,
    const Adjacency& adjacency,
    std::vector<int>& signs
)
{
    if (component.empty())
    {
        return true;
    }
    signs.assign(adjacency.size(), 0);
    signs[component.front()] = 1;
    std::vector<std::size_t> stack{component.front()};
    while (!stack.empty())
    {
        const std::size_t face = stack.back();
        stack.pop_back();
        for (const AdjacentFace& adjacent : adjacency[face])
        {
            const int expected = signs[face] * adjacent.relation;
            int& neighbor_sign = signs[adjacent.face_index];
            if (neighbor_sign != 0 && neighbor_sign != expected)
            {
                return false;
            }
            if (neighbor_sign == 0)
            {
                neighbor_sign = expected;
                stack.push_back(adjacent.face_index);
            }
        }
    }
    return std::all_of(component.begin(), component.end(), [&signs](std::size_t face) {
        return signs[face] != 0;
    });
}

double triangle_signed_volume(const Triangle& triangle)
{
    return dot(triangle[0], cross(triangle[1], triangle[2])) / 6.0;
}

double shell_signed_volume
(
    const SolidData& solid,
    const std::vector<std::size_t>& component,
    const std::vector<int>& signs
)
{
    double volume = 0.0;
    for (std::size_t face_index : component)
    {
        double face_volume = 0.0;
        for (const Triangle& triangle : solid.faces[face_index].triangles)
        {
            face_volume += triangle_signed_volume(triangle);
        }
        volume += static_cast<double>(signs[face_index]) * face_volume;
    }
    return volume;
}

bool ray_triangle_distance
(
    const Vec3& origin,
    const Vec3& direction,
    const Triangle& triangle,
    double& distance
)
{
    const Vec3 edge1 = subtract(triangle[1], triangle[0]);
    const Vec3 edge2 = subtract(triangle[2], triangle[0]);
    const Vec3 h = cross(direction, edge2);
    const double determinant = dot(edge1, h);
    if (std::abs(determinant) <= RAY_EPSILON)
    {
        return false;
    }
    const double inverse = 1.0 / determinant;
    const Vec3 s = subtract(origin, triangle[0]);
    const double u = inverse * dot(s, h);
    if (u < -RAY_EPSILON || u > 1.0 + RAY_EPSILON)
    {
        return false;
    }
    const Vec3 q = cross(s, edge1);
    const double v = inverse * dot(direction, q);
    if (v < -RAY_EPSILON || u + v > 1.0 + RAY_EPSILON)
    {
        return false;
    }
    distance = inverse * dot(edge2, q);
    return distance > RAY_EPSILON;
}

std::size_t ray_crossing_count
(
    const SolidData& solid,
    const std::vector<std::size_t>& component,
    const Vec3& point,
    const Vec3& direction
)
{
    std::vector<double> distances;
    for (std::size_t face_index : component)
    {
        for (const Triangle& triangle : solid.faces[face_index].triangles)
        {
            double distance = 0.0;
            if (ray_triangle_distance(point, direction, triangle, distance))
            {
                distances.push_back(distance);
            }
        }
    }
    std::sort(distances.begin(), distances.end());
    std::size_t unique_count = 0;
    double previous = 0.0;
    for (double distance : distances)
    {
        if (unique_count == 0 || std::abs(distance - previous) > RAY_EPSILON)
        {
            previous = distance;
            ++unique_count;
        }
    }
    return unique_count;
}

bool shell_contains_point
(
    const SolidData& solid,
    const std::vector<std::size_t>& component,
    const Vec3& point
)
{
    std::size_t inside_votes = 0;
    for (const Vec3& direction : RAY_DIRECTIONS)
    {
        if (ray_crossing_count(solid, component, point, direction) % 2 == 1)
        {
            ++inside_votes;
        }
    }
    return inside_votes >= 2;
}

bool representative_point
(
    const SolidData& solid,
    const std::vector<std::size_t>& component,
    Vec3& point
)
{
    if (component.empty())
    {
        return false;
    }
    const FaceData& face = solid.faces[component.front()];
    if (face.loops.empty() || face.loops.front().empty())
    {
        return false;
    }
    const std::uint64_t vertex_index = face.loops.front().front();
    if (vertex_index >= solid.topology_vertices.size())
    {
        return false;
    }
    point = solid.topology_vertices[static_cast<std::size_t>(vertex_index)];
    return true;
}
} // namespace

namespace SeoulSpaceVerifyOrientationNative
{
OrientationResult check_orientation(const SolidData& solid)
{
    OrientationResult result;
    if (solid.faces.empty())
    {
        return result;
    }
    const Adjacency adjacency = build_adjacency(solid);
    const std::vector<std::vector<std::size_t>> components = face_components(adjacency);
    for (std::size_t component_index = 0; component_index < components.size(); ++component_index)
    {
        const std::vector<std::size_t>& component = components[component_index];
        std::vector<int> signs;
        if (!propagated_orientation_signs(component, adjacency, signs))
        {
            continue;
        }
        const double volume = shell_signed_volume(solid, component, signs);
        if (std::abs(volume) <= VOLUME_EPSILON)
        {
            continue;
        }
        Vec3 point;
        if (!representative_point(solid, component, point))
        {
            return OrientationResult{};
        }
        std::size_t depth = 0;
        for (std::size_t candidate_index = 0; candidate_index < components.size(); ++candidate_index)
        {
            if (candidate_index != component_index && shell_contains_point(solid, components[candidate_index], point))
            {
                ++depth;
            }
        }
        const bool wants_positive_volume = depth % 2 == 0;
        const bool reverse_all = wants_positive_volume ? volume < 0.0 : volume > 0.0;
        for (std::size_t face_index : component)
        {
            if ((reverse_all && signs[face_index] == 1) || (!reverse_all && signs[face_index] == -1))
            {
                result.reversed_face_ids.push_back(solid.faces[face_index].persistent_id);
            }
        }
    }
    return result;
}
} // namespace SeoulSpaceVerifyOrientationNative
