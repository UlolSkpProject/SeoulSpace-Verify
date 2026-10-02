#include "orientation_checker.h"
#include "orientation_data.h"
#include "orientation_session.h"

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace
{
using namespace SeoulSpaceVerifyOrientationNative;

void require(bool condition, const char* message)
{
    if (!condition)
    {
        throw std::runtime_error(message);
    }
}

void append_u64(std::vector<std::uint8_t>& output, std::uint64_t value)
{
    for (unsigned int index = 0; index < 8; ++index)
    {
        output.push_back(static_cast<std::uint8_t>((value >> (index * 8)) & 0xff));
    }
}

void append_double(std::vector<std::uint8_t>& output, double value)
{
    std::uint64_t bits = 0;
    std::memcpy(&bits, &value, sizeof(bits));
    append_u64(output, bits);
}

void append_bytes(std::vector<std::uint8_t>& output, const std::vector<std::uint8_t>& values)
{
    output.insert(output.end(), values.begin(), values.end());
}

Triangle triangle(const std::vector<Vec3>& vertices, std::size_t a, std::size_t b, std::size_t c)
{
    return Triangle{vertices[a], vertices[b], vertices[c]};
}

FaceData face
(
    std::uint64_t id,
    std::vector<std::uint64_t> loop,
    std::vector<Triangle> triangles,
    bool reversed
)
{
    if (reversed)
    {
        std::reverse(loop.begin(), loop.end());
        for (Triangle& value : triangles)
        {
            std::swap(value[1], value[2]);
        }
    }
    return FaceData{id, {std::move(loop)}, std::move(triangles)};
}

void append_cube
(
    SolidData& solid,
    std::uint64_t first_face_id,
    double origin,
    double size,
    const std::vector<std::size_t>& reversed_faces
)
{
    const std::size_t base = solid.topology_vertices.size();
    const std::vector<Vec3> vertices = {
        {origin, origin, origin},
        {origin + size, origin, origin},
        {origin + size, origin + size, origin},
        {origin, origin + size, origin},
        {origin, origin, origin + size},
        {origin + size, origin, origin + size},
        {origin + size, origin + size, origin + size},
        {origin, origin + size, origin + size}
    };
    solid.topology_vertices.insert(solid.topology_vertices.end(), vertices.begin(), vertices.end());
    const std::vector<std::vector<std::uint64_t>> loops = {
        {base + 0, base + 3, base + 2, base + 1},
        {base + 4, base + 5, base + 6, base + 7},
        {base + 0, base + 1, base + 5, base + 4},
        {base + 3, base + 7, base + 6, base + 2},
        {base + 0, base + 4, base + 7, base + 3},
        {base + 1, base + 2, base + 6, base + 5}
    };
    const std::vector<std::vector<Triangle>> triangles = {
        {triangle(vertices, 0, 3, 2), triangle(vertices, 0, 2, 1)},
        {triangle(vertices, 4, 5, 6), triangle(vertices, 4, 6, 7)},
        {triangle(vertices, 0, 1, 5), triangle(vertices, 0, 5, 4)},
        {triangle(vertices, 3, 7, 6), triangle(vertices, 3, 6, 2)},
        {triangle(vertices, 0, 4, 7), triangle(vertices, 0, 7, 3)},
        {triangle(vertices, 1, 2, 6), triangle(vertices, 1, 6, 5)}
    };
    for (std::size_t index = 0; index < loops.size(); ++index)
    {
        const bool reversed = std::find(reversed_faces.begin(), reversed_faces.end(), index) != reversed_faces.end();
        solid.faces.push_back(face(first_face_id + index, loops[index], triangles[index], reversed));
    }
}

SolidData cube(const std::string& key, const std::vector<std::size_t>& reversed_faces = {})
{
    SolidData solid;
    solid.key = key;
    append_cube(solid, 100, 0.0, 1.0, reversed_faces);
    return solid;
}

std::vector<std::uint64_t> sorted_ids(OrientationResult result)
{
    std::sort(result.reversed_face_ids.begin(), result.reversed_face_ids.end());
    return result.reversed_face_ids;
}

std::vector<std::uint8_t> face_record(const FaceData& face_data)
{
    std::vector<std::uint8_t> body;
    for (const std::vector<std::uint64_t>& loop : face_data.loops)
    {
        append_u64(body, loop.size());
        for (std::uint64_t index : loop)
        {
            append_u64(body, index);
        }
    }
    for (const Triangle& triangle_value : face_data.triangles)
    {
        for (const Vec3& point : triangle_value)
        {
            append_double(body, point.x);
            append_double(body, point.y);
            append_double(body, point.z);
        }
    }
    std::vector<std::uint8_t> output;
    append_u64(output, 32 + body.size());
    append_u64(output, face_data.persistent_id);
    append_u64(output, face_data.loops.size());
    append_u64(output, face_data.triangles.size());
    append_bytes(output, body);
    return output;
}

std::vector<std::uint8_t> solid_record(const SolidData& solid)
{
    std::vector<std::uint8_t> body(solid.key.begin(), solid.key.end());
    const std::size_t padding = (8 - solid.key.size() % 8) % 8;
    body.insert(body.end(), padding, 0);
    for (const Vec3& point : solid.topology_vertices)
    {
        append_double(body, point.x);
        append_double(body, point.y);
        append_double(body, point.z);
    }
    for (const FaceData& face_data : solid.faces)
    {
        append_bytes(body, face_record(face_data));
    }
    std::vector<std::uint8_t> output;
    append_u64(output, 32 + body.size());
    append_u64(output, solid.key.size());
    append_u64(output, solid.topology_vertices.size());
    append_u64(output, solid.faces.size());
    append_bytes(output, body);
    return output;
}

std::vector<std::uint8_t> batch(const std::vector<SolidData>& solids)
{
    std::vector<std::uint8_t> output;
    append_u64(output, solids.size());
    for (const SolidData& solid : solids)
    {
        append_bytes(output, solid_record(solid));
    }
    return output;
}

ProgressSnapshot wait_for_completion(OrientationSession& session)
{
    for (int attempt = 0; attempt < 10000; ++attempt)
    {
        const ProgressSnapshot progress = session.get_progress();
        if (progress.completed)
        {
            return progress;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    throw std::runtime_error("orientation check timed out");
}
} // namespace

int main()
{
    try
    {
        require(check_orientation(cube("normal")).reversed_face_ids.empty(), "normal cube failed");
        require(sorted_ids(check_orientation(cube("one", {3}))) == std::vector<std::uint64_t>{103},
                "single reversed face failed");
        require(sorted_ids(check_orientation(cube("many", {1, 3, 5}))) ==
                    std::vector<std::uint64_t>({101, 103, 105}),
                "multiple reversed faces failed");
        require(sorted_ids(check_orientation(cube("all", {0, 1, 2, 3, 4, 5}))) ==
                    std::vector<std::uint64_t>({100, 101, 102, 103, 104, 105}),
                "inward cube failed");

        SolidData disconnected;
        disconnected.key = "disconnected";
        append_cube(disconnected, 200, 0.0, 1.0, {});
        append_cube(disconnected, 300, 3.0, 1.0, {});
        require(check_orientation(disconnected).reversed_face_ids.empty(), "disconnected shells failed");

        SolidData cavity;
        cavity.key = "cavity";
        append_cube(cavity, 400, 0.0, 6.0, {});
        append_cube(cavity, 500, 1.0, 4.0, {0, 1, 2, 3, 4, 5});
        require(check_orientation(cavity).reversed_face_ids.empty(), "inner cavity failed");

        SolidData nested;
        nested.key = "nested";
        append_cube(nested, 600, 0.0, 6.0, {});
        append_cube(nested, 700, 1.0, 4.0, {0, 1, 2, 3, 4, 5});
        append_cube(nested, 800, 2.0, 2.0, {});
        require(check_orientation(nested).reversed_face_ids.empty(), "nested shells failed");

        const std::vector<std::uint8_t> encoded = batch({cube("encoded", {2})});
        const std::vector<SolidData> parsed = parse_orientation_batch(encoded.data(), encoded.size());
        require(parsed.size() == 1 && parsed.front().key == "encoded", "batch parsing failed");
        require(sorted_ids(check_orientation(parsed.front())) == std::vector<std::uint64_t>{102},
                "parsed orientation failed");
        std::vector<std::uint8_t> malformed = encoded;
        malformed.resize(malformed.size() - 1);
        bool malformed_rejected = false;
        try
        {
            parse_orientation_batch(malformed.data(), malformed.size());
        }
        catch (const std::invalid_argument&)
        {
            malformed_rejected = true;
        }
        require(malformed_rejected, "malformed batch was accepted");

        OrientationSession empty_session;
        const std::vector<std::uint8_t> empty_batch = batch({});
        require(empty_session.load_batch(empty_batch.data(), empty_batch.size()) == 0, "empty batch load failed");
        empty_session.start_check();
        const ProgressSnapshot empty_progress = empty_session.get_progress();
        require(empty_progress.completed && empty_progress.current == 0 && empty_progress.total == 0,
                "empty orientation progress failed");

        std::vector<SolidData> performance_solids;
        performance_solids.reserve(512);
        for (std::size_t index = 0; index < 512; ++index)
        {
            performance_solids.push_back(cube("solid-" + std::to_string(index)));
        }
        const std::vector<std::uint8_t> performance_batch = batch(performance_solids);
        OrientationSession session;
        require(session.load_batch(performance_batch.data(), performance_batch.size()) == 512, "session load failed");
        session.start_check();
        const ProgressSnapshot progress = wait_for_completion(session);
        const OrientationSession::ResultTable results = session.get_results();
        require(progress.current == 512 && progress.total == 512, "orientation progress failed");
        require(results.size() == 512, "orientation results are incomplete");
        require(std::all_of(results.begin(), results.end(), [](const auto& entry) { return entry.second.empty(); }),
                "normal cube result mismatch");
        std::cout << "[NativeOrientationTest] solids=512 faces=3072 triangles=6144"
                  << " workers=" << progress.worker_count
                  << " elapsed_ms=" << progress.elapsed_ms
                  << " result_match=true\n";

        session.start_check();
        session.clear();
        const ProgressSnapshot cleared = session.get_progress();
        require(!cleared.running && !cleared.completed && cleared.current == 0 && cleared.total == 0,
                "clear or cancel failed");
        require(session.get_results().empty(), "clear did not remove results");
        return 0;
    }
    catch (const std::exception& error)
    {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
