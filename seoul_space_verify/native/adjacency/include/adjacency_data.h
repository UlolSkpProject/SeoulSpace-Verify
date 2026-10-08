#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace SeoulSpaceVerifyAdjacencyNative
{
struct Vec3
{
    double x = 0;
    double y = 0;
    double z = 0;
};

struct Aabb
{
    Vec3 minimum;
    Vec3 maximum;
    bool valid = false;
};

struct Triangle
{
    std::array<Vec3, 3> points;
};

struct FaceData
{
    std::uint64_t persistent_id = 0;
    Vec3 normal;
    Vec3 plane_point;
    std::vector<Vec3> outer_points;
    std::vector<Triangle> triangles;
    Aabb bounds;
};

enum class SolidRole : std::uint64_t
{
    Door = 0,
    Target = 1
};

struct SolidData
{
    std::string key;
    SolidRole role = SolidRole::Target;
    std::vector<FaceData> faces;
    Aabb bounds;
};

std::vector<SolidData> parse_adjacency_batch(const std::uint8_t* data, std::size_t size);
void expand_bounds(Aabb& bounds, const Vec3& point);
void merge_bounds(Aabb& destination, const Aabb& source);
} // namespace SeoulSpaceVerifyAdjacencyNative
