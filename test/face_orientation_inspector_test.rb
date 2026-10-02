# frozen_string_literal: true

require 'minitest/autorun'
require 'set'
require_relative '../seoul_space_verify/inspectors/face_orientation_inspector'

class FaceOrientationInspectorTest < Minitest::Test
  Point = Struct.new(:x, :y, :z)
  Vertex = Struct.new(:position)
  Loop = Struct.new(:vertices)
  Edge = Struct.new(:vertices, :faces)
  Group = Struct.new(:entities)
  Definition = Struct.new(:entities)
  ComponentInstance = Struct.new(:definition)

  Face = Struct.new(:loops, :edges) do
    def typename
      'Face'
    end

    def valid?
      true
    end
  end

  def setup
    @inspector = SeoulSpaceVerify::FaceOrientationInspector.new
  end

  def test_outward_tetrahedron_has_no_reversed_faces
    group, = tetrahedron

    assert_empty @inspector.reversed_faces(group)
  end

  def test_finds_a_single_face_with_reversed_winding
    group, faces = tetrahedron(reverse_indices: [3])

    assert_equal [faces[3]], @inspector.reversed_faces(group)
  end

  def test_finds_entire_shell_when_all_faces_point_inward
    group, faces = tetrahedron(reverse_indices: [0, 1, 2, 3])

    assert_equal faces, @inspector.reversed_faces(group)
  end

  def test_reads_faces_from_a_component_definition
    group, faces = tetrahedron(reverse_indices: [3])
    component = ComponentInstance.new(Definition.new(group.entities))

    assert_equal [faces[3]], @inspector.reversed_faces(component)
  end

  def test_cube_variants_match_native_orientation_fixtures
    normal, normal_faces = cube
    one, one_faces = cube(reverse_indices: [3])
    many, many_faces = cube(reverse_indices: [1, 3, 5])
    inward, inward_faces = cube(reverse_indices: [0, 1, 2, 3, 4, 5])

    assert_empty @inspector.reversed_faces(normal)
    assert_equal [one_faces[3]], @inspector.reversed_faces(one)
    assert_equal [many_faces[1], many_faces[3], many_faces[5]].to_set,
                 @inspector.reversed_faces(many).to_set
    assert_equal inward_faces.to_set, @inspector.reversed_faces(inward).to_set
    assert_equal 6, normal_faces.length
  end

  def test_disconnected_cavity_and_nested_shells_match_native_fixtures
    first = cube_faces(origin: 0.0, size: 1.0)
    second = cube_faces(origin: 3.0, size: 1.0)
    assert_empty @inspector.reversed_faces(Group.new(first + second))

    outer = cube_faces(origin: 0.0, size: 6.0)
    cavity = cube_faces(origin: 1.0, size: 4.0, reverse_indices: [0, 1, 2, 3, 4, 5])
    assert_empty @inspector.reversed_faces(Group.new(outer + cavity))

    nested_solid = cube_faces(origin: 2.0, size: 2.0)
    assert_empty @inspector.reversed_faces(Group.new(outer + cavity + nested_solid))
  end

  def test_ruby_orientation_performance_fixture
    groups = Array.new(512) { |index| cube(origin: index * 3.0).first }
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    results = groups.map { |group| @inspector.reversed_faces(group) }
    elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round

    assert results.all?(&:empty?)
    puts "[RubyOrientationTest] solids=512 faces=3072 triangles=6144 " \
         "elapsed_ms=#{elapsed_ms} result_match=true"
  end

  private

  def tetrahedron(reverse_indices: [])
    a = Vertex.new(Point.new(0.0, 0.0, 0.0))
    b = Vertex.new(Point.new(1.0, 0.0, 0.0))
    c = Vertex.new(Point.new(0.0, 1.0, 0.0))
    d = Vertex.new(Point.new(0.0, 0.0, 1.0))

    # Positive signed volume and opposing traversal along every shared edge.
    windings = [
      [a, c, b],
      [a, b, d],
      [a, d, c],
      [b, c, d]
    ]
    reverse_indices.each { |index| windings[index] = windings[index].reverse }

    edges = {}
    faces = windings.map do |vertices|
      Face.new([Loop.new(vertices)], vertices.each_index.map do |index|
        first = vertices[index]
        second = vertices[(index + 1) % vertices.length]
        key = [first.object_id, second.object_id].sort
        edges[key] ||= Edge.new([first, second], [])
      end)
    end
    faces.each { |face| face.edges.each { |edge| edge.faces << face } }

    [Group.new(faces), faces]
  end

  def cube(origin: 0.0, size: 1.0, reverse_indices: [])
    faces = cube_faces(origin: origin, size: size, reverse_indices: reverse_indices)
    [Group.new(faces), faces]
  end

  def cube_faces(origin:, size:, reverse_indices: [])
    vertices = [
      Vertex.new(Point.new(origin, origin, origin)),
      Vertex.new(Point.new(origin + size, origin, origin)),
      Vertex.new(Point.new(origin + size, origin + size, origin)),
      Vertex.new(Point.new(origin, origin + size, origin)),
      Vertex.new(Point.new(origin, origin, origin + size)),
      Vertex.new(Point.new(origin + size, origin, origin + size)),
      Vertex.new(Point.new(origin + size, origin + size, origin + size)),
      Vertex.new(Point.new(origin, origin + size, origin + size))
    ]
    windings = [
      [vertices[0], vertices[3], vertices[2], vertices[1]],
      [vertices[4], vertices[5], vertices[6], vertices[7]],
      [vertices[0], vertices[1], vertices[5], vertices[4]],
      [vertices[3], vertices[7], vertices[6], vertices[2]],
      [vertices[0], vertices[4], vertices[7], vertices[3]],
      [vertices[1], vertices[2], vertices[6], vertices[5]]
    ]
    reverse_indices.each { |index| windings[index] = windings[index].reverse }
    edges = {}
    faces = windings.map do |face_vertices|
      Face.new([Loop.new(face_vertices)], face_vertices.each_index.map do |index|
        first = face_vertices[index]
        second = face_vertices[(index + 1) % face_vertices.length]
        key = [first.object_id, second.object_id].sort
        edges[key] ||= Edge.new([first, second], [])
      end)
    end
    faces.each { |face| face.edges.each { |edge| edge.faces << face } }
    faces
  end
end
