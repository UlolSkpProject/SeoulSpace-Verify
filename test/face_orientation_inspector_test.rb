# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../seoul_space_verify/face_orientation_inspector'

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
end
