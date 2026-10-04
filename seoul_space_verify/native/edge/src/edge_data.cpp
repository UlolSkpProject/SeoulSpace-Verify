#include "edge_data.h"

#include <cstring>
#include <limits>
#include <stdexcept>
#include <utility>

namespace
{
using namespace SeoulSpaceVerifyEdgeNative;

class Reader
{
public:
    Reader(const std::uint8_t* data, std::size_t size) : data_(data), size_(size) {}

    std::uint64_t read_u64()
    {
        require(8);
        std::uint64_t value = 0;
        for (unsigned int index = 0; index < 8; ++index)
        {
            value |= static_cast<std::uint64_t>(data_[position_ + index]) << (index * 8);
        }
        position_ += 8;
        return value;
    }

    double read_double()
    {
        const std::uint64_t bits = read_u64();
        double value = 0.0;
        std::memcpy(&value, &bits, sizeof(value));
        return value;
    }

    std::string read_string(std::size_t length)
    {
        require(length);
        std::string value(reinterpret_cast<const char*>(data_ + position_), length);
        position_ += length;
        return value;
    }

    void skip(std::size_t length)
    {
        require(length);
        position_ += length;
    }

    const std::uint8_t* current() const
    {
        return data_ + position_;
    }

    std::size_t remaining() const
    {
        return size_ - position_;
    }

    bool finished() const
    {
        return position_ == size_;
    }

private:
    void require(std::size_t length) const
    {
        if (length > remaining())
        {
            throw std::invalid_argument("edge batch is truncated");
        }
    }

    const std::uint8_t* data_ = nullptr;
    std::size_t size_ = 0;
    std::size_t position_ = 0;
};

std::size_t checked_size(std::uint64_t value, const char* label)
{
    if (value > static_cast<std::uint64_t>(std::numeric_limits<std::size_t>::max()))
    {
        throw std::invalid_argument(std::string(label) + " is too large");
    }
    return static_cast<std::size_t>(value);
}

std::size_t padded_size(std::size_t length)
{
    if (length > std::numeric_limits<std::size_t>::max() - 7)
    {
        throw std::invalid_argument("edge geometry key is too large");
    }
    return (length + 7) & ~static_cast<std::size_t>(7);
}

void validate_material(const GeometryData& geometry, std::uint64_t material_id)
{
    if (material_id != NO_MATERIAL && geometry.textured_by_material.count(material_id) == 0)
    {
        throw std::invalid_argument("edge batch references an unknown material");
    }
}

GeometryData parse_geometry(const std::uint8_t* data, std::size_t size)
{
    Reader reader(data, size);
    const std::size_t record_size = checked_size(reader.read_u64(), "edge geometry record size");
    if (record_size != size || record_size < 48)
    {
        throw std::invalid_argument("edge geometry record size is invalid");
    }
    const std::size_t key_length = checked_size(reader.read_u64(), "edge geometry key length");
    const std::size_t material_count = checked_size(reader.read_u64(), "edge material count");
    const std::size_t face_count = checked_size(reader.read_u64(), "edge face count");
    const std::size_t edge_count = checked_size(reader.read_u64(), "edge count");
    const std::size_t placement_count = checked_size(reader.read_u64(), "edge placement count");
    const std::size_t padded_length = padded_size(key_length);
    if (padded_length > reader.remaining())
    {
        throw std::invalid_argument("edge geometry key exceeds the record");
    }

    GeometryData geometry;
    geometry.key = reader.read_string(key_length);
    reader.skip(padded_length - key_length);
    if (material_count > reader.remaining() / 16)
    {
        throw std::invalid_argument("edge materials exceed the record");
    }
    geometry.materials.reserve(material_count);
    for (std::size_t index = 0; index < material_count; ++index)
    {
        MaterialData material{reader.read_u64(), reader.read_u64() != 0};
        if (material.id == NO_MATERIAL || !geometry.textured_by_material.emplace(material.id, material.textured).second)
        {
            throw std::invalid_argument("edge material id is invalid or duplicated");
        }
        geometry.materials.push_back(material);
    }

    if (face_count > reader.remaining() / 40)
    {
        throw std::invalid_argument("edge faces exceed the record");
    }
    geometry.faces.reserve(face_count);
    for (std::size_t index = 0; index < face_count; ++index)
    {
        FaceData face;
        face.direct_material_id = reader.read_u64();
        for (double& value : face.plane)
        {
            value = reader.read_double();
        }
        geometry.faces.push_back(face);
    }

    if (edge_count > reader.remaining() / 144)
    {
        throw std::invalid_argument("edge records exceed the geometry record");
    }
    geometry.edges.reserve(edge_count);
    for (std::size_t index = 0; index < edge_count; ++index)
    {
        EdgeData edge;
        edge.persistent_id = reader.read_u64();
        edge.adjacent_face_count = reader.read_u64();
        edge.first_face = reader.read_u64();
        edge.second_face = reader.read_u64();
        edge.soft = reader.read_u64() != 0;
        edge.uv.valid = reader.read_u64() != 0;
        for (double& value : edge.uv.values)
        {
            value = reader.read_double();
        }
        if (edge.adjacent_face_count == 2 &&
            (edge.first_face >= face_count || edge.second_face >= face_count))
        {
            throw std::invalid_argument("edge face index is out of range");
        }
        geometry.edges.push_back(edge);
    }

    if (placement_count > reader.remaining() / 8)
    {
        throw std::invalid_argument("edge placements exceed the geometry record");
    }
    geometry.placements.reserve(placement_count);
    for (std::size_t index = 0; index < placement_count; ++index)
    {
        geometry.placements.push_back(PlacementData{reader.read_u64()});
    }
    if (!reader.finished())
    {
        throw std::invalid_argument("edge geometry record has trailing data");
    }
    if (geometry.placements.empty())
    {
        throw std::invalid_argument("edge geometry must have at least one placement");
    }
    for (const FaceData& face : geometry.faces)
    {
        validate_material(geometry, face.direct_material_id);
    }
    for (const PlacementData& placement : geometry.placements)
    {
        validate_material(geometry, placement.inherited_material_id);
    }
    return geometry;
}
} // namespace

namespace SeoulSpaceVerifyEdgeNative
{
std::vector<GeometryData> parse_edge_batch(const std::uint8_t* data, std::size_t size)
{
    if (!data && size != 0)
    {
        throw std::invalid_argument("edge batch data is null");
    }
    Reader reader(data, size);
    const std::size_t geometry_count = checked_size(reader.read_u64(), "edge geometry count");
    if (geometry_count > reader.remaining() / 48)
    {
        throw std::invalid_argument("edge geometry count exceeds the batch");
    }
    std::vector<GeometryData> geometries;
    geometries.reserve(geometry_count);
    for (std::size_t index = 0; index < geometry_count; ++index)
    {
        if (reader.remaining() < 8)
        {
            throw std::invalid_argument("edge geometry record is missing");
        }
        Reader size_reader(reader.current(), reader.remaining());
        const std::size_t record_size = checked_size(size_reader.read_u64(), "edge geometry record size");
        if (record_size < 48 || record_size > reader.remaining())
        {
            throw std::invalid_argument("edge geometry record boundary is invalid");
        }
        geometries.push_back(parse_geometry(reader.current(), record_size));
        reader.skip(record_size);
    }
    if (!reader.finished())
    {
        throw std::invalid_argument("edge batch has trailing data");
    }
    return geometries;
}
} // namespace SeoulSpaceVerifyEdgeNative
