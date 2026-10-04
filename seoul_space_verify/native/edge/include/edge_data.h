#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <string>
#include <unordered_map>
#include <vector>

namespace SeoulSpaceVerifyEdgeNative
{
constexpr std::uint64_t NO_MATERIAL = ~std::uint64_t{0};
constexpr std::uint64_t NO_FACE = ~std::uint64_t{0};

struct MaterialData
{
    std::uint64_t id = NO_MATERIAL;
    bool textured = false;
};

struct FaceData
{
    std::uint64_t direct_material_id = NO_MATERIAL;
    std::array<double, 4> plane{};
};

struct UvSnapshot
{
    bool valid = false;
    std::array<double, 12> values{};
};

struct EdgeData
{
    std::uint64_t persistent_id = 0;
    std::uint64_t adjacent_face_count = 0;
    std::uint64_t first_face = NO_FACE;
    std::uint64_t second_face = NO_FACE;
    bool soft = false;
    UvSnapshot uv;
};

struct PlacementData
{
    std::uint64_t inherited_material_id = NO_MATERIAL;
};

struct GeometryData
{
    std::string key;
    std::vector<MaterialData> materials;
    std::vector<FaceData> faces;
    std::vector<EdgeData> edges;
    std::vector<PlacementData> placements;
    std::unordered_map<std::uint64_t, bool> textured_by_material;
};

std::vector<GeometryData> parse_edge_batch(const std::uint8_t* data, std::size_t size);
} // namespace SeoulSpaceVerifyEdgeNative
