#include "adjacency_checker.h"
#include "adjacency_data.h"
#include "adjacency_session.h"

#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace
{
using namespace SeoulSpaceVerifyAdjacencyNative;

constexpr double kLengthTolerance = 0.001;
constexpr double kNormalTolerance = 0.000001;

void require(bool condition, const std::string& message)
{
    if (!condition)
    {
        throw std::runtime_error(message);
    }
}

FaceData make_face(double x, double y0, double y1, double z0, double z1, double normal_x)
{
    FaceData face;
    face.normal = Vec3{normal_x, 0, 0};
    face.outer_points = {
        Vec3{x, y0, z0}, Vec3{x, y1, z0}, Vec3{x, y1, z1}, Vec3{x, y0, z1}
    };
    face.plane_point = face.outer_points.front();
    face.triangles = {
        Triangle{{face.outer_points[0], face.outer_points[1], face.outer_points[2]}},
        Triangle{{face.outer_points[0], face.outer_points[2], face.outer_points[3]}}
    };
    for (const Vec3& point : face.outer_points)
    {
        expand_bounds(face.bounds, point);
    }
    return face;
}

SolidData make_solid(const std::string& key, SolidRole role, std::vector<FaceData> faces)
{
    SolidData solid;
    solid.key = key;
    solid.role = role;
    solid.faces = std::move(faces);
    for (const FaceData& face : solid.faces)
    {
        merge_bounds(solid.bounds, face.bounds);
    }
    return solid;
}

SolidData make_solid(const std::string& key, SolidRole role, FaceData face)
{
    std::vector<FaceData> faces;
    faces.push_back(std::move(face));
    return make_solid(key, role, std::move(faces));
}

SolidData make_door(const std::string& key, double x = 0, double y0 = 0, double y1 = 2)
{
    return make_solid(key, SolidRole::Door, make_face(x, y0, y1, 0, 2, 1));
}

SolidData make_target
(
    const std::string& key,
    double x,
    double y0 = 0,
    double y1 = 2,
    double normal_x = -1
)
{
    const double width = y1 - y0;
    const double depth = normal_x < 0 ? 1.5 : -1.5;
    std::vector<FaceData> faces = {
        make_face(x, y0, y1, 0, 2, normal_x),
        make_face(x + depth, y0, y0 + width * 0.28, 0, 2, -normal_x),
        make_face(x + depth * 0.58, y0 + width * 0.28, y0 + width * 0.72, 0, 2, -normal_x),
        make_face(x + depth, y0 + width * 0.72, y1, 0, 2, -normal_x)
    };
    return make_solid(key, SolidRole::Target, std::move(faces));
}

void append_u64(std::vector<std::uint8_t>& bytes, std::uint64_t value)
{
    for (unsigned int index = 0; index < 8; ++index)
    {
        bytes.push_back(static_cast<std::uint8_t>((value >> (index * 8)) & 0xff));
    }
}

void append_double(std::vector<std::uint8_t>& bytes, double value)
{
    std::uint64_t bits = 0;
    std::memcpy(&bits, &value, sizeof(bits));
    append_u64(bytes, bits);
}

void overwrite_u64(std::vector<std::uint8_t>& bytes, std::size_t offset, std::uint64_t value)
{
    for (unsigned int index = 0; index < 8; ++index)
    {
        bytes[offset + index] = static_cast<std::uint8_t>((value >> (index * 8)) & 0xff);
    }
}

std::vector<std::uint8_t> encode_face(const FaceData& face)
{
    std::vector<std::uint8_t> bytes(32, 0);
    for (const double value : {face.normal.x, face.normal.y, face.normal.z})
    {
        append_double(bytes, value);
    }
    for (const double value : {face.plane_point.x, face.plane_point.y, face.plane_point.z})
    {
        append_double(bytes, value);
    }
    for (const Vec3& point : face.outer_points)
    {
        append_double(bytes, point.x);
        append_double(bytes, point.y);
        append_double(bytes, point.z);
    }
    for (const Triangle& triangle : face.triangles)
    {
        for (const Vec3& point : triangle.points)
        {
            append_double(bytes, point.x);
            append_double(bytes, point.y);
            append_double(bytes, point.z);
        }
    }
    overwrite_u64(bytes, 0, bytes.size());
    overwrite_u64(bytes, 8, face.persistent_id);
    overwrite_u64(bytes, 16, face.outer_points.size());
    overwrite_u64(bytes, 24, face.triangles.size());
    return bytes;
}

std::vector<std::uint8_t> encode_solid(const SolidData& solid)
{
    std::vector<std::uint8_t> bytes(32, 0);
    bytes.insert(bytes.end(), solid.key.begin(), solid.key.end());
    while (bytes.size() % 8 != 0)
    {
        bytes.push_back(0);
    }
    for (const FaceData& face : solid.faces)
    {
        const std::vector<std::uint8_t> face_bytes = encode_face(face);
        bytes.insert(bytes.end(), face_bytes.begin(), face_bytes.end());
    }
    overwrite_u64(bytes, 0, bytes.size());
    overwrite_u64(bytes, 8, solid.key.size());
    overwrite_u64(bytes, 16, static_cast<std::uint64_t>(solid.role));
    overwrite_u64(bytes, 24, solid.faces.size());
    return bytes;
}

std::vector<std::uint8_t> encode_batch(const std::vector<SolidData>& solids)
{
    std::vector<std::uint8_t> bytes;
    append_u64(bytes, solids.size());
    for (const SolidData& solid : solids)
    {
        const std::vector<std::uint8_t> record = encode_solid(solid);
        bytes.insert(bytes.end(), record.begin(), record.end());
    }
    return bytes;
}

bool adjacent_at_offset(double offset)
{
    return solids_adjacent(
        make_door("door"), make_target("target", offset), kLengthTolerance, kNormalTolerance
    );
}

void test_distance_boundaries()
{
    require(adjacent_at_offset(0), "exact contact must be adjacent");
    require(adjacent_at_offset(0.0005), "0.0005 gap must be adjacent");
    require(adjacent_at_offset(0.0009), "0.0009 gap must be adjacent");
    require(adjacent_at_offset(0.001), "0.001 boundary must be adjacent");
    require(!adjacent_at_offset(0.0011), "0.0011 gap must not be adjacent");
    require(!adjacent_at_offset(0.0015), "0.0015 gap must not be adjacent");
    require(adjacent_at_offset(-0.0005), "0.0005 penetration must be adjacent");
    require(adjacent_at_offset(-0.0009), "0.0009 penetration must be adjacent");
    require(!adjacent_at_offset(-0.0011), "0.0011 penetration must not be adjacent");
    require(!adjacent_at_offset(-0.0015), "0.0015 penetration must not be adjacent");
}

void test_contact_shape_and_normals()
{
    const SolidData door = make_door("door");
    require(!solids_adjacent(
        door, make_target("edge", 0, 2, 4), kLengthTolerance, kNormalTolerance
    ), "edge-only contact must not be adjacent");
    require(!solids_adjacent(
        door,
        make_solid("point", SolidRole::Target, make_face(0, 2, 4, 2, 4, -1)),
        kLengthTolerance,
        kNormalTolerance
    ), "point-only contact must not be adjacent");
    require(!solids_adjacent(
        door, make_target("same", 0, 0, 2, 1), kLengthTolerance, kNormalTolerance
    ), "same-direction normals must not be adjacent");
    require(solids_adjacent(
        door, make_target("area-above", 0, 1.999998, 4), kLengthTolerance, kNormalTolerance
    ), "projected overlap area above tolerance must be adjacent");
    require(!solids_adjacent(
        door, make_target("area-below", 0, 1.99999975, 4), kLengthTolerance, kNormalTolerance
    ), "projected overlap area below tolerance must not be adjacent");
}

void test_slanted_face()
{
    const double scale = std::sqrt(0.5);
    FaceData first = make_face(0, 0, 2, 0, 2, 1);
    FaceData second = make_face(0, 0, 2, 0, 2, -1);
    const auto rotate = [scale](Vec3 point) {
        return Vec3{scale * point.x - scale * point.y, scale * point.x + scale * point.y, point.z};
    };
    for (FaceData* face : {&first, &second})
    {
        face->plane_point = rotate(face->plane_point);
        face->bounds = Aabb{};
        for (Vec3& point : face->outer_points)
        {
            point = rotate(point);
            expand_bounds(face->bounds, point);
        }
        for (Triangle& triangle : face->triangles)
        {
            for (Vec3& point : triangle.points)
            {
                point = rotate(point);
            }
        }
    }
    first.normal = Vec3{scale, scale, 0};
    second.normal = Vec3{-scale, -scale, 0};
    require(solids_adjacent(
        make_solid("door", SolidRole::Door, first),
        make_solid("target", SolidRole::Target, second),
        kLengthTolerance,
        kNormalTolerance
    ), "slanted coplanar faces must be adjacent");
}

void test_canonical_plane_point_with_microscopic_nonplanarity()
{
    FaceData door = make_face(0, 0, 2, 0, 2, 1);
    // A deviating Door vertex must not shift the canonical plane.
    door.outer_points.front().x = 0.0008;
    FaceData target = make_face(-0.0008, 0, 2, 0, 2, -1);
    require(solids_adjacent(make_solid("door", SolidRole::Door, door),
                            make_solid("target", SolidRole::Target, target),
                            kLengthTolerance, kNormalTolerance),
            "canonical face plane must ignore sub-tolerance self-deviation");
}

void test_sweep_candidates()
{
    std::vector<SolidData> solids = {
        make_door("door"), make_target("near", 0), make_target("far", 10)
    };
    const auto candidates = sweep_candidates(solids, {0}, {1, 2}, kLengthTolerance);
    require(candidates.size() == 1, "sweep must return one door bucket");
    require(candidates[0].size() == 1 && candidates[0][0] == 1, "sweep must filter the distant target");
}

void wait_for_session(AdjacencySession& session)
{
    for (int attempt = 0; attempt < 1000; ++attempt)
    {
        if (session.get_progress().completed)
        {
            return;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    throw std::runtime_error("session timed out");
}

void test_session_counts_and_workers()
{
    std::vector<SolidData> solids;
    for (int count = 0; count <= 3; ++count)
    {
        const double y = count * 10.0;
        solids.push_back(make_door("door-" + std::to_string(count), 0, y, y + 2));
        for (int target = 0; target < count; ++target)
        {
            solids.push_back(make_target(
                "target-" + std::to_string(count) + "-" + std::to_string(target), 0, y, y + 2
            ));
        }
    }
    for (int index = 0; index < 32; ++index)
    {
        const double y = 100.0 + index * 5.0;
        solids.push_back(make_door("worker-door-" + std::to_string(index), 0, y, y + 2));
        solids.push_back(make_target("worker-target-" + std::to_string(index), 0, y, y + 2));
    }
    const std::vector<std::uint8_t> batch = encode_batch(solids);
    AdjacencySession session;
    require(session.load_batch(batch.data(), batch.size()) == solids.size(), "session load count mismatch");
    session.start_check(kLengthTolerance, kNormalTolerance);
    wait_for_session(session);
    const auto results = session.get_results();
    for (int count = 0; count <= 3; ++count)
    {
        require(results.at("door-" + std::to_string(count)).adjacent_count == static_cast<std::uint64_t>(count),
                "door adjacency count mismatch");
    }
    for (int index = 0; index < 32; ++index)
    {
        require(results.at("worker-door-" + std::to_string(index)).adjacent_count == 1,
                "multiple-worker result mismatch");
    }
    const ProgressSnapshot progress = session.get_progress();
    require(progress.current == progress.total && progress.completed, "session progress must complete");
    session.clear();
    require(session.get_progress().total == 0 && !session.get_progress().completed, "clear must reset progress");
}

void test_parser_validation()
{
    const std::vector<std::uint8_t> empty = encode_batch({});
    require(parse_adjacency_batch(empty.data(), empty.size()).empty(), "empty batch must parse");

    std::vector<std::uint8_t> malformed = encode_batch({make_door("door")});
    malformed.pop_back();
    bool rejected = false;
    try
    {
        (void)parse_adjacency_batch(malformed.data(), malformed.size());
    }
    catch (const std::invalid_argument&)
    {
        rejected = true;
    }
    require(rejected, "truncated payload must be rejected");
    FaceData face = make_face(3, 0, 2, 0, 2, 1);
    face.outer_points.front().x = 3.0008;
    const std::vector<std::uint8_t> canonical_batch = encode_batch({make_solid("plane", SolidRole::Door, face)});
    const auto decoded = parse_adjacency_batch(canonical_batch.data(), canonical_batch.size());
    require(decoded.size() == 1 && decoded.front().faces.size() == 1,
            "canonical plane round-trip face count mismatch");
    require(std::abs(decoded.front().faces.front().plane_point.x - 3) < 1.0e-12,
            "canonical plane point must survive serialization");
    require(std::abs(decoded.front().faces.front().outer_points.front().x - 3.0008) < 1.0e-12,
            "raw polygon vertex must survive serialization");
}
} // namespace

int main()
{
    try
    {
        test_distance_boundaries();
        test_contact_shape_and_normals();
        test_slanted_face();
        test_canonical_plane_point_with_microscopic_nonplanarity();
        test_sweep_candidates();
        test_session_counts_and_workers();
        test_parser_validation();
        std::cout << "All adjacency native tests passed.\n";
        return 0;
    }
    catch (const std::exception& error)
    {
        std::cerr << "Adjacency native test failed: " << error.what() << '\n';
        return 1;
    }
}
