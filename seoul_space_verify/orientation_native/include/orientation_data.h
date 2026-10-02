#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace SeoulSpaceVerifyOrientationNative
{
struct Vec3
{
    double x = 0.0;
    double y = 0.0;
    double z = 0.0;
};

using Triangle = std::array<Vec3, 3>;

struct FaceData
{
    std::uint64_t persistent_id = 0;
    std::vector<std::vector<std::uint64_t>> loops;
    std::vector<Triangle> triangles;
};

struct SolidData
{
    std::string key;
    std::vector<Vec3> topology_vertices;
    std::vector<FaceData> faces;
};

std::vector<SolidData> parse_orientation_batch(const std::uint8_t* data, std::size_t size);
} // namespace SeoulSpaceVerifyOrientationNative
