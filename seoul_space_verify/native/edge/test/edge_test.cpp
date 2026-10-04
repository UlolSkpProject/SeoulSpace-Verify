#include "edge_checker.h"

#include <array>
#include <cassert>
#include <cstdint>

using namespace SeoulSpaceVerifyEdgeNative;

namespace
{
GeometryData base_geometry(bool textured = false)
{
    GeometryData geometry;
    geometry.key = "geometry";
    geometry.materials.push_back(MaterialData{0, textured});
    geometry.materials.push_back(MaterialData{1, false});
    geometry.textured_by_material.emplace(0, textured);
    geometry.textured_by_material.emplace(1, false);
    geometry.faces.push_back(FaceData{0, {0.0, 0.0, 1.0, 0.0}});
    geometry.faces.push_back(FaceData{0, {0.0, 0.0, 1.0, 0.0}});
    geometry.placements.push_back(PlacementData{NO_MATERIAL});
    EdgeData edge;
    edge.persistent_id = 100;
    edge.adjacent_face_count = 2;
    edge.first_face = 0;
    edge.second_face = 1;
    edge.uv.valid = true;
    edge.uv.values = {0.0, 0.0, 1.0, 0.0, 0.0, 1.0, 0.0, 0.0, 1.0, 0.0, 0.0, 1.0};
    geometry.edges.push_back(edge);
    return geometry;
}

void set_second_uv(GeometryData& geometry, const std::array<double, 6>& values)
{
    for (std::size_t index = 0; index < values.size(); ++index)
    {
        geometry.edges[0].uv.values[6 + index] = values[index];
    }
}

void test_face_count_and_coplanarity()
{
    GeometryData geometry = base_geometry();
    geometry.edges[0].adjacent_face_count = 1;
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::normal);

    geometry = base_geometry();
    geometry.faces[1].plane = {1.0, 0.0, 0.0, 0.0};
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::normal);
}

void test_material_and_soft_classification()
{
    GeometryData geometry = base_geometry();
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::unnecessary);

    geometry.faces[1].direct_material_id = 1;
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::normal);
    geometry.edges[0].soft = true;
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::soft);
}

void test_texture_mapping()
{
    GeometryData geometry = base_geometry(true);
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::unnecessary);

    set_second_uv(geometry, {2.0, -1.0, 3.0, -1.0, 2.0, 0.0});
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::unnecessary);

    set_second_uv(geometry, {0.25, 0.0, 1.25, 0.0, 0.25, 1.0});
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::normal);

    set_second_uv(geometry, {0.0, 0.0, 2.0, 0.0, 0.0, 1.0});
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::normal);

    set_second_uv(geometry, {0.0, 0.0, 0.0, 1.0, -1.0, 0.0});
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::normal);

    set_second_uv(geometry, {0.0, 0.0, -1.0, 0.0, 0.0, 1.0});
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::normal);

    set_second_uv(geometry, {0.0, 0.0, 1.0, 0.0, 0.0, -1.0});
    geometry.edges[0].soft = true;
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::soft);
}

void test_shared_placements()
{
    GeometryData geometry = base_geometry();
    geometry.faces[1].direct_material_id = NO_MATERIAL;
    geometry.placements = {PlacementData{0}, PlacementData{0}};
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::unnecessary);

    geometry.placements[1].inherited_material_id = 1;
    geometry.edges[0].soft = true;
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::soft);
}

void test_tolerance_boundary()
{
    GeometryData geometry = base_geometry(true);
    set_second_uv(geometry, {1.000005, 0.0, 2.000005, 0.0, 1.000005, 1.0});
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::unnecessary);

    set_second_uv(geometry, {1.00002, 0.0, 2.00002, 0.0, 1.00002, 1.0});
    assert(classify_edge(geometry, geometry.edges[0]) == EdgeClassification::normal);
}
} // namespace

int main()
{
    test_face_count_and_coplanarity();
    test_material_and_soft_classification();
    test_texture_mapping();
    test_shared_placements();
    test_tolerance_boundary();
    return 0;
}
